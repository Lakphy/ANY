import AppKit
import SwiftUI

/// Applies the panel style to native scroll views, including ones created by Form
/// and ones mounted later inside extension cards. AppKit owns visibility and tracking.
final class PanelHostingView<Content: View>: NSHostingView<Content> {
    override func layout() {
        super.layout()
        styleScrollers(in: self)
    }

    private func styleScrollers(in view: NSView) {
        if let scroll = view as? NSScrollView {
            var insets = scroll.scrollerInsets
            if scroll.hasVerticalScroller {
                insets.top = Theme.Space.xs
                insets.bottom = Theme.Space.xs
            }
            if scroll.hasHorizontalScroller {
                insets.left = Theme.Space.xs
                insets.right = Theme.Space.xs
            }
            if !NSEdgeInsetsEqual(insets, scroll.scrollerInsets) {
                scroll.scrollerInsets = insets
            }

            // SwiftUI's controlSize affects the controls in a form, not its scrollers.
            let scrollers = [scroll.verticalScroller, scroll.horizontalScroller].compactMap { $0 }
            if scrollers.contains(where: { $0.controlSize != .small }) {
                for scroller in scrollers { scroller.controlSize = .small }
                scroll.tile()
            }
        }
        for child in view.subviews { styleScrollers(in: child) }
    }
}
