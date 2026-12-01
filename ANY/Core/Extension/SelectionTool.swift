import SwiftUI

/// Something ANY can do with text selected in any app, registered by an extension via
/// `context.capabilities.register(selectionTool:)`. The selection popup shows matching tools,
/// ordered by `relevance`, with a switcher in its header when several apply.
struct SelectionTool: Identifiable {
    let id: String
    let title: String
    let symbol: String
    /// How well this tool fits the selected text: `0` hides it, `0.5` is a general-purpose tool
    /// (such as translation), and `> 0.5` indicates a specific match (math, JSON, URL, color).
    let relevance: @MainActor (TextSelection) -> Double
    let makeSession: @MainActor (SelectionContext) -> any SelectionSession

    init(
        id: String,
        title: String,
        symbol: String,
        relevance: @escaping @MainActor (TextSelection) -> Double = { _ in 0.5 },
        makeSession: @escaping @MainActor (SelectionContext) -> any SelectionSession
    ) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.relevance = relevance
        self.makeSession = makeSession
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

    /// ↑ and ↓, e.g. to pick between several results. Returns false when there's nothing to move.
    func moveSelection(by delta: Int) -> Bool
    /// The popup closed or moved on to another tool; stop work in flight.
    func end()
}

extension SelectionSession {
    var accessory: AnyView? { nil }
    var copyableText: String? { nil }
    func moveSelection(by delta: Int) -> Bool { false }
    func end() {}
}
