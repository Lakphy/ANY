import AppKit
import OSLog

/// Decides what the launcher's hotkey opens: the selection popup beside text selected in the
/// frontmost app, or the launcher when nothing is selected. Its tools come from `CapabilityRegistry`,
/// filtered and ranked using the selected text.
final class SelectionController {
    private let settings: AppSettings
    private let decisions: CardDecisionService
    private let capabilities: CapabilityRegistry
    private let popup = SelectionPopupController()
    private var readTask: Task<Void, Never>?
    private static let maxLength = 5000
    private static let log = Logger(subsystem: "com.lakphy.any", category: "selection")

    init(settings: AppSettings, capabilities: CapabilityRegistry, decisions: CardDecisionService, host: any ExtensionHost) {
        self.decisions = decisions
        self.settings = settings
        self.capabilities = capabilities
        popup.host = host
    }

    func stop() {
        readTask?.cancel()
        popup.close(animated: false)
    }

    /// Shows the popup when text is selected in the frontmost app, and calls `otherwise` (opening
    /// the launcher) when nothing is, or the check isn't possible.
    func handleHotKey(otherwise: @escaping () -> Void) {
        readTask?.cancel()
        let hasRegisteredTools = !capabilities.selectionTools.isEmpty
        let wantsSelection = settings.hotKeyUsesSelection && hasRegisteredTools
        let hasAccess = SelectionReader.hasAccess(prompt: false)
        guard wantsSelection, hasAccess else {
            Self.log.info("launcher: enabled=\(self.settings.hotKeyUsesSelection) tools=\(self.capabilities.selectionTools.count) accessibility=\(hasAccess)")
            popup.close()
            otherwise()
            return
        }

        let shown = popup.selection
        let result = SelectionReader.accessibilitySelection()
        Self.log.info("frontmost=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-", privacy: .public) result=\(String(describing: result), privacy: .public)")
        switch result {
        case .selection(let selection):
            // The hotkey on text that's already showing closes it.
            if truncated(selection) == shown {
                popup.close()
            } else {
                popup.close(animated: false)
                present(selection)
            }
        case .empty:
            popup.close()
            otherwise()
        case .unsupported:
            // A synthesized ⌘C has to reach the app, not the popup.
            popup.close(animated: false)
            readTask = Task {
                let copied = await SelectionReader.copySelection()
                guard !Task.isCancelled else { return }
                guard let text = copied else {
                    Self.log.info("copy fallback: nothing copied")
                    otherwise()
                    return
                }
                let selection = TextSelection(text: text, bounds: nil)
                guard truncated(selection) != shown else { return }
                present(selection)
            }
        }
    }

    private func present(_ raw: TextSelection) {
        let selection = truncated(raw)
        let anchor = Self.anchor(for: selection.bounds, pointer: NSEvent.mouseLocation)
        popup.show(selection, near: anchor, toolID: popup.lastToolID) { [capabilities] in
            await capabilities.matchingSelectionTools(for: selection)
        } decide: { [decisions] matches in
            guard decisions.isEnabled(for: .selection) else { return nil }
            return await decisions.selectionTools(for: selection.text, matches: matches)
        }
    }

    private func truncated(_ selection: TextSelection) -> TextSelection {
        TextSelection(text: String(selection.text.prefix(Self.maxLength)), bounds: selection.bounds)
    }

    /// The selection itself when the app says where it is and it's a sensible size; otherwise the pointer.
    private static func anchor(for bounds: NSRect?, pointer: NSPoint) -> NSRect {
        if let bounds, bounds.height <= 240 { return bounds }
        return NSRect(x: pointer.x, y: pointer.y - 10, width: 0, height: 20)
    }
}
