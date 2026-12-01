import Carbon.HIToolbox
import Foundation
import Testing
@testable import ANY

@MainActor
struct CapabilityAndLifecycleTests {
    @Test("Disabling an extension automatically tears down every registered capability")
    func deactivationCleansUpAllCapabilities() {
        let services = makeIsolatedServices()
        let registry = ExtensionRegistry(services: services)
        let host = SpyExtensionHost()

        let ext = MockExtension(id: "demo") { context in
            context.capabilities.register(command: CommandDescriptor(
                id: "run",
                title: "Run Demo",
                icon: .symbol("play")
            ) { _ in .dismiss })
            context.capabilities.register(searchProvider: SearchProvider(id: "items") { _ in [] })
            context.capabilities.register(instantProvider: InstantAnswerProvider(id: "instant") { _ in [] })
            context.capabilities.register(fallbackProvider: FallbackProvider(id: "fallback") { _ in [] })
            context.capabilities.register(rootSectionProvider: RootSectionProvider(id: "widget") { nil })
            context.capabilities.register(selectionTool: SelectionTool(id: "tool", title: "Tool", symbol: "wand.and.stars") { _ in
                StubSelectionSession()
            })
            context.capabilities.register(urlRoute: URLRouteHandler(id: "route") { _, _ in true })
            context.capabilities.register(menuBarItem: MenuBarContribution(id: "menu", title: "Demo") { _ in })
        }

        registry.register(ext)
        registry.activateEnabled(host: host)

        #expect(ext.activateCount == 1)
        #expect(services.capabilities.commands.count == 1)
        #expect(services.capabilities.searchProviders.count == 1)
        #expect(services.capabilities.instantProviders.count == 1)
        #expect(services.capabilities.fallbackProviders.count == 1)
        #expect(services.capabilities.rootSectionProviders.count == 1)
        #expect(services.capabilities.selectionTools.count == 1)
        #expect(services.capabilities.urlRoutes.count == 1)
        #expect(services.capabilities.menuBarItems.count == 1)

        registry.setEnabled(false, for: "demo")

        #expect(ext.deactivateCount == 1)
        #expect(services.capabilities.commands.isEmpty)
        #expect(services.capabilities.searchProviders.isEmpty)
        #expect(services.capabilities.instantProviders.isEmpty)
        #expect(services.capabilities.fallbackProviders.isEmpty)
        #expect(services.capabilities.rootSectionProviders.isEmpty)
        #expect(services.capabilities.selectionTools.isEmpty)
        #expect(services.capabilities.urlRoutes.isEmpty)
        #expect(services.capabilities.menuBarItems.isEmpty)
    }

    @Test("Non-disableable core extensions stay enabled even if setEnabled(false) is called")
    func coreExtensionCannotBeDisabled() {
        let services = makeIsolatedServices()
        let registry = ExtensionRegistry(services: services)
        let host = SpyExtensionHost()
        let core = MockExtension(id: "core", canBeDisabled: false)

        registry.register(core)
        registry.activateEnabled(host: host)
        registry.setEnabled(false, for: "core")

        #expect(registry.isEnabled("core"))
        #expect(core.deactivateCount == 0)
    }

    @Test("CommandStore manages visibility, alias overrides, and exclusive hotkey bindings")
    func commandStoreOverridesAndHotKeyDeduplication() {
        let defaults = makeIsolatedDefaults()
        let store = CommandStore(defaults: defaults)
        var hotKeyEvents: [(String, HotKey?)] = []
        store.onHotKeyChange = { hotKeyEvents.append(($0, $1)) }

        let cmdA = "ext/a"
        let cmdB = "ext/b"
        let shortcut = HotKey(keyCode: UInt32(kVK_ANSI_V), carbonModifiers: UInt32(cmdKey | optionKey))

        // Alias override and explicit clear
        #expect(store.alias(for: cmdA, default: "tr") == "tr")
        store.setAlias("fy", for: cmdA, default: "tr")
        #expect(store.alias(for: cmdA, default: "tr") == "fy")
        store.setAlias("", for: cmdA, default: "tr")
        #expect(store.alias(for: cmdA, default: "tr") == "")

        // Binding the same global hotkey to cmdB automatically clears cmdA
        store.setHotKey(shortcut, for: cmdA)
        #expect(store.hotKey(for: cmdA) == shortcut)
        store.setHotKey(shortcut, for: cmdB)
        #expect(store.hotKey(for: cmdA) == nil)
        #expect(store.hotKey(for: cmdB) == shortcut)

        // Disabling cmdB notifies hotkey removal; re-enabling restores it
        store.setEnabled(false, for: cmdB)
        #expect(!store.isEnabled(cmdB))
        #expect(hotKeyEvents.last?.0 == cmdB && hotKeyEvents.last?.1 == nil)
        store.setEnabled(true, for: cmdB)
        #expect(hotKeyEvents.last?.0 == cmdB && hotKeyEvents.last?.1 == shortcut)

        // Persistence round-trip
        let reloaded = CommandStore(defaults: defaults)
        #expect(reloaded.alias(for: cmdA, default: "tr") == "")
        #expect(reloaded.hotKey(for: cmdB) == shortcut)
    }

    @Test("CommandStore migrates legacy SystemExtension hiddenCommandIDs exactly once")
    func commandStoreMigratesLegacyHiddenCommands() throws {
        let defaults = makeIsolatedDefaults()
        let legacyData = try JSONEncoder().encode(Set(["restart", "shut-down"]))
        defaults.set(legacyData, forKey: "extension.system.hiddenCommandIDs")

        let store = CommandStore(defaults: defaults)
        #expect(!store.isEnabled("system/restart"))
        #expect(!store.isEnabled("system/shut-down"))
        #expect(store.isEnabled("system/lock-screen"))

        // Re-enabling persists and is not overwritten on next launch
        store.setEnabled(true, for: "system/restart")
        let nextLaunch = CommandStore(defaults: defaults)
        #expect(nextLaunch.isEnabled("system/restart"))
        #expect(!nextLaunch.isEnabled("system/shut-down"))
    }

    @Test("AIService migrates legacy Translate AI configuration without clobbering existing config")
    func aiServiceMigratesLegacyTranslateConfig() throws {
        let defaults = makeIsolatedDefaults()
        let secrets = InMemorySecretStore()

        defaults.set(try JSONEncoder().encode(LanguageModelAPI.messages), forKey: "extension.translate.aiAPI")
        defaults.set(try JSONEncoder().encode("https://proxy.example.com/v1"), forKey: "extension.translate.aiBaseURL")
        defaults.set(try JSONEncoder().encode("claude-sonnet"), forKey: "extension.translate.aiModel")
        secrets.set("sk-legacy-123", forAccount: "extension.translate.aiAPIKey")

        let ai = AIService(defaults: defaults, secretStore: secrets)
        #expect(ai.api == .messages)
        #expect(ai.baseURL == "https://proxy.example.com/v1")
        #expect(ai.model == "claude-sonnet")
        #expect(ai.apiKey == "sk-legacy-123")
        #expect(ai.isConfigured)
        #expect(secrets.string(forAccount: "service.ai.apiKey") == "sk-legacy-123")

        // User edits platform AI config; subsequent launch must keep new values
        ai.model = "gpt-5"
        let reloaded = AIService(defaults: defaults, secretStore: secrets)
        #expect(reloaded.model == "gpt-5")
    }

    @Test("URL routing dispatches commands and extension routes while rejecting disabled or unknown targets")
    func urlRoutingDispatch() {
        let services = makeIsolatedServices()
        let host = SpyExtensionHost()
        var handledSubpath: String?

        services.capabilities.register(command: CommandDescriptor(
            id: "ping",
            title: "Ping",
            icon: .symbol("bell")
        ) { _ in .dismiss }, for: "demo")

        services.capabilities.register(urlRoute: URLRouteHandler(id: "open", pathPrefix: "detail") { url, _ in
            handledSubpath = url.path
            return true
        }, for: "demo")

        // Command route with query argument
        let cmdURL = URL(string: "any://commands/demo/ping?text=hello")!
        #expect(services.capabilities.route(url: cmdURL, host: host, commands: services.commands))
        #expect(host.invokedCommands.count == 1)
        #expect(host.invokedCommands[0].commandID == "demo/ping")
        #expect(host.invokedCommands[0].argument == "hello")

        // Disabled command is rejected
        services.commands.setEnabled(false, for: "demo/ping")
        #expect(!services.capabilities.route(url: cmdURL, host: host, commands: services.commands))

        // Unknown command is rejected
        let unknownURL = URL(string: "any://commands/demo/missing")!
        #expect(!services.capabilities.route(url: unknownURL, host: host, commands: services.commands))

        // Extension custom URL route
        let extURL = URL(string: "any://extensions/demo/detail/42")!
        #expect(services.capabilities.route(url: extURL, host: host, commands: services.commands))
        #expect(handledSubpath == "/demo/detail/42")
    }

    @Test("Selection tools filter out zero-relevance matches and sort descending by relevance")
    func selectionToolRelevanceRanking() {
        let registry = CapabilityRegistry()
        registry.register(selectionTool: SelectionTool(
            id: "general",
            title: "Translate",
            symbol: "translate",
            relevance: { _ in 0.5 },
            makeSession: { _ in StubSelectionSession() }
        ), for: "translate")
        registry.register(selectionTool: SelectionTool(
            id: "math",
            title: "Calc",
            symbol: "plus",
            relevance: { $0.text.contains("+") ? 0.95 : 0 },
            makeSession: { _ in StubSelectionSession() }
        ), for: "calc")

        let mathMatches = registry.matchingSelectionTools(for: TextSelection(text: "2 + 2", bounds: nil))
        #expect(mathMatches.map(\.tool.id) == ["math", "general"])

        let proseMatches = registry.matchingSelectionTools(for: TextSelection(text: "hello world", bounds: nil))
        #expect(proseMatches.map(\.tool.id) == ["general"])
    }

    @Test("Root sections and menu bar items maintain deterministic priority ordering")
    func priorityOrdering() {
        let registry = CapabilityRegistry()
        registry.register(rootSectionProvider: RootSectionProvider(id: "low", priority: 10) { nil }, for: "a")
        registry.register(rootSectionProvider: RootSectionProvider(id: "high", priority: 100) { nil }, for: "b")
        registry.register(rootSectionProvider: RootSectionProvider(id: "mid", priority: 50) { nil }, for: "c")

        #expect(registry.rootSectionProviders.map(\.qualifiedID) == ["b/high", "c/mid", "a/low"])

        registry.register(menuBarItem: MenuBarContribution(id: "second", title: "2", order: 20) { _ in }, for: "a")
        registry.register(menuBarItem: MenuBarContribution(id: "first", title: "1", order: 5) { _ in }, for: "b")
        #expect(registry.menuBarItems.map(\.item.title) == ["1", "2"])
    }
}
