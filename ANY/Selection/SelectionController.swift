import AppKit
import OSLog

/// Decides what the launcher's hotkey opens: the selection popup beside text selected in the
/// frontmost app, or the launcher when nothing is selected. Its tools come from `CapabilityRegistry`,
/// filtered and ranked by each tool's `relevance(selection)`.
final class SelectionController {
    private let settings: AppSettings
    private let capabilities: CapabilityRegistry
    private let popup = SelectionPopupController()
    private var readTask: Task<Void, Never>?
    /// The system's permission prompt is shown once per launch, the first time it's needed.
    private var hasPromptedForAccess = false

    private static let maxLength = 5000
    private static let log = Logger(subsystem: "com.lakphy.any", category: "selection")

    init(settings: AppSettings, capabilities: CapabilityRegistry, host: any ExtensionHost) {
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
        let hasRegisteredTools = !capabilities.selectionTools.isEmpty
        let wantsSelection = settings.hotKeyUsesSelection && hasRegisteredTools
        let hasAccess = SelectionReader.hasAccess(prompt: wantsSelection && !hasPromptedForAccess)
        if wantsSelection && !hasAccess { hasPromptedForAccess = true }
        guard wantsSelection, hasAccess else {
            Self.log.info("launcher: enabled=\(self.settings.hotKeyUsesSelection) tools=\(self.capabilities.selectionTools.count) accessibility=\(hasAccess)")
            popup.close()
            otherwise()
            return
        }

        let shown = popup.selection
        readTask?.cancel()
        let result = SelectionReader.accessibilitySelection()
        Self.log.info("frontmost=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-", privacy: .public) result=\(String(describing: result), privacy: .public)")
        switch result {
        case .selection(let selection):
            // The hotkey on text that's already showing closes it.
            if truncated(selection) == shown {
                popup.close()
            } else {
                presentOrFallback(selection, otherwise: otherwise)
            }
        case .empty:
            popup.close()
            otherwise()
        case .unsupported:
            // A synthesized ⌘C has to reach the app, not the popup.
            popup.close(animated: false)
            readTask = Task {
                guard let text = await SelectionReader.copySelection() else {
                    Self.log.info("copy fallback: nothing copied")
                    otherwise()
                    return
                }
                let selection = TextSelection(text: text, bounds: nil)
                guard truncated(selection) != shown else { return }
                presentOrFallback(selection, otherwise: otherwise)
            }
        }
    }

    private func presentOrFallback(_ raw: TextSelection, otherwise: () -> Void) {
        let selection = truncated(raw)
        let matched = capabilities.matchingSelectionTools(for: selection)
        guard !matched.isEmpty else {
            otherwise()
            return
        }
        // If a specialized tool strongly matches (e.g. Calculator on a math expression), lead with it;
        // otherwise keep the user's last-used tool.
        let preferredToolID: String?
        if let top = matched.first, top.score > 0.5 {
            preferredToolID = top.tool.id
        } else {
            preferredToolID = popup.lastToolID
        }
        let anchor = Self.anchor(for: selection.bounds, pointer: NSEvent.mouseLocation)
        popup.show(selection, tools: matched.map(\.tool), toolID: preferredToolID, near: anchor)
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
