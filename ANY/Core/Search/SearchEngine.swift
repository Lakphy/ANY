import Foundation

/// The root page: aggregates capabilities from `CapabilityRegistry` concurrently and streams
/// snapshots so fast local results render on the first frame while async providers fill in.
final class SearchEngine: ListDataSource {
    let title = "ANY"
    let icon = ItemIcon.symbol("sparkle.magnifyingglass")
    let searchPlaceholder = "搜索应用、命令，或输入算式…"

    private let capabilities: CapabilityRegistry
    private let commands: CommandStore
    private let decisions: CardDecisionService?
    private let usage: UsageStore
    private let matcher = FuzzyMatcher()

    private static let recentLimit = 6
    private static let resultLimit = 60
    /// Instant results at or above this score always lead; weaker ones (such as a clipboard hit)
    /// follow the results when the query already matches an app or command by title prefix.
    static let strongInstantScore: Double = 100
    private static let strongMatchScore: Double = 0.8
    /// Exact match on a user-assigned or default command alias outranks coincidental title prefixes.
    private static let exactAliasBonus: Double = 50

    init(capabilities: CapabilityRegistry, commands: CommandStore, usage: UsageStore, decisions: CardDecisionService? = nil) {
        self.decisions = decisions
        self.capabilities = capabilities
        self.commands = commands
        self.usage = usage
    }

    func sections(for query: SearchQuery) async -> [ResultSection] {
        var latest: [ResultSection] = []
        for await snapshot in sectionStream(for: query) {
            latest = snapshot.sections
        }
        return latest
    }

    func sectionStream(for query: SearchQuery) -> AsyncStream<ListSnapshot> {
        let local = localSectionStream(for: query)
        guard !query.isEmpty, let decisions, decisions.isEnabled(for: .search) else { return local }
        return AsyncStream { continuation in
            let routing = SearchCardRouting(decisions: decisions, query: query.text, output: continuation)
            let task = Task {
                for await snapshot in local {
                    guard !Task.isCancelled else { break }
                    routing.update(snapshot)
                }
                await routing.pending?.value
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
                Task { @MainActor in routing.pending?.cancel() }
            }
        }
    }

    private func localSectionStream(for query: SearchQuery) -> AsyncStream<ListSnapshot> {
        AsyncStream { continuation in
            let task = Task {
                if query.isEmpty {
                    let sections = await emptyStateSections()
                    if !Task.isCancelled {
                        continuation.yield(ListSnapshot(sections: sections, isLoading: false))
                    }
                    continuation.finish()
                    return
                }

                await streamQuery(query, to: continuation)
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Empty state

    private func emptyStateSections() async -> [ResultSection] {
        let commandItems = registeredCommandItems().map(\.item)
        var allByID: [String: ResultItem] = Dictionary(
            commandItems.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        // Include fast search providers so recently used apps appear in "最近使用".
        let emptyQuery = SearchQuery(raw: "")
        for entry in capabilities.searchProviders where entry.provider.mode == .fast {
            guard entry.provider.canHandle?(emptyQuery) ?? true else { continue }
            for item in await entry.provider.items(emptyQuery) {
                let namespaced = namespacing(item, with: entry.extensionID)
                if allByID[namespaced.id] == nil {
                    allByID[namespaced.id] = namespaced
                }
            }
        }

        // Extension-contributed root sections / widgets (ordered by priority).
        var customSections: [ResultSection] = []
        for entry in capabilities.rootSectionProviders {
            if let section = await entry.provider.section(), !section.items.isEmpty {
                let items = section.items.map { namespacing($0, with: entry.extensionID) }
                customSections.append(ResultSection(id: "\(entry.qualifiedID)/\(section.id)", title: section.title, items: items))
            }
        }

        let recents = usage.recentIDs(limit: Self.recentLimit).compactMap { allByID[$0] }
        let recentIDs = Set(recents.map(\.id))
        let remainingCommands = commandItems.filter { !recentIDs.contains($0.id) }

        return (customSections + [
            ResultSection(id: "recent", title: "最近使用", items: recents),
            ResultSection(id: "commands", title: "命令", items: remainingCommands),
        ]).filter { !$0.items.isEmpty }
    }

    // MARK: - Active query (fast phase + concurrent async phase)

    private func streamQuery(_ query: SearchQuery, to continuation: AsyncStream<ListSnapshot>.Continuation) async {
        let commandEntries = registeredCommandItems(query: query.text.lowercased())
        let exactAliasCommandIDs = Set(
            commandEntries
                .filter { entry in entry.aliases.contains { $0.caseInsensitiveCompare(query.text) == .orderedSame } }
                .map(\.item.id)
        )

        var fastCandidates: [ResultItem] = commandEntries.map(\.item)

        // Inline command argument invocation via alias prefix (e.g. "<alias> <arg>").
        fastCandidates.append(contentsOf: aliasArgumentMatches(for: query))

        // Fast search providers (e.g. indexed applications).
        for entry in capabilities.searchProviders where entry.provider.mode == .fast {
            guard entry.provider.canHandle?(query) ?? true else { continue }
            let span = RuntimeLog.Span()
            let items = await entry.provider.items(query)
            Self.logProvider(entry.qualifiedID, span, items: items.count)
            fastCandidates.append(contentsOf: items.map { namespacing($0, with: entry.extensionID) })
        }

        // Fast instant providers (e.g. calculator, URL detector, clipboard match).
        for entry in capabilities.instantProviders where entry.provider.mode == .fast {
            guard entry.provider.canHandle?(query) ?? true else { continue }
            let span = RuntimeLog.Span()
            var count = 0
            for await items in entry.provider.stream(query) {
                count = items.count
                fastCandidates.append(contentsOf: items.map { namespacing($0, with: entry.extensionID) })
                break
            }
            Self.logProvider(entry.qualifiedID, span, items: count)
        }

        // Fallbacks (e.g. search engines, translate fallback).
        for entry in capabilities.fallbackProviders {
            let span = RuntimeLog.Span()
            let items = entry.provider.items(query)
            Self.logProvider(entry.qualifiedID, span, items: items.count)
            fastCandidates.append(contentsOf: items.map { namespacing($0, with: entry.extensionID) })
        }

        guard !Task.isCancelled else { return }

        // Only schedule async providers whose `canHandle` guard matches this query.
        let asyncSearch = capabilities.searchProviders.filter {
            $0.provider.mode == .async && ($0.provider.canHandle?(query) ?? true)
        }
        let asyncInstant = capabilities.instantProviders.filter {
            $0.provider.mode == .async && ($0.provider.canHandle?(query) ?? true)
        }
        let hasAsyncWork = !asyncSearch.isEmpty || !asyncInstant.isEmpty

        var latestSections = await rank(fastCandidates, query: query, exactAliasIDs: exactAliasCommandIDs)
        guard !Task.isCancelled else { return }
        continuation.yield(ListSnapshot(sections: latestSections, isLoading: hasAsyncWork))

        guard hasAsyncWork else { return }

        // Run all matching async providers concurrently, merging and yielding only when items change.
        var asyncSlices: [String: [ResultItem]] = [:]

        await withTaskGroup(of: Void.self) { group in
            let (updateStream, updateContinuation) = AsyncStream<(String, [ResultItem])>.makeStream()

            for entry in asyncSearch {
                group.addTask {
                    let span = RuntimeLog.Span()
                    var count = 0
                    defer { Self.logProvider(entry.qualifiedID, span, items: count) }
                    let items = await entry.provider.items(query)
                    count = items.count
                    guard !Task.isCancelled else { return }
                    let namespaced = await MainActor.run {
                        items.map { self.namespacing($0, with: entry.extensionID) }
                    }
                    updateContinuation.yield(("search:\(entry.qualifiedID)", namespaced))
                }
            }

            for entry in asyncInstant {
                group.addTask {
                    let span = RuntimeLog.Span()
                    var sawFirst = false
                    defer { if !sawFirst { Self.logProvider(entry.qualifiedID, span, items: 0) } }
                    let stream = await MainActor.run { entry.provider.stream(query) }
                    for await items in stream {
                        if !sawFirst {
                            Self.logProvider(entry.qualifiedID, span, items: items.count)
                            sawFirst = true
                        }
                        guard !Task.isCancelled else { break }
                        let namespaced = await MainActor.run {
                            items.map { self.namespacing($0, with: entry.extensionID) }
                        }
                        updateContinuation.yield(("instant:\(entry.qualifiedID)", namespaced))
                    }
                }
            }

            let merger = Task {
                for await (sliceID, items) in updateStream {
                    guard !Task.isCancelled else { break }
                    let previousWasEmpty = asyncSlices[sliceID]?.isEmpty ?? true
                    if items.isEmpty && previousWasEmpty { continue }
                    asyncSlices[sliceID] = items
                    let combined = fastCandidates + asyncSlices.values.flatMap { $0 }
                    latestSections = await rank(combined, query: query, exactAliasIDs: exactAliasCommandIDs)
                    guard !Task.isCancelled else { break }
                    continuation.yield(ListSnapshot(sections: latestSections, isLoading: true))
                }
            }

            await group.waitForAll()
            updateContinuation.finish()
            await merger.value
        }

        guard !Task.isCancelled else { return }
        continuation.yield(ListSnapshot(sections: latestSections, isLoading: false))
    }

    private nonisolated static func logProvider(_ id: String, _ span: RuntimeLog.Span, items: Int) {
        let outcome: RuntimeLog.Outcome = Task.isCancelled ? .cancelled : (span.elapsedMs >= 100 ? .slow : .ok)
        RuntimeLog.record("search.provider", outcome, component: id, span: span, metrics: ["results": items])
    }

    enum QueryShape: String, Sendable {
        case calculator
        case weather
        case flight
        case currency
        case translatePrefix = "translate-prefix"
        case url
        case aliasArgument = "alias-argument"
        case plain

        var logTag: StaticString {
            switch self {
            case .calculator: "calculator"
            case .weather: "weather"
            case .flight: "flight"
            case .currency: "currency"
            case .translatePrefix: "translate-prefix"
            case .url: "url"
            case .aliasArgument: "alias-argument"
            case .plain: "plain"
            }
        }
    }

    func queryShape(for query: SearchQuery, snapshot: ListSnapshot) -> QueryShape {
        guard !query.isEmpty else { return .plain }
        let ids = snapshot.sections.flatMap { $0.items.map(\.id) }
        if ids.contains("weather/forecast") { return .weather }
        if ids.contains("flight/status") { return .flight }
        if ids.contains("currency/conversion") { return .currency }
        if ids.contains("calculator/result") || ids.contains("calculator/plot") { return .calculator }
        if ids.contains("web-search/open-url") { return .url }
        if ids.contains(where: { $0.hasPrefix("translate/result.") }) { return .translatePrefix }
        if capabilities.instantProviders.contains(where: { $0.qualifiedID == "translate/prefix" && ($0.provider.canHandle?(query) ?? false) }) {
            return .translatePrefix
        }
        if ids.contains(where: { $0.hasSuffix("#arg") }) { return .aliasArgument }
        return .plain
    }

    // MARK: - Commands & Aliases

    private func registeredCommandItems(query: String = "") -> [(item: ResultItem, aliases: [String])] {
        capabilities.commands.compactMap { registered in
            let descriptor = registered.descriptor
            let aliases = commands.allAliases(for: registered.qualifiedID, descriptor: descriptor)
            if descriptor.excludedSearchTerms.contains(query),
               !aliases.contains(where: { $0.caseInsensitiveCompare(query) == .orderedSame }) {
                return nil
            }
            let primaryAlias = commands.alias(for: registered.qualifiedID, default: descriptor.defaultAlias)
            let accessory = primaryAlias.isEmpty ? nil : primaryAlias

            let action = ItemAction(
                descriptor.actionTitle ?? descriptor.title,
                id: registered.qualifiedID,
                systemImage: descriptor.actionSymbol ?? "play.fill",
                style: descriptor.isDestructive ? .destructive : .regular,
                confirmation: descriptor.confirmation
            ) { context in
                await descriptor.run(CommandInvocation(argument: nil, query: context.query, host: context.host))
            }

            let item = ResultItem(
                id: registered.qualifiedID,
                title: descriptor.title,
                subtitle: descriptor.subtitle,
                icon: descriptor.icon,
                accessory: accessory,
                keywords: descriptor.keywords + aliases,
                kind: .command,
                actions: [action]
            )
            return (item, aliases)
        }
    }

    /// Matches `<alias> <argument>` for commands that accept an inline argument, offering a direct
    /// high-ranking entry to run the command with that argument.
    private func aliasArgumentMatches(for query: SearchQuery) -> [ResultItem] {
        let trimmedLeading = query.raw.drop { $0.isWhitespace }
        guard let spaceIndex = trimmedLeading.firstIndex(where: \.isWhitespace) else { return [] }
        let prefix = String(trimmedLeading[..<spaceIndex]).lowercased()
        let argument = trimmedLeading[spaceIndex...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefix.isEmpty, !argument.isEmpty else { return [] }

        var matches: [ResultItem] = []
        for registered in capabilities.commands {
            let descriptor = registered.descriptor
            guard descriptor.argument != nil else { continue }

            let aliases = commands.allAliases(for: registered.qualifiedID, descriptor: descriptor)
            guard aliases.contains(where: { $0.lowercased() == prefix }) else { continue }

            let action = ItemAction(
                descriptor.actionTitle ?? descriptor.title,
                id: "\(registered.qualifiedID).arg",
                systemImage: descriptor.actionSymbol ?? "arrow.right.circle",
                style: descriptor.isDestructive ? .destructive : .regular,
                confirmation: descriptor.confirmation
            ) { context in
                await descriptor.run(CommandInvocation(argument: argument, query: context.query, host: context.host))
            }

            matches.append(ResultItem(
                id: "\(registered.qualifiedID)#arg",
                title: "\(descriptor.title)：\(argument)",
                subtitle: descriptor.subtitle ?? "按 ↩ 运行",
                icon: descriptor.icon,
                accessory: prefix,
                kind: .instant(score: Self.strongInstantScore - 1),
                actions: [action]
            ))
        }
        return matches
    }

    // MARK: - Ranking (fuzzy scoring off MainActor)

    private func rank(
        _ candidates: [ResultItem],
        query: SearchQuery,
        exactAliasIDs: Set<String>
    ) async -> [ResultSection] {
        let span = RuntimeLog.Span()
        var instant: [(item: ResultItem, score: Double)] = []
        var searchable: [ResultItem] = []
        var fallbacks: [ResultItem] = []

        for item in candidates {
            switch item.kind {
            case .instant(let score):
                instant.append((item, score))
            case .fallback:
                fallbacks.append(item)
            case .application, .command:
                searchable.append(item)
            }
        }

        // Snapshot Sendable fields and run fuzzy + pinyin scoring off the main actor.
        let inputs = searchable.map { FuzzyMatcher.Candidate(title: $0.title, keywords: $0.keywords) }
        let queryText = query.text
        let matcher = self.matcher
        let scores: [Double?] = await Task.detached(priority: .userInitiated) {
            inputs.map { matcher.score(query: queryText, candidate: $0) }
        }.value

        var matched: [(item: ResultItem, score: Double)] = []
        var hasStrongMatch = false

        for (item, match) in zip(searchable, scores) {
            let isExactAlias = exactAliasIDs.contains(item.id)
            guard let baseMatch = match ?? (isExactAlias ? 1.0 : nil) else { continue }
            let aliasBonus = isExactAlias ? Self.exactAliasBonus : 0
            matched.append((item, baseMatch * 100 + aliasBonus + usage.boost(for: item.id)))
            if baseMatch >= Self.strongMatchScore || isExactAlias {
                hasStrongMatch = true
            }
        }

        instant.sort { $0.score > $1.score }
        matched.sort { $0.score > $1.score || ($0.score == $1.score && $0.item.title < $1.item.title) }

        let (leading, trailing) = hasStrongMatch
            ? (instant.filter { $0.score >= Self.strongInstantScore }, instant.filter { $0.score < Self.strongInstantScore })
            : (instant, [])

        let sections = [
            ResultSection(id: "instant", title: nil, items: leading.map(\.item)),
            ResultSection(id: "results", title: "结果", items: matched.prefix(Self.resultLimit).map(\.item)),
            ResultSection(id: "instant-trailing", title: nil, items: trailing.map(\.item)),
            ResultSection(id: "fallback", title: "使用 “\(query.text)” 进行…", items: fallbacks),
        ].filter { !$0.items.isEmpty }
        let outputs = sections.reduce(0) { $0 + $1.items.count }
        RuntimeLog.record("search.rank", span: span, metrics: ["candidates": candidates.count, "outputs": outputs])
        return sections
    }

    private func namespacing(_ item: ResultItem, with extensionID: String) -> ResultItem {
        if item.id.hasPrefix("\(extensionID)/") { return item }
        var copy = item
        copy.id = "\(extensionID)/\(item.id)"
        return copy
    }
}

/// Keeps a decision across progressive snapshots with the same candidate IDs. New cards
/// supersede an outstanding request. Ordinary rows and updated card contents always stay live.
private final class SearchCardRouting {
    let decisions: CardDecisionService
    let query: String
    let output: AsyncStream<ListSnapshot>.Continuation
    private(set) var pending: Task<Void, Never>?
    private var candidates: Set<String> = []
    private var snapshot = ListSnapshot(sections: [], isLoading: false)
    private var order: [String]?

    init(decisions: CardDecisionService, query: String, output: AsyncStream<ListSnapshot>.Continuation) {
        self.decisions = decisions
        self.query = query
        self.output = output
    }

    func update(_ snapshot: ListSnapshot) {
        self.snapshot = snapshot
        let cards = snapshot.sections.flatMap(\.items).filter { $0.card != nil }
        let optional = cards.filter { !$0.isDirectAnswer }
        let ids = Set(optional.map(\.id))
        if ids != candidates {
            pending?.cancel()
            pending = nil
            candidates = ids
            order = nil
            if !optional.isEmpty {
                let choices = optional.map { CardDecisionService.Candidate(id: $0.id, title: $0.decisionTitle) }
                pending = Task {
                    let ids = await decisions.order(for: .search, text: query, candidates: choices)
                    guard !Task.isCancelled else { return }
                    order = ids
                    pending = nil
                    publish()
                }
            }
        }
        publish()
    }

    private func publish() {
        // nil after a failed decision restores the latest local ranking, including non-card rows.
        guard let ids = pending == nil ? order : [] else {
            output.yield(snapshot)
            return
        }
        let cards = snapshot.sections.flatMap(\.items).filter { $0.card != nil }
        let byID = Dictionary(cards.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var ordered = (cards.filter(\.isDirectAnswer) + ids.compactMap { byID[$0] }).makeIterator()
        let sections: [ResultSection] = snapshot.sections.compactMap { section in
            let items = section.items.compactMap { $0.card == nil ? $0 : ordered.next() }
            return items.isEmpty ? nil : ResultSection(id: section.id, title: section.title, items: items)
        }
        output.yield(ListSnapshot(sections: sections, isLoading: pending != nil || snapshot.isLoading))
    }
}
