import SwiftUI

/// An extension resolves a selection using local data. Only the active match starts a session.
struct SelectionTool: Identifiable {
    /// Higher scores appear first. Translation uses 0.5, with explicit formats above it.
    struct Match: Identifiable {
        let id: String
        let title: String
        let symbol: String
        let score: Double
        var decisionTitle: String? = nil
        var alwaysAvailable = false
        var isDirectAnswer = false
        let makeSession: @MainActor (SelectionContext) -> any SelectionSession
    }

    let id: String
    let match: @MainActor (_ qualifiedID: String, _ selection: TextSelection) async -> Match?

    init(
        id: String,
        title: String,
        symbol: String,
        alwaysAvailable: Bool = false,
        relevance: @escaping @MainActor (TextSelection) -> Double = { _ in 0.5 },
        makeSession: @escaping @MainActor (SelectionContext) -> any SelectionSession
    ) {
        self.id = id
        match = { qualifiedID, selection in
            let score = relevance(selection)
            guard score > 0 else { return nil }
            return Match(id: qualifiedID, title: title, symbol: symbol, score: score, alwaysAvailable: alwaysAvailable, makeSession: makeSession)
        }
    }

    /// Reuses local search results and actions. Network-backed cards fetch in their view's task.
    init(
        id: String, manifest: ExtensionManifest, score: Double,
        canHandle: (@MainActor (SearchQuery) -> Bool)? = nil,
        expandedItems: (@MainActor (SearchQuery) async -> [ResultItem])? = nil,
        items: @escaping @MainActor (SearchQuery) async -> [ResultItem]
    ) {
        let symbol: String
        if case .symbol(let name) = manifest.icon {
            symbol = name
        } else {
            symbol = "square.grid.2x2"
        }
        self.init(id: id, title: manifest.title, symbol: symbol, score: score, canHandle: canHandle,
                  expandedItems: expandedItems, items: items)
    }

    init(
        id: String, title: String, symbol: String, score: Double, alwaysAvailable: Bool = false,
        canHandle: (@MainActor (SearchQuery) -> Bool)? = nil,
        expandedItems: (@MainActor (SearchQuery) async -> [ResultItem])? = nil,
        items: @escaping @MainActor (SearchQuery) async -> [ResultItem]
    ) {
        self.id = id
        match = { qualifiedID, selection in
            let query = SearchQuery(raw: selection.text)
            guard score > 0, !query.isEmpty, canHandle?(query) != false else { return nil }
            let results = await items(query)
            guard !results.isEmpty else { return nil }
            let decisionTitle = results.count == 1 ? results[0].decisionTitle : nil
            return Match(id: qualifiedID, title: title, symbol: symbol, score: score,
                         decisionTitle: decisionTitle, alwaysAvailable: alwaysAvailable,
                         isDirectAnswer: results.contains(where: \.isDirectAnswer)) { _ in
                SelectionCardSession(items: results) { selectedID in
                    .list(SelectionResultsPage(title: title, icon: .symbol(symbol), query: query.text,
                                               items: results, selectedID: selectedID) { edited in
                        if let expandedItems { return await expandedItems(edited) }
                        guard !edited.isEmpty else { return [] }
                        guard canHandle?(edited) != false else { return [] }
                        return await items(edited)
                    })
                }
            }
        }
    }
}

struct SelectionContext {
    let selection: TextSelection
    /// Hiding the launcher through this host closes the popup instead, so actions such as
    /// `ItemAction.paste` put their text in place of the selection.
    let host: any ExtensionHost
}

/// One tool working on one selection: what the popup shows and what its keys do.
protocol SelectionSession: AnyObject {
    /// Shown in the popup header next to the tool, e.g. translation's language menu.
    var accessory: AnyView? { get }
    var content: AnyView { get }
    /// Listed in the popup's footer. The first runs with ↩ and the second with ⌘↩; the rest by
    /// their own shortcut. `.dismiss` closes the popup.
    var actions: [ItemAction] { get }
    /// What ⌘C copies when no text in the popup is selected.
    var copyableText: String? { get }

    /// Called once, before end(), so a tool can transfer ownership of live work.
    func expandedPage() -> LauncherPage

    /// ↑ and ↓, e.g. to pick between several results. Returns false when there's nothing to move.
    func moveSelection(by delta: Int) -> Bool
    /// The popup closed or moved on to another tool; stop work in flight.
    func end()
}

/// Keep the selected item, its actions and any observable models captured by its card.
/// Only an edit runs the local provider again. Opening a card must never start a global search.
final class SelectionResultsPage: ListDataSource {
    let title: String
    let icon: ItemIcon
    let initialQuery: String
    let initialSelectionID: String?
    var searchPlaceholder: String { "输入新的\(title)查询…" }
    private let original: [ResultItem]
    private let results: @MainActor (SearchQuery) async -> [ResultItem]

    init(title: String, icon: ItemIcon, query: String, items: [ResultItem], selectedID: String?,
         results: @escaping @MainActor (SearchQuery) async -> [ResultItem]) {
        self.title = title
        self.icon = icon
        initialQuery = query
        initialSelectionID = selectedID
        original = items
        self.results = results
    }

    func sections(for query: SearchQuery) async -> [ResultSection] {
        let items = query.text == initialQuery ? original : await results(query)
        return items.isEmpty ? [] : [ResultSection(id: "results", title: nil, items: items)]
    }
}

extension SelectionSession {
    var accessory: AnyView? { nil }
    var copyableText: String? { nil }
    func moveSelection(by delta: Int) -> Bool { false }
    func end() {}
}

@Observable
private final class SelectionCardSession: SelectionSession {
    private let items: [ResultItem]
    private let openResults: (String) -> LauncherPage
    private var index = 0
    var copyableText: String? { item.selectionOutput?() }

    init(items: [ResultItem], openResults: @escaping (String) -> LauncherPage) {
        self.items = items
        self.openResults = openResults
    }

    private var item: ResultItem { items[index] }

    func expandedPage() -> LauncherPage {
        item.expandedPage?() ?? openResults(item.id)
    }

    var actions: [ItemAction] {
        let actions = item.actions.filter { $0.confirmation == nil && $0.style == .regular }
        guard item.selectionOutput != nil else { return actions }
        // An invalid amount must not turn Return into the next action (e.g. opening settings).
        guard let copyableText else { return [] }
        return [.copy(copyableText, title: "复制结果", shortcut: nil), .paste(copyableText)] + actions
    }

    var accessory: AnyView? {
        guard items.count > 1 else { return nil }
        return AnyView(Picker("选择结果", selection: Binding(get: { self.index }, set: { self.index = $0 })) {
            ForEach(items.indices, id: \.self) { i in Text(self.items[i].title).tag(i) }
        }.labelsHidden().controlSize(.small))
    }

    func moveSelection(by delta: Int) -> Bool {
        let next = index + delta
        guard items.indices.contains(next) else { return false }
        index = next
        return true
    }

    var content: AnyView {
        AnyView(Group {
            if let card = item.card {
                card
            } else {
                HStack(spacing: Theme.Space.m) {
                    ItemIconView(icon: item.icon, size: Theme.IconSize.hero)
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        Text(item.title).font(Theme.Typography.headline)
                        if let subtitle = item.subtitle {
                            Text(subtitle).font(Theme.Typography.callout).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .id(item.id)
        .padding(Theme.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.fill.quaternary, in: Theme.itemShape(radius: Theme.Radius.card)))
    }
}
