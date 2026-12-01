import Foundation
import Testing
@testable import ANY

@MainActor
struct SearchEngineArchitectureTests {
    @Test("Fast results emit immediately on the first snapshot while slow async providers stream in later")
    func streamingFastBeforeAsync() async {
        let services = makeIsolatedServices()
        let usage = UsageStore(defaults: services.defaults)
        let engine = SearchEngine(capabilities: services.capabilities, commands: services.commands, usage: usage)

        services.capabilities.register(searchProvider: SearchProvider(id: "apps", mode: .fast) { _ in
            [ResultItem(id: "safari", title: "Safari", icon: .symbol("safari"), kind: .application, actions: [])]
        }, for: "apps")

        services.capabilities.register(instantProvider: InstantAnswerProvider(
            id: "slow-ai",
            mode: .async,
            canHandle: { _ in true },
            items: { _ in
                try? await Task.sleep(for: .milliseconds(60))
                return [ResultItem(id: "answer", title: "Async Answer", icon: .symbol("sparkles"), kind: .instant(score: 500), actions: [])]
            }
        ), for: "async-ext")

        var snapshots: [ListSnapshot] = []
        for await snapshot in engine.sectionStream(for: SearchQuery(raw: "saf")) {
            snapshots.append(snapshot)
        }

        #expect(snapshots.count == 3)
        // First snapshot: fast local result is already visible, loading flag is active
        #expect(snapshots[0].isLoading == true)
        #expect(snapshots[0].sections.flatMap(\.items).map(\.id) == ["apps/safari"])

        // Second snapshot: async provider merged in
        #expect(snapshots[1].sections.flatMap(\.items).map(\.id) == ["async-ext/answer", "apps/safari"])

        // Final snapshot: loading completes cleanly
        #expect(snapshots[2].isLoading == false)
        #expect(snapshots[2].sections.flatMap(\.items).map(\.id) == ["async-ext/answer", "apps/safari"])
    }

    @Test("Async providers rejected by canHandle do not trigger loading state or redundant snapshots")
    func canHandlePreventsLoadingFlicker() async {
        let services = makeIsolatedServices()
        let usage = UsageStore(defaults: services.defaults)
        let engine = SearchEngine(capabilities: services.capabilities, commands: services.commands, usage: usage)

        var asyncInvoked = false
        services.capabilities.register(searchProvider: SearchProvider(id: "apps", mode: .fast) { _ in
            [ResultItem(id: "safari", title: "Safari", icon: .symbol("safari"), kind: .application, actions: [])]
        }, for: "apps")

        services.capabilities.register(instantProvider: InstantAnswerProvider(
            id: "prefix-only",
            mode: .async,
            canHandle: { $0.raw.hasPrefix("tr ") },
            items: { _ in
                asyncInvoked = true
                return []
            }
        ), for: "translate")

        var snapshots: [ListSnapshot] = []
        for await snapshot in engine.sectionStream(for: SearchQuery(raw: "safari")) {
            snapshots.append(snapshot)
        }

        #expect(snapshots.count == 1)
        #expect(snapshots[0].isLoading == false)
        #expect(asyncInvoked == false)
    }

    @Test("Multiple async providers execute concurrently rather than serially")
    func asyncProvidersRunConcurrently() async {
        let services = makeIsolatedServices()
        let usage = UsageStore(defaults: services.defaults)
        let engine = SearchEngine(capabilities: services.capabilities, commands: services.commands, usage: usage)

        for index in 1...3 {
            services.capabilities.register(instantProvider: InstantAnswerProvider(
                id: "slow-\(index)",
                mode: .async,
                items: { _ in
                    try? await Task.sleep(for: .milliseconds(80))
                    return [ResultItem(id: "item-\(index)", title: "Item \(index)", icon: .symbol("sparkle"), kind: .instant(score: Double(200 - index)), actions: [])]
                }
            ), for: "ext-\(index)")
        }

        let start = ContinuousClock.now
        let sections = await engine.sections(for: SearchQuery(raw: "test"))
        let elapsed = ContinuousClock.now - start

        let ids = sections.flatMap(\.items).map(\.id)
        #expect(ids == ["ext-1/item-1", "ext-2/item-2", "ext-3/item-3"])
        // Serial execution would take >= 240ms; concurrent should stay well below 210ms.
        #expect(elapsed < .milliseconds(210))
    }

    @Test("Exact command alias match outranks coincidental app title prefix matches")
    func exactAliasOutranksAppPrefix() async {
        let services = makeIsolatedServices()
        let usage = UsageStore(defaults: services.defaults)
        let engine = SearchEngine(capabilities: services.capabilities, commands: services.commands, usage: usage)

        services.capabilities.register(searchProvider: SearchProvider(id: "apps", mode: .fast) { _ in
            [ResultItem(id: "transmit", title: "Transmit", icon: .symbol("app"), kind: .application, actions: [])]
        }, for: "apps")

        services.capabilities.register(command: CommandDescriptor(
            id: "open",
            title: "翻译",
            icon: .symbol("translate"),
            defaultAlias: "tr"
        ) { _ in .keepOpen }, for: "translate")

        let sections = await engine.sections(for: SearchQuery(raw: "tr"))
        let resultIDs = sections.first(where: { $0.id == "results" })?.items.map(\.id) ?? []
        #expect(resultIDs.first == "translate/open")
    }

    @Test("Typing '<alias> <argument>' produces an inline invocation item passing the argument")
    func inlineAliasArgumentInvocation() async {
        let services = makeIsolatedServices()
        let usage = UsageStore(defaults: services.defaults)
        let engine = SearchEngine(capabilities: services.capabilities, commands: services.commands, usage: usage)
        let host = SpyExtensionHost()

        var receivedArgument: String?
        services.capabilities.register(command: CommandDescriptor(
            id: "note",
            title: "快速笔记",
            icon: .symbol("note.text"),
            defaultAlias: "n",
            argument: CommandArgument(placeholder: "内容")
        ) { invocation in
            receivedArgument = invocation.argument
            return .dismiss
        }, for: "notes")

        let sections = await engine.sections(for: SearchQuery(raw: "n buy milk"))
        let argItem = sections.flatMap(\.items).first { $0.id == "notes/note#arg" }
        #expect(argItem != nil)

        if let action = argItem?.actions.first {
            let outcome = await action.handler(ActionContext(query: "n buy milk", host: host))
            if case .dismiss = outcome {
                // expected
            } else {
                Issue.record("Expected .dismiss outcome")
            }
        }
        #expect(receivedArgument == "buy milk")
    }

    @Test("Root empty state renders extension RootSectionProviders above recents and deduplicates commands")
    func rootEmptyStateSectionsAndRecents() async {
        let services = makeIsolatedServices()
        let usage = UsageStore(defaults: services.defaults)
        let engine = SearchEngine(capabilities: services.capabilities, commands: services.commands, usage: usage)

        services.capabilities.register(command: CommandDescriptor(id: "a", title: "Cmd A", icon: .symbol("a.circle")) { _ in .dismiss }, for: "ext")
        services.capabilities.register(command: CommandDescriptor(id: "b", title: "Cmd B", icon: .symbol("b.circle")) { _ in .dismiss }, for: "ext")
        services.capabilities.register(rootSectionProvider: RootSectionProvider(id: "pinned", priority: 10) {
            ResultSection(id: "cards", title: "固定", items: [
                ResultItem(id: "pin1", title: "Pinned", icon: .symbol("pin"), actions: [])
            ])
        }, for: "widgets")

        usage.recordUse(of: "ext/a")

        let sections = await engine.sections(for: SearchQuery(raw: ""))
        #expect(sections.map(\.id) == ["widgets/pinned/cards", "recent", "commands"])
        #expect(sections[1].items.map(\.id) == ["ext/a"])
        #expect(sections[2].items.map(\.id) == ["ext/b"])
    }

    @Test("FuzzyMatcher scores Chinese Pinyin, initials, and camelCase safely off MainActor")
    func fuzzyMatcherOffMainActor() async {
        let matcher = FuzzyMatcher()
        let (weixinFull, weixinInitials, camelScore) = await Task.detached {
            let full = matcher.score(query: "weixin", title: "微信", keywords: [])
            let initials = matcher.score(query: "wx", title: "微信", keywords: [])
            let camel = matcher.score(query: "vsc", title: "VisualStudioCode", keywords: [])
            return (full, initials, camel)
        }.value

        #expect((weixinFull ?? 0) > 0.9)
        #expect((weixinInitials ?? 0) > 0.9)
        #expect((camelScore ?? 0) >= 0.75)
    }
}
