import AppKit
import SwiftUI

/// A screen in the launcher's navigation stack. The root page is the global search;
/// extensions push list, grid, form, detail, or custom interactive pages from actions.
enum LauncherPage {
    case list(any ListDataSource)
    case grid(any GridDataSource)
    case form(any FormDataSource)
    case detail(DetailPage)
    case custom(CustomPage)

    var title: String {
        switch self {
        case .list(let source): source.title
        case .grid(let source): source.title
        case .form(let source): source.title
        case .detail(let detail): detail.title
        case .custom(let custom): custom.title
        }
    }

    var icon: ItemIcon {
        switch self {
        case .list(let source): source.icon
        case .grid(let source): source.icon
        case .form(let source): source.icon
        case .detail(let detail): detail.icon
        case .custom(let custom): custom.icon
        }
    }

    var searchPlaceholder: String {
        switch self {
        case .list(let source): source.searchPlaceholder
        case .grid(let source): source.searchPlaceholder
        case .form, .detail, .custom: ""
        }
    }

    var initialQuery: String {
        switch self {
        case .list(let source): source.initialQuery
        case .grid(let source): source.initialQuery
        case .form, .detail, .custom: ""
        }
    }

    var initialSelectionID: String? {
        if case .list(let source) = self { return source.initialSelectionID }
        return nil
    }

    var isSearchable: Bool {
        switch self {
        case .list, .grid: true
        case .form, .detail, .custom: false
        }
    }

    func logKind(isRoot: Bool) -> StaticString {
        switch self {
        case .list: isRoot ? "root" : "list"
        case .grid: "grid"
        case .form: "form"
        case .detail: "detail"
        case .custom: "custom"
        }
    }
}

/// One emission from a list or grid data source; allows fast local results to render immediately
/// while slower async providers stream in with `isLoading == true`.
struct ListSnapshot {
    var sections: [ResultSection]
    var isLoading = false
}

protocol ListDataSource: AnyObject {
    var title: String { get }
    var icon: ItemIcon { get }
    var searchPlaceholder: String { get }
    var emptyText: String { get }
    /// Text already in the search field when the page opens.
    var initialQuery: String { get }
    /// A result chosen before the page opened. It may arrive in a later snapshot.
    var initialSelectionID: String? { get }

    func sections(for query: SearchQuery) async -> [ResultSection]
    /// Progressive stream of snapshots. Implement this to emit fast local results before slow
    /// network providers finish; default wraps `sections(for:)` into a single emission.
    func sectionStream(for query: SearchQuery) -> AsyncStream<ListSnapshot>

    /// A row of controls below the search field. Call `reload` after a change that affects the results.
    func toolbar(query: String, reload: @escaping () -> Void) -> AnyView?

    /// Content for the right-hand pane. Returning non-nil switches the page to a two-column
    /// layout: a compact list on the left, the selected item's detail on the right.
    func detail(for item: ResultItem) -> AnyView?
    var showsDetail: Bool { get }
}

extension ListDataSource {
    var emptyText: String { "没有结果" }
    var initialQuery: String { "" }
    var initialSelectionID: String? { nil }

    func sections(for query: SearchQuery) async -> [ResultSection] { [] }

    func sectionStream(for query: SearchQuery) -> AsyncStream<ListSnapshot> {
        AsyncStream { continuation in
            let task = Task {
                let result = await self.sections(for: query)
                if !Task.isCancelled {
                    continuation.yield(ListSnapshot(sections: result, isLoading: false))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func toolbar(query: String, reload: @escaping () -> Void) -> AnyView? { nil }
    func detail(for item: ResultItem) -> AnyView? { nil }
    var showsDetail: Bool { false }
}

/// A tool opened from the command list. Its examples can be run without typing.
final class QueryExamplesPage: ListDataSource {
    let title: String
    let icon: ItemIcon
    let searchPlaceholder: String
    private let examples: [String]
    private let results: (SearchQuery) async -> [ResultItem]

    init(manifest: ExtensionManifest, placeholder: String, examples: [String],
         results: @escaping (SearchQuery) async -> [ResultItem]) {
        title = manifest.title
        icon = manifest.icon
        searchPlaceholder = placeholder
        self.examples = examples
        self.results = results
    }

    func sections(for query: SearchQuery) async -> [ResultSection] {
        if query.isEmpty {
            let items = examples.map { example in
                ResultItem(id: example, title: example, icon: icon, actions: [
                    ItemAction("使用示例", systemImage: "arrow.turn.down.left") { _ in .setQuery(example) },
                ])
            }
            return [ResultSection(id: "examples", title: "示例", items: items)]
        }
        let items = await results(query)
        return items.isEmpty ? [] : [ResultSection(id: "results", title: nil, items: items)]
    }
}

/// A searchable grid page (e.g. emojis, icons, color swatches, image clipboard history).
/// Supports ←/→/↑/↓ keyboard navigation and full action menus.
protocol GridDataSource: AnyObject {
    var title: String { get }
    var icon: ItemIcon { get }
    var searchPlaceholder: String { get }
    var emptyText: String { get }
    var initialQuery: String { get }
    var columns: Int { get }
    var aspectRatio: CGFloat { get }

    func sections(for query: SearchQuery) async -> [ResultSection]
    func toolbar(query: String, reload: @escaping () -> Void) -> AnyView?
}

extension GridDataSource {
    var emptyText: String { "没有结果" }
    var initialQuery: String { "" }
    var columns: Int { 5 }
    var aspectRatio: CGFloat { 1 }
    func toolbar(query: String, reload: @escaping () -> Void) -> AnyView? { nil }
}

/// A structured form page submitted with ⌘↩ (e.g. quick note, snippet editor, task creation).
protocol FormDataSource: AnyObject {
    var title: String { get }
    var icon: ItemIcon { get }
    var submitTitle: String { get }
    var extraActions: [ItemAction] { get }

    func makeContent() -> AnyView
    func submit(context: ActionContext) async -> ActionOutcome
}

extension FormDataSource {
    var submitTitle: String { "提交" }
    var extraActions: [ItemAction] { [] }
}

struct DetailPage {
    var title: String
    var icon: ItemIcon
    var actions: [ItemAction]
    /// False for content that scrolls by itself, such as a `Form`.
    var wrapsInScrollView: Bool
    var content: AnyView

    init<Content: View>(
        title: String,
        icon: ItemIcon,
        actions: [ItemAction] = [],
        wrapsInScrollView: Bool = true,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.icon = icon
        self.actions = actions
        self.wrapsInScrollView = wrapsInScrollView
        self.content = AnyView(content())
    }
}

/// A freeform interactive page (e.g. AI Chat, window layout visualizers) that can optionally
/// intercept keyboard events before the launcher's default routing runs.
struct CustomPage {
    var title: String
    var icon: ItemIcon
    var actions: [ItemAction]
    var content: AnyView
    /// Return true to consume the key event.
    var onKeyDown: (@MainActor (NSEvent) -> Bool)?

    init<Content: View>(
        title: String,
        icon: ItemIcon,
        actions: [ItemAction] = [],
        onKeyDown: (@MainActor (NSEvent) -> Bool)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.icon = icon
        self.actions = actions
        self.onKeyDown = onKeyDown
        self.content = AnyView(content())
    }
}
