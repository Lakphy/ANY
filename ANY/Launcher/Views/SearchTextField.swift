import AppKit
import SwiftUI

/// The same editor keeps its selection and undo stack when a paste adds or removes line breaks.
struct SearchTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let font: NSFont
    let focusRequest: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.toolTip = "Shift + 回车换行"

        let editor = LauncherSearchTextView()
        editor.isRichText = false
        editor.drawsBackground = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isVerticallyResizable = true
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainerInset = .zero
        editor.textContainer?.lineFragmentPadding = 0
        editor.font = font
        editor.textColor = .labelColor
        editor.delegate = context.coordinator
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? LauncherSearchTextView else { return }
        context.coordinator.text = $text
        if editor.string != text {
            context.coordinator.edits.removeAllActions()
            editor.string = text
        }
        if editor.placeholder != placeholder {
            editor.placeholder = placeholder
            editor.setAccessibilityLabel(placeholder)
            editor.needsDisplay = true
        }
        let multiline = text.contains(where: \.isNewline)
        if context.coordinator.multiline != multiline {
            context.coordinator.multiline = multiline
            editor.isHorizontallyResizable = !multiline
            editor.autoresizingMask = multiline ? [.width] : []
            editor.textContainer?.widthTracksTextView = multiline
            if multiline {
                editor.setFrameSize(NSSize(width: scroll.contentSize.width, height: editor.frame.height))
            } else {
                editor.textContainer?.containerSize = editor.maxSize
            }
            scroll.hasVerticalScroller = multiline
            editor.sizeToFit()
            editor.scrollRangeToVisible(editor.selectedRange())
        }
        if context.coordinator.lastFocusRequest != focusRequest {
            context.coordinator.lastFocusRequest = focusRequest
            Task { editor.focusAtEnd() }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        guard text.contains(where: \.isNewline) else { return CGSize(width: width, height: lineHeight) }
        // Include the empty line after a trailing Return when measuring wrapped text.
        let bounds = (text + " ").boundingRect(
            with: CGSize(width: width, height: lineHeight * 4),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font]
        )
        return CGSize(width: width, height: min(lineHeight * 4, max(lineHeight * 2, ceil(bounds.height))))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        let edits = UndoManager()
        var text: Binding<String>
        var lastFocusRequest: Int?
        var multiline: Bool?

        init(text: Binding<String>) {
            self.text = text
        }

        func undoManager(for view: NSTextView) -> UndoManager? { edits }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? LauncherSearchTextView else { return }
            text.wrappedValue = editor.string
        }
    }
}

final class LauncherSearchTextView: NSTextView {
    var placeholder = ""

    func focusAtEnd() {
        guard window?.makeFirstResponder(self) == true else { return }
        let end = NSRange(location: string.utf16.count, length: 0)
        setSelectedRange(end)
        scrollRangeToVisible(end)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty, let font {
            (placeholder as NSString).draw(at: textContainerOrigin, withAttributes: [
                .font: font, .foregroundColor: NSColor.placeholderTextColor,
            ])
        }
    }

    override func insertTab(_ sender: Any?) { window?.selectNextKeyView(sender) }
    override func insertBacktab(_ sender: Any?) { window?.selectPreviousKeyView(sender) }
}
