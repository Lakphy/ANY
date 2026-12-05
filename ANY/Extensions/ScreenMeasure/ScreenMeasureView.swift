import AppKit
import Carbon.HIToolbox

final class ScreenMeasureView: NSView {
    weak var session: ScreenMeasureSession?
    private var tracking: NSTrackingArea?
    private var badges: [Badge] = []
    private var badgeCount = -1
    private var badgeBounds = CGRect.null

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved, .cursorUpdate],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    override func mouseMoved(with event: NSEvent) { update(event, pin: false) }
    override func mouseDragged(with event: NSEvent) { update(event, pin: false) }
    override func mouseDown(with event: NSEvent) { update(event, pin: true) }

    private func update(_ event: NSEvent, pin: Bool) {
        guard let window else { return }
        session?.update(at: window.convertPoint(toScreen: event.locationInWindow), pin: pin)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == kVK_Escape { cancelOperation(nil) }
    }

    override func cancelOperation(_ sender: Any?) { session?.finish() }

    override func draw(_ dirtyRect: NSRect) {
        // Even the space between markers must receive clicks over other apps.
        NSColor.black.withAlphaComponent(0.04).setFill()
        dirtyRect.fill(using: .copy)
        guard let session, let window else { return }
        let pointer = window.convertPoint(fromScreen: session.pointer)
        let activeScreen = bounds.contains(pointer)
        guard let origin = session.points.first else {
            if activeScreen { drawHint("点击设置基准点   ·   Esc 退出") }
            return
        }

        let start = window.convertPoint(fromScreen: origin)
        for point in session.points.dropFirst() {
            drawLine(from: start, to: window.convertPoint(fromScreen: point), preview: false)
        }
        drawLine(from: start, to: pointer, preview: true)

        // Only a new click (or new bounds) changes the pinned labels during pointer tracking.
        if badgeCount != session.points.count || badgeBounds != bounds {
            badges.removeAll(keepingCapacity: true)
            for (index, point) in session.points.enumerated() {
                let local = window.convertPoint(fromScreen: point)
                guard bounds.contains(local) else { continue }
                let title = index == 0 ? "基准点" : "\(index)   \(ScreenMeasurement(from: origin, to: point).readout)"
                let badge = Badge(title, near: local, within: bounds, avoiding: badges)
                badges.append(badge)
            }
            badgeCount = session.points.count
            badgeBounds = bounds
        }
        for badge in badges { badge.drawLeader() }
        for badge in badges { badge.draw() }
        for point in session.points {
            let local = window.convertPoint(fromScreen: point)
            let dot = NSBezierPath(ovalIn: CGRect(x: local.x - 3, y: local.y - 3, width: 6, height: 6))
            NSColor.black.setFill()
            dot.fill()
            NSColor.white.setStroke()
            dot.stroke()
        }
        if activeScreen {
            let live = ScreenMeasurement(from: origin, to: session.pointer)
            drawHint("\(live.readout)    ·    点击固定测量点   ·   Esc 退出")
        }
    }

    private func drawLine(from start: CGPoint, to end: CGPoint, preview: Bool) {
        let path = NSBezierPath()
        path.move(to: start)
        path.line(to: end)
        if preview { path.setLineDash([4, 4], count: 2, phase: 0) }
        NSColor.black.withAlphaComponent(0.65).setStroke()
        path.lineWidth = 3
        path.stroke()
        NSColor.white.setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    private func drawHint(_ text: String) {
        Badge(text, near: CGPoint(x: bounds.midX, y: bounds.minY + 36), within: bounds, centered: true).draw()
    }

    private struct Badge {
        let label: NSAttributedString
        let rect: CGRect
        let anchor: CGPoint

        init(_ text: String, near point: CGPoint, within bounds: CGRect, avoiding others: [Badge] = [],
             centered: Bool = false) {
            anchor = point
            label = NSAttributedString(string: text, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor.white,
            ])
            let size = label.size()
            let width = ceil(size.width) + 16
            let height = ceil(size.height) + 8
            let x = centered ? point.x - width / 2 : point.x + 9
            let y = centered ? point.y : point.y + 9
            let preferred = CGRect(x: max(2, min(x, bounds.maxX - width - 2)),
                                   y: max(2, min(y, bounds.maxY - height - 2)),
                                   width: width, height: height)
            // Nearby points share very similar preferred positions. Try rows on either side
            // so a second short measurement leaves the first readout legible.
            var placement = preferred
            if !others.isEmpty {
                search: for row in 0...Int(bounds.height / (height + 2)) {
                    for offset in (row == 0 ? [0] : [row, -row]) {
                        let candidate = preferred.offsetBy(dx: 0, dy: CGFloat(offset) * (height + 2))
                        if bounds.contains(candidate), !others.contains(where: { $0.rect.intersects(candidate) }) {
                            placement = candidate
                            break search
                        }
                    }
                }
            }
            rect = placement
        }

        func drawLeader() {
            let nearest = CGPoint(x: min(max(anchor.x, rect.minX), rect.maxX),
                                  y: min(max(anchor.y, rect.minY), rect.maxY))
            let line = NSBezierPath()
            line.move(to: anchor)
            line.line(to: nearest)
            NSColor.white.setStroke()
            line.stroke()
        }

        func draw() {
            NSColor.black.withAlphaComponent(0.84).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
            label.draw(at: CGPoint(x: rect.minX + 8, y: rect.minY + 4))
        }
    }
}
