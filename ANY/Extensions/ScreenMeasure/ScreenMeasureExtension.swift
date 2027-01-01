import AppKit

final class ScreenMeasureExtension: ANYExtension {
    let manifest = ExtensionManifest(
        id: "screen-measure",
        title: "屏幕测距",
        subtitle: "每次依次点击基准点和终点，测量偏移和距离",
        icon: .symbol("ruler")
    )

    private var session: ScreenMeasureSession?

    func activate(context: ExtensionContext) {
        let command = CommandDescriptor(
            id: "measure", title: manifest.title, subtitle: manifest.subtitle, icon: manifest.icon,
            keywords: ["屏幕选点", "距离", "坐标", "尺子", "screen ruler", "measure", "distance"],
            actionTitle: "开始测距", actionSymbol: "ruler"
        ) { [weak self] invocation in
            await self?.start(using: invocation.host)
            return .keepOpen
        }
        context.capabilities.register(command: command)
        let id = "\(manifest.id)/\(command.id)"
        context.capabilities.register(menuBarItem: MenuBarContribution(
            id: command.id, title: command.title, systemImage: "ruler"
        ) { host in host.invoke(commandID: id) })
    }

    private func start(using host: any ExtensionHost) async {
        // A grant revoked since setup sends the user back to the permission onboarding.
        guard session == nil, await host.confirmPermissions(), session == nil, host.beginScreenSelection() else { return }
        host.hideLauncher(animated: false)
        let picker = ScreenMeasureSession { [weak self] in
            self?.session = nil
            host.endScreenSelection()
        }
        session = picker
        picker.show()
    }

    func deactivate() {
        session?.finish()
    }
}

/// All stored positions are global AppKit points, including on mixed-scale displays.
struct ScreenMeasurement {
    let origin: CGPoint
    let end: CGPoint
    var dx: CGFloat { end.x - origin.x }
    var dy: CGFloat { origin.y - end.y }  // Positive toward the bottom of the screen.
    var distance: CGFloat { hypot(dx, dy) }

    init(from origin: CGPoint, to point: CGPoint) {
        self.origin = origin
        end = point
    }

    var readout: String {
        let format = FloatingPointFormatStyle<Double>.number.grouping(.never).precision(.fractionLength(0...1))
        let signed = format.sign(strategy: .always(includingZero: false))
        return "ΔX \(Double(dx).formatted(signed))   ΔY \(Double(dy).formatted(signed))   距离 \(Double(distance).formatted(format)) pt"
    }
}

final class ScreenMeasureSession {
    private var panels: [ScreenSelectionPanel] = []
    private var displayObserver: NSObjectProtocol?
    private var onFinish: (() -> Void)?
    private(set) var measurements: [ScreenMeasurement] = []
    private(set) var pendingOrigin: CGPoint?
    private(set) var pointer = NSEvent.mouseLocation

    init(onFinish: @escaping () -> Void) { self.onFinish = onFinish }

    func show() {
        for screen in NSScreen.screens {
            let view = ScreenMeasureView(frame: .zero)
            view.session = self
            let panel = ScreenSelectionPanel(screen: screen, overlay: view)
            panel.acceptsMouseMovedEvents = true
            panels.append(panel)
            panel.orderFrontRegardless()
            panel.makeFirstResponder(view)
        }
        guard let active = panels.first(where: { $0.frame.contains(pointer) }) ?? panels.first else {
            finish()
            return
        }
        active.makeKey()
        displayObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.finish() } }
    }

    func update(at point: CGPoint, pin: Bool) {
        if pin {
            if let origin = pendingOrigin {
                measurements.append(ScreenMeasurement(from: origin, to: point))
                pendingOrigin = nil
            } else {
                pendingOrigin = point
            }
        }
        pointer = point
        for panel in panels { panel.contentView?.needsDisplay = true }
    }

    func finish() {
        if let displayObserver { NotificationCenter.default.removeObserver(displayObserver) }
        displayObserver = nil
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        onFinish?()
        onFinish = nil
    }
}
