import AppKit
import Observation
import SwiftUI

@Observable
final class LauncherViewModel {
    struct PageState: Identifiable {
        let id = UUID()
        let page: LauncherPage
        var query = ""
        var sections: [ResultSection] = []
        var selectedID: String?
        var pendingSelectionID: String?
        var hasLoaded = false
        var isLoading = false
    }

    struct PendingConfirmation {
        let confirmation: ItemAction.Confirmation
        let action: ItemAction
        let item: ResultItem?
        let isDestructive: Bool
    }

    private(set) var stack: [PageState]
    private(set) var pendingConfirmation: PendingConfirmation?
    /// Incremented whenever the search field should regain focus.
    private(set) var focusRequest = 0
    /// Incremented when the list should scroll the selection into view. Hover selection doesn't
    /// request scrolling, so the row under the pointer never jumps away.
    private(set) var scrollRequest = 0
    /// Direction of the latest page change, so the incoming page slides in from the right side.
    private(set) var isNavigatingForward = true

    /// Frame of the selected row in the panel's (flipped) coordinates, used to anchor the actions menu.
    @ObservationIgnored var selectedRowFrame: CGRect?
    @ObservationIgnored var onShowActionMenu: (() -> Void)?
    @ObservationIgnored weak var host: (any ExtensionHost)?
    @ObservationIgnored private let root: any ListDataSource
    @ObservationIgnored private let usage: UsageStore
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var pushTask: Task<Void, Never>?
    @ObservationIgnored private var lastHoverLocation: NSPoint?
    @ObservationIgnored private var userMovedSelection = false

    init(root: any ListDataSource, usage: UsageStore) {
        self.root = root
        self.usage = usage
        self.stack = [PageState(page: .list(root))]
    }

    // MARK: - Current page

    var current: PageState { stack[stack.endIndex - 1] }
    var canGoBack: Bool { stack.count > 1 }
    var isLoading: Bool { current.isLoading }

    var query: String {
        get { current.query }
        set {
            guard newValue != current.query else { return }
            userMovedSelection = false
            updateCurrent {
                $0.query = newValue
                // Carry the chosen provider (e.g. a search engine) through edits on a handed-off page.
                $0.pendingSelectionID = $0.page.initialSelectionID == nil ? nil : ($0.selectedID ?? $0.pendingSelectionID)
            }
            reload(preservingSelection: false)
        }
    }

    var pageTitle: String { current.page.title }
    var pageIcon: ItemIcon { current.page.icon }
    var searchPlaceholder: String { current.page.searchPlaceholder }

    var items: [ResultItem] { current.sections.flatMap(\.items) }

    var selectedItem: ResultItem? {
        guard let id = current.selectedID else { return nil }
        return items.first { $0.id == id }
    }

    var currentActions: [ItemAction] {
        switch current.page {
        case .list, .grid:
            selectedItem?.actions ?? []
        case .form(let source):
            [
                ItemAction(
                    source.submitTitle,
                    id: "form.submit",
                    systemImage: "checkmark.circle",
                    shortcut: .secondary
                ) { context in
                    await source.submit(context: context)
                },
            ] + source.extraActions
        case .detail(let detail):
            detail.actions
        case .custom(let custom):
            custom.actions
        }
    }

    static func shortcut(for action: ItemAction, at index: Int, isFormPage: Bool = false) -> KeyShortcut? {
        if isFormPage {
            return index == 0 ? (action.shortcut ?? .secondary) : action.shortcut
        }
        switch index {
        case 0: return .primary
        case 1: return .secondary
        default: return action.shortcut
        }
    }

    var isFormPage: Bool {
        if case .form = current.page { return true }
        return false
    }

    // MARK: - Lifecycle

    func prepareForPresentation(resetToRoot: Bool = true, rootQuery: String = "") {
        searchTask?.cancel()
        pushTask?.cancel()
        pendingConfirmation = nil
        if resetToRoot {
            stack = [PageState(page: .list(root), query: rootQuery)]
            userMovedSelection = false
        }
        focusRequest += 1
        lastHoverLocation = NSEvent.mouseLocation
        reload(preservingSelection: !resetToRoot)
    }

    func cancelSearch() {
        searchTask?.cancel()
    }

    func reloadCurrent(preservingSelection: Bool = true) {
        reload(preservingSelection: preservingSelection)
    }

    private func reload(preservingSelection: Bool) {
        let pageID = current.id
        let query = SearchQuery(raw: current.query)
        let previousIndex = items.firstIndex { $0.id == current.selectedID }

        switch current.page {
        case .list(let source):
            searchTask?.cancel()
            let span = RuntimeLog.Span()
            searchTask = Task {
                await RuntimeLog.$operation.withValue(span.id) {
                    var isFirstEmission = true
                    defer { RuntimeLog.record("search.finished", Task.isCancelled ? .cancelled : .ok, span: span) }
                    for await snapshot in source.sectionStream(for: query) {
                        guard !Task.isCancelled, let index = stack.firstIndex(where: { $0.id == pageID }) else { return }
                        let shouldPreserve = isFirstEmission ? preservingSelection : userMovedSelection
                        applySnapshot(snapshot, to: index, preservingSelection: shouldPreserve, previousIndex: previousIndex)
                        if isFirstEmission {
                            RuntimeLog.record("search.firstSnapshot", span: span, metrics: ["sections": snapshot.sections.count])
                            isFirstEmission = false
                        }
                    }
                }
            }
        case .grid(let source):
            searchTask?.cancel()
            searchTask = Task {
                let sections = await source.sections(for: query)
                guard !Task.isCancelled, let index = stack.firstIndex(where: { $0.id == pageID }) else { return }
                applySnapshot(ListSnapshot(sections: sections, isLoading: false), to: index, preservingSelection: preservingSelection, previousIndex: previousIndex)
            }
        case .form, .detail, .custom:
            break
        }
    }

    private func applySnapshot(
        _ snapshot: ListSnapshot,
        to index: Int,
        preservingSelection: Bool,
        previousIndex: Int?
    ) {
        let ids = snapshot.sections.flatMap { $0.items.map(\.id) }
        var selection = ids.first
        if let requested = stack[index].pendingSelectionID, ids.contains(requested) {
            selection = requested
            stack[index].pendingSelectionID = nil
            userMovedSelection = true
        } else if preservingSelection {
            if let selected = stack[index].selectedID, ids.contains(selected) {
                selection = selected
            } else if let previousIndex, !ids.isEmpty {
                selection = ids[min(previousIndex, ids.count - 1)]
            }
        }
        stack[index].sections = snapshot.sections
        if !snapshot.isLoading { stack[index].pendingSelectionID = nil }
        stack[index].selectedID = selection
        stack[index].hasLoaded = true
        stack[index].isLoading = snapshot.isLoading
        scrollRequest += 1
    }

    var pageToolbar: AnyView? {
        let reloadHandler: () -> Void = { [weak self] in
            self?.reload(preservingSelection: false)
            self?.focusSearchField()
        }
        switch current.page {
        case .list(let source): return source.toolbar(query: query, reload: reloadHandler)
        case .grid(let source): return source.toolbar(query: query, reload: reloadHandler)
        case .form, .detail, .custom: return nil
        }
    }

    func focusSearchField() {
        focusRequest += 1
    }

    func showActionMenu() {
        onShowActionMenu?()
    }

    // MARK: - Navigation

    /// Searchable pages are loaded before they're pushed, so they slide in already populated. Pages
    /// that open with an initial query (which may hit the network) slide in at once and stream in.
    func push(_ page: LauncherPage) {
        pushTask?.cancel()
        userMovedSelection = false
        if page.isSearchable, !page.initialQuery.isEmpty {
            isNavigatingForward = true
            withAnimation(Motion.page) {
                stack.append(PageState(page: page, query: page.initialQuery, pendingSelectionID: page.initialSelectionID))
            }
            focusRequest += 1
            reload(preservingSelection: false)
            return
        }
        pushTask = Task {
            let state = await Self.loadedState(for: page)
            guard !Task.isCancelled else { return }
            isNavigatingForward = true
            withAnimation(Motion.page) { stack.append(state) }
            focusRequest += 1
            scrollRequest += 1
        }
    }

    /// Jumps straight to `page` on top of the root page, e.g. for ⌘, → Settings or a command hotkey.
    func open(_ page: LauncherPage, selecting itemID: String? = nil, animated: Bool) async {
        if case .list(let top) = current.page, case .list(let target) = page, top === target {
            if let itemID, items.contains(where: { $0.id == itemID }) {
                withAnimation(Motion.selection) { select(itemID) }
                scrollRequest += 1
            }
            return
        }
        pushTask?.cancel()
        pendingConfirmation = nil
        userMovedSelection = false

        let hasQuery = page.isSearchable && !page.initialQuery.isEmpty
        let requestedID = itemID ?? page.initialSelectionID
        var state = hasQuery
            ? PageState(page: page, query: page.initialQuery, pendingSelectionID: requestedID)
            : await Self.loadedState(for: page)
        if let requestedID, state.sections.contains(where: { $0.items.contains { $0.id == requestedID } }) {
            state.selectedID = requestedID
        }
        isNavigatingForward = true
        var transaction = Transaction(animation: animated ? Motion.page : nil)
        transaction.disablesAnimations = !animated
        withTransaction(transaction) {
            stack.removeSubrange(1...)
            stack.append(state)
        }
        focusRequest += 1
        scrollRequest += 1
        if hasQuery {
            reload(preservingSelection: false)
        }
    }

    func open(_ source: any ListDataSource, selecting itemID: String? = nil, animated: Bool) async {
        await open(.list(source), selecting: itemID, animated: animated)
    }

    private static func loadedState(for page: LauncherPage) async -> PageState {
        var state = PageState(page: page)
        switch page {
        case .list(let source):
            for await snapshot in source.sectionStream(for: SearchQuery(raw: "")) {
                state.sections = snapshot.sections
                let ids = snapshot.sections.flatMap { $0.items.map(\.id) }
                state.selectedID = source.initialSelectionID.flatMap { ids.contains($0) ? $0 : nil } ?? ids.first
                state.hasLoaded = true
                state.isLoading = snapshot.isLoading
                break
            }
        case .grid(let source):
            state.sections = await source.sections(for: SearchQuery(raw: ""))
            state.selectedID = state.sections.first?.items.first?.id
            state.hasLoaded = true
        case .form, .detail, .custom:
            state.hasLoaded = true
        }
        return state
    }

    func pop() {
        guard canGoBack else { return }
        userMovedSelection = false
        isNavigatingForward = false
        withAnimation(Motion.page) { _ = stack.removeLast() }
        focusRequest += 1
        reload(preservingSelection: true)
    }

    /// Returns false when there's nothing left to unwind and the launcher should close.
    func handleEscape() -> Bool {
        if canGoBack {
            pop()
        } else if !query.isEmpty {
            query = ""
        } else {
            return false
        }
        return true
    }

    // MARK: - Selection

    func select(_ id: String) {
        userMovedSelection = true
        updateCurrent {
            $0.pendingSelectionID = nil
            $0.selectedID = id
        }
    }

    /// Selects the hovered row, but only when the pointer itself moved. Rows also report hover
    /// when keyboard navigation scrolls them under a resting pointer; those are ignored.
    func hoverSelect(_ id: String) {
        let location = NSEvent.mouseLocation
        guard location != lastHoverLocation else { return }
        lastHoverLocation = location
        guard current.selectedID != id else { return }
        withAnimation(Motion.hoverSelection) { select(id) }
    }

    func moveSelection(by delta: Int) {
        let ids = items.map(\.id)
        guard !ids.isEmpty else { return }
        let currentIndex = ids.firstIndex { $0 == current.selectedID } ?? -1
        let next = min(max(currentIndex + delta, 0), ids.count - 1)
        guard ids[next] != current.selectedID else { return }
        withAnimation(Motion.selection) { select(ids[next]) }
        scrollRequest += 1
    }

    /// Moves to the cell above or below. Each grid section is its own set of columns, so a short
    /// row (a handful of pins, for example) does not shift the column in the next section.
    func moveSelectionVertically(by direction: Int) {
        guard direction != 0 else { return }
        if case .grid(let source) = current.page {
            moveGridSelection(byRows: direction, columns: max(source.columns, 1))
        } else {
            moveSelection(by: direction)
        }
    }

    private func moveGridSelection(byRows direction: Int, columns: Int) {
        let sections = current.sections.map { $0.items.map(\.id) }.filter { !$0.isEmpty }
        guard !sections.isEmpty else { return }

        var sectionIndex = 0
        var itemIndex = 0
        if let selected = current.selectedID {
            for (index, items) in sections.enumerated() {
                if let found = items.firstIndex(of: selected) {
                    sectionIndex = index
                    itemIndex = found
                    break
                }
            }
        }

        let column = itemIndex % columns
        var section = sectionIndex
        var row = itemIndex / columns
        var moved = false
        let step = direction > 0 ? 1 : -1
        for _ in 0..<abs(direction) {
            guard let next = adjacentGridRow(from: section, row: row, step: step, sections: sections, columns: columns) else {
                break
            }
            section = next.section
            row = next.row
            moved = true
        }
        guard moved else { return }

        let items = sections[section]
        let rowStart = row * columns
        guard rowStart < items.count else { return }
        let rowLength = min(columns, items.count - rowStart)
        let index = rowStart + min(column, rowLength - 1)
        guard items[index] != current.selectedID else { return }
        userMovedSelection = true
        withAnimation(Motion.selection) {
            updateCurrent { $0.selectedID = items[index] }
        }
        scrollRequest += 1
    }

    private func adjacentGridRow(
        from section: Int,
        row: Int,
        step: Int,
        sections: [[String]],
        columns: Int
    ) -> (section: Int, row: Int)? {
        var section = section
        var row = row + step
        while row < 0 || row >= gridRowCount(sections[section].count, columns: columns) {
            if row < 0 {
                section -= 1
                guard section >= 0 else { return nil }
                row += gridRowCount(sections[section].count, columns: columns)
            } else {
                row -= gridRowCount(sections[section].count, columns: columns)
                section += 1
                guard section < sections.count else { return nil }
            }
        }
        return (section, row)
    }

    private func gridRowCount(_ itemCount: Int, columns: Int) -> Int {
        max((itemCount + columns - 1) / columns, 1)
    }

    // MARK: - Actions

    func performPrimary() {
        guard selectedItem?.isInteractive != true else { return }
        performAction(at: 0)
    }

    func performSecondary() {
        guard selectedItem?.isInteractive != true else { return }
        performAction(at: 1)
    }

    func performAction(at index: Int) {
        let actions = currentActions
        guard actions.indices.contains(index) else { return }
        perform(actions[index])
    }

    func performShortcut(matching event: NSEvent) -> Bool {
        guard let action = currentActions.first(where: { $0.shortcut?.matches(event) == true }) else { return false }
        perform(action)
        return true
    }

    func confirmPending() {
        guard let pending = pendingConfirmation else { return }
        withAnimation(Motion.overlay) { pendingConfirmation = nil }
        execute(pending.action, on: pending.item)
    }

    func cancelPending() {
        withAnimation(Motion.overlay) { pendingConfirmation = nil }
    }

    func perform(_ action: ItemAction, item: ResultItem? = nil) {
        let resolvedItem = item ?? selectedItem
        if let confirmation = action.confirmation {
            withAnimation(Motion.overlay) {
                pendingConfirmation = PendingConfirmation(
                    confirmation: confirmation,
                    action: action,
                    item: resolvedItem,
                    isDestructive: action.style == .destructive
                )
            }
            return
        }
        execute(action, on: resolvedItem)
    }

    private func execute(_ action: ItemAction, on item: ResultItem?) {
        guard let host else { return }
        if let item, !canGoBack {
            usage.recordUse(of: item.id)
        }
        let context = ActionContext(query: current.query, host: host)
        Task {
            let outcome = await action.handler(context)
            apply(outcome)
        }
    }

    func apply(_ outcome: ActionOutcome) {
        switch outcome {
        case .dismiss: host?.hideLauncher()
        case .keepOpen: break
        case .refresh: reload(preservingSelection: true)
        case .push(let page): push(page)
        case .pop: pop()
        case .setQuery(let text): query = text
        }
    }

    private func updateCurrent(_ update: (inout PageState) -> Void) {
        update(&stack[stack.endIndex - 1])
    }
}
