import AppKit
import Carbon.HIToolbox
import IOKit.hidsystem

protocol CleaningKeyboardBlocker: AnyObject {
    var isEnabled: Bool { get }
    func enable() throws
    func disable()
}

final class CleaningKeyboardTap: CleaningKeyboardBlocker {
    private var port: CFMachPort?
    private var source: CFRunLoopSource?

    var isEnabled: Bool {
        guard let port else { return false }
        return CFMachPortIsValid(port) && CGEvent.tapIsEnabled(tap: port) && !IsSecureEventInputEnabled()
    }

    func enable() throws {
        guard Permissions.accessibilityGranted else {
            Permissions.configureAccessibility()
            throw SystemControlError.unavailable("请允许 ANY 使用辅助功能，再重新开启「清理键盘」。")
        }
        guard !IsSecureEventInputEnabled() else {
            throw SystemControlError.unavailable("系统正在保护键盘输入，请退出密码输入框后重试。")
        }
        func makeTap(at location: CGEventTapLocation) -> CFMachPort? {
            CGEvent.tapCreate(tap: location, place: .headInsertEventTap, options: .defaultTap,
                eventsOfInterest: Self.eventMask, callback: { _, type, event, _ in
                    if CleaningKeyboardTap.blocks(type, event: event) { return nil }
                    return Unmanaged.passUnretained(event)
                }, userInfo: nil)
        }
        guard let tap = makeTap(at: .cghidEventTap) ?? makeTap(at: .cgSessionEventTap) else {
            throw SystemControlError.unavailable("无法拦截键盘，请检查 ANY 的辅助功能权限。")
        }
        port = tap
        guard let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
            disable()
            throw SystemControlError.unavailable("无法启动键盘拦截。")
        }
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    func disable() {
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        source = nil
        port = nil
    }

    nonisolated private static let systemDefined = CGEventType(rawValue: UInt32(NX_SYSDEFINED))!
    nonisolated static let eventMask = [CGEventType.keyDown, .keyUp, .flagsChanged, systemDefined]
        .reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }

    nonisolated static func blocks(_ type: CGEventType, event: CGEvent) -> Bool {
        switch type {
        case .keyDown, .keyUp, .flagsChanged:
            return true
        case systemDefined:
            // NX_SYSDEFINED also carries auxiliary mouse events. Only consume keyboard subtypes.
            guard let subtype = NSEvent(cgEvent: event)?.subtype.rawValue else { return false }
            return [NX_SUBTYPE_AUX_CONTROL_BUTTONS, NX_SUBTYPE_EJECT_KEY, NX_SUBTYPE_POWER_KEY,
                    NX_SUBTYPE_SLEEP_EVENT, NX_SUBTYPE_RESTART_EVENT, NX_SUBTYPE_SHUTDOWN_EVENT].contains(Int32(subtype))
        default:
            return false
        }
    }
}

/// The session owns both the filter and every way out of it. All transitions run on the main loop.
final class KeyboardCleaningSession: NSObject {
    private let blocker: any CleaningKeyboardBlocker
    private var panels: [ScreenSelectionPanel] = []
    private var watchdog: Timer?
    private var activity: NSObjectProtocol?
    private var host: (any ExtensionHost)?
    private var generation = 0
    private var panelRecoveryDeadline: ContinuousClock.Instant?

    init(blocker: any CleaningKeyboardBlocker = CleaningKeyboardTap()) {
        self.blocker = blocker
    }

    func start(using host: any ExtensionHost) async {
        guard self.host == nil, host.beginScreenSelection() else { return }
        self.host = host
        host.hideLauncher(animated: false)
        let startingGeneration = generation
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(environmentChanged(_:)), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(environmentChanged(_:)),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            workspace.addObserver(self, selector: #selector(interrupted(_:)), name: name, object: nil)
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(interrupted(_:)),
            name: Notification.Name("com.apple.screenIsLocked"), object: nil)

        // WindowServer can publish a newly ordered panel on the next display refresh.
        // Keep input enabled until every button passes an actual window hit test.
        do {
            let deadline = ContinuousClock.now + .milliseconds(500)
            while !showPanels() {
                guard ContinuousClock.now < deadline else { throw SystemControlError.unavailable("无法显示解除按钮。") }
                try await Task.sleep(for: .milliseconds(40))
                guard generation == startingGeneration else { return }
            }
            try blocker.enable()
            guard blocker.isEnabled else { throw SystemControlError.unavailable("键盘拦截未启用。") }
        } catch {
            guard generation == startingGeneration else { return }
            RuntimeLog.record("keyboardCleaning.start", .failed, component: "system", error: error)
            finish()
            host.showToast(error.localizedDescription, style: .failure)
            return
        }
        for panel in panels { (panel.contentView as? KeyboardCleaningView)?.showCleaningTitle() }
        activity = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled],
            reason: "保持键盘清理的解除按钮可见")
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        watchdog = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func environmentChanged(_ notification: Notification) { refresh() }
    @objc private func interrupted(_ notification: Notification) { finish() }

    private func refresh() {
        guard let host, watchdog != nil else { return }
        if blocker.isEnabled {
            if showPanels() {
                panelRecoveryDeadline = nil
                return
            }
            // Several screen and Space notifications can arrive in a single display refresh.
            let now = ContinuousClock.now
            if panelRecoveryDeadline == nil { panelRecoveryDeadline = now + .milliseconds(350) }
            if let panelRecoveryDeadline, now < panelRecoveryDeadline { return }
        }
        let reason: StaticString = blocker.isEnabled ? "panelLost" : "blockerDisabled"
        RuntimeLog.record("keyboardCleaning.abort", .failed, component: "system", tags: ["reason": reason])
        finish()
        host.showToast("键盘清理已中止，键盘已恢复。", style: .warning)
    }

    private func showPanels() -> Bool {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return false }
        var current: [ScreenSelectionPanel] = []
        for screen in screens {
            let panel: ScreenSelectionPanel
            if let existing = panels.first(where: { $0.frame == screen.frame }) {
                panel = existing
            } else {
                let overlay = KeyboardCleaningView { [weak self] in self?.finish() }
                if watchdog != nil { overlay.showCleaningTitle() }
                panel = ScreenSelectionPanel(screen: screen, overlay: overlay)
                panel.canHide = false
                panel.isMovable = false
                panel.isReleasedWhenClosed = false
                panel.backgroundColor = NSColor(white: 0.20, alpha: 0.96)
            }
            if !canClickRelease(on: panel) {
                panel.orderFrontRegardless()
                panel.display()
                CATransaction.flush()
            }
            current.append(panel)
        }
        // Put replacement panels on screen before removing any old exit buttons.
        for panel in panels where !current.contains(panel) { panel.orderOut(nil) }
        panels = current
        return panels.allSatisfy { canClickRelease(on: $0) }
    }

    private func canClickRelease(on panel: NSPanel) -> Bool {
        guard panel.isVisible, panel.isOnActiveSpace,
              let overlay = panel.contentView as? KeyboardCleaningView else { return false }
        overlay.layoutSubtreeIfNeeded()
        let button = overlay.releaseButton
        let center = CGPoint(x: button.bounds.midX, y: button.bounds.midY)
        let point = panel.convertPoint(toScreen: button.convert(center, to: nil))
        return panel.frame.contains(point)
            && NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == panel.windowNumber
    }

    func finish() {
        guard let host else { return }
        blocker.disable()
        self.host = nil
        generation += 1
        panelRecoveryDeadline = nil
        watchdog?.invalidate()
        watchdog = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        host.endScreenSelection()
    }
}

final class KeyboardCleaningView: NSView {
    private let title = NSTextField(labelWithString: "正在准备清理…")
    let releaseButton = CleaningReleaseButton(title: "解除", target: nil, action: nil)

    init(onRelease: @escaping () -> Void) {
        super.init(frame: .zero)
        title.font = .systemFont(ofSize: 32, weight: .semibold)
        title.textColor = .white
        releaseButton.onRelease = onRelease
        releaseButton.controlSize = .large
        releaseButton.bezelStyle = .rounded
        let stack = NSStackView(views: [title, releaseButton])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            releaseButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 112),
        ])
    }

    func showCleaningTitle() { title.stringValue = "键盘清理中" }

    required init?(coder: NSCoder) { nil }
}

/// Leave the action and key equivalent unset. Only a primary click that starts and ends inside releases the filter.
final class CleaningReleaseButton: NSButton {
    var onRelease: (() -> Void)?
    private var trackingClick = false

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        trackingClick = true
        highlight(true)
    }

    override func mouseDragged(with event: NSEvent) {
        highlight(trackingClick && bounds.contains(convert(event.locationInWindow, from: nil)))
    }

    override func mouseUp(with event: NSEvent) {
        let release = trackingClick && bounds.contains(convert(event.locationInWindow, from: nil))
        trackingClick = false
        highlight(false)
        if release { onRelease?() }
    }
}
