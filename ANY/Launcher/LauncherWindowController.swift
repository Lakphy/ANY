import AppKit
import Carbon.HIToolbox
import Observation
import SwiftUI

/// Pin state shared by the panel and its corner button.
@Observable
final class LauncherChrome {
    var isPinned = false {
        didSet {
            guard isPinned != oldValue else { return }
            onPinChanged?(isPinned)
        }
    }

    @ObservationIgnored var onPinChanged: ((Bool) -> Void)?

    func togglePin() {
        isPinned.toggle()
    }
}

final class LauncherWindowController: NSObject, NSWindowDelegate {
    let model: LauncherViewModel

    private let panel: LauncherPanel
    private let hostingView: NSHostingView<LauncherView>
    private let registry: ExtensionRegistry
    private let settings: AppSettings
    private let chrome: LauncherChrome
    private let onCaptureText: () -> Void
    private var keyMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private let dismissFade = AlphaFade()
    private var isHiding = false
    private var lastHiddenAt: Date?

    var onOpenSettings: (() -> Void)?

    init(model: LauncherViewModel, registry: ExtensionRegistry, settings: AppSettings, onCaptureText: @escaping () -> Void) {
        self.model = model
        self.registry = registry
        self.settings = settings
        self.onCaptureText = onCaptureText
        let chrome = LauncherChrome()
        let panel = LauncherPanel(contentRect: NSRect(origin: .zero, size: LauncherLayout.windowSize))
        self.chrome = chrome
        self.panel = panel
        self.hostingView = PanelHostingView(rootView: LauncherView(model: model, chrome: chrome, onCaptureText: onCaptureText))
        super.init()

        model.onShowActionMenu = { [weak self] in self?.showActionMenu() }
        chrome.onPinChanged = { [weak self] pinned in
            guard let self else { return }
            self.panel.isPinned = pinned
            if !pinned {
                self.restoreDefaultSize()
            }
        }
        // The panel fills whatever size the window currently is. Don't let the hosting view's
        // fitting size pull the window along with it.
        hostingView.sizingOptions = []
        hostingView.frame = NSRect(origin: .zero, size: LauncherLayout.windowSize)
        hostingView.wantsLayer = true
        panel.contentView = hostingView
        panel.delegate = self
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.keepPinnedInFront()
            }
        }
    }

    var isVisible: Bool { panel.isVisible && !isHiding }

    func toggle() {
        isVisible ? hide() : show()
    }

    func show(operation: UUID? = nil) {
        guard !isVisible else { return }
        if !isHiding {
            prepare(resetToRoot: shouldResetToRoot(), operation: operation)
        } else if let operation {
            model.beginSession(operation: operation)
        }
        present()
    }

    /// Always return to root search after a capture, independent of the normal reopen policy.
    func show(rootQuery: String, operation: UUID? = nil) {
        prepare(resetToRoot: true, rootQuery: rootQuery, operation: operation)
        present()
    }

    /// Shows the launcher already on `page`, or slides to it if the launcher is open.
    func open(_ page: LauncherPage, selecting itemID: String? = nil, operation: UUID? = nil) {
        Task {
            if isVisible {
                await model.open(page, selecting: itemID, animated: true)
            } else {
                if !isHiding { prepare(resetToRoot: true, operation: operation) }
                await model.open(page, selecting: itemID, animated: false)
                present()
            }
        }
    }

    /// Shows the launcher already on `source`, or slides to it if the launcher is open.
    func open(_ source: any ListDataSource, selecting itemID: String? = nil, operation: UUID? = nil) {
        open(.list(source), selecting: itemID, operation: operation)
    }

    private func shouldResetToRoot() -> Bool {
        guard let interval = settings.popToRootPolicy.interval else { return false }
        if interval <= 0 { return true }
        guard let lastHiddenAt else { return true }
        return Date.now.timeIntervalSince(lastHiddenAt) >= interval
    }

    private func prepare(resetToRoot: Bool, rootQuery: String = "", operation: UUID? = nil) {
        let op = operation ?? UUID()
        RuntimeLog.$operation.withValue(op) {
            registry.enabledExtensions.forEach { $0.launcherWillAppear() }
        }
        model.prepareForPresentation(resetToRoot: resetToRoot, rootQuery: rootQuery, operation: op)
        placeForPresentation()
    }

    /// The resized frame only lasts while pinned. Keep the top-left where the user left it.
    private func restoreDefaultSize() {
        guard panel.isVisible else { return }
        let size = LauncherLayout.windowSize
        var frame = panel.frame
        let top = frame.maxY
        frame.size = size
        frame.origin.y = top - size.height
        if let visible = NSScreen.screens.max(by: { lhs, rhs in
            area(lhs.visibleFrame.intersection(panel.frame)) < area(rhs.visibleFrame.intersection(panel.frame))
        })?.visibleFrame {
            if frame.maxX > visible.maxX { frame.origin.x = visible.maxX - frame.width }
            if frame.minX < visible.minX { frame.origin.x = visible.minX }
            if frame.minY < visible.minY { frame.origin.y = visible.minY }
            if frame.maxY > visible.maxY { frame.origin.y = visible.maxY - frame.height }
        }
        panel.setFrame(frame, display: true)
    }

    private func area(_ rect: NSRect) -> CGFloat {
        guard !rect.isNull, !rect.isEmpty else { return 0 }
        return rect.width * rect.height
    }

    /// A pinned panel comes back where the user left it. Anywhere else, recenter on the active screen.
    private func placeForPresentation() {
        if panel.isPinned, NSScreen.screens.contains(where: { $0.visibleFrame.intersects(panel.frame) }) {
            return
        }
        positionOnActiveScreen()
    }

    /// Clicking another app resigns key without ordering a floating panel behind that app's windows,
    /// but deactivation can still drop it. Pull it back while the user wants it pinned.
    private func keepPinnedInFront() {
        guard panel.isPinned, panel.isVisible, !isHiding else { return }
        panel.orderFrontRegardless()
    }

    private func present() {
        guard !isVisible else { return }
        let span = RuntimeLog.Span(id: model.sessionOperation)
        let wasHiding = isHiding
        stopDismissFade()
        isHiding = false
        panel.ignoresMouseEvents = false

        // Glass can't sample the backdrop while the window is translucent and falls back to an
        // opaque fill, so the window appears fully opaque and only the scale animates in.
        // SwiftUI doesn't redraw a hidden window, so flush the reset content before showing it.
        panel.alphaValue = 1
        hostingView.layoutSubtreeIfNeeded()
        hostingView.displayIfNeeded()
        panel.makeKeyAndOrderFront(nil)
        installKeyMonitor()

        animateScale(from: wasHiding ? Motion.dismissScale : Motion.presentScale, to: 1, spring: true)
        RuntimeLog.record("launcher.present", span: span, metrics: ["wasHiding": wasHiding ? 1 : 0])
    }

    func hide(animated: Bool = true) {
        guard panel.isVisible, !isHiding || !animated else { return }
        let dismissed = model.endSession()
        if let op = dismissed.operation {
            RuntimeLog.record(
                "launcher.dismissed",
                operation: op,
                metrics: ["executedAction": dismissed.hadAction ? 1 : 0],
                tags: ["page": dismissed.pageKind]
            )
        }
        isHiding = true
        lastHiddenAt = .now
        removeKeyMonitor()
        panel.ignoresMouseEvents = true
        guard animated else {
            // Stop the fade before ordering out, or its last tick can leave a visible panel at alpha 0.
            stopDismissFade()
            finishHiding()
            return
        }
        animateScale(from: 1, to: Motion.dismissScale, spring: false)
        dismissFade.animate(to: 0, duration: Motion.dismissDuration) { [weak self] value in
            self?.panel.alphaValue = value
        } completion: { [weak self] in
            self?.finishHiding()
        }
    }

    /// Stops the dismiss fade where it is and pins the panel at full opacity.
    private func stopDismissFade() {
        dismissFade.stop(at: 1)
        panel.alphaValue = 1
    }

    private func finishHiding() {
        model.cancelSearch()
        panel.alphaValue = 1
        panel.orderOut(nil)
        ScaleAnimation.reset(hostingView)
        isHiding = false
    }

    private func animateScale(from: CGFloat, to: CGFloat, spring: Bool) {
        let curve: ScaleAnimation.Curve = spring
            ? .spring(duration: 0.32, bounce: 0.22)
            : .easeIn(duration: Motion.dismissDuration)
        ScaleAnimation.animate(hostingView, from: from, to: to, curve: curve)
    }

    func windowDidResignKey(_ notification: Notification) {
        guard !isHiding, !panel.isPinned else { return }
        hide()
    }

    private func positionOnActiveScreen() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let size = LauncherLayout.windowSize
        let origin = NSPoint(
            x: visible.midX - size.width / 2,
            y: visible.minY + (visible.height - size.height) * 0.68
        )
        panel.setFrame(NSRect(origin: origin, size: size), display: false)
    }

    private func showActionMenu() {
        let actions = model.currentActions
        guard !actions.isEmpty, let contentView = panel.contentView else { return }

        let menu = ActionMenu(title: model.selectedItem?.title ?? model.pageTitle, actions: actions, isFormPage: model.isFormPage) { [weak self] index in
            self?.model.performAction(at: index)
        }

        // The hosting view is flipped, matching SwiftUI's global coordinates.
        let anchor: NSPoint
        if let row = model.selectedRowFrame, model.current.page.isSearchable {
            anchor = NSPoint(x: row.maxX - 260, y: row.maxY + 4)
        } else {
            let bounds = contentView.bounds
            anchor = NSPoint(x: bounds.maxX - 260, y: bounds.maxY - LauncherLayout.margin - LauncherLayout.footerHeight)
        }
        menu.popUp(at: anchor, in: contentView)
    }

    // MARK: - Keyboard routing

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            return self.handle(event) ? nil : event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
    }

    /// Returns true when the event was consumed by the launcher.
    private func handle(_ event: NSEvent) -> Bool {
        // Let the input method handle keys while composing (e.g. Pinyin candidates).
        if let editor = panel.firstResponder as? NSTextView, editor.hasMarkedText() {
            return false
        }

        // Custom pages may intercept keystrokes before default launcher routing.
        if case .custom(let custom) = model.current.page, let onKeyDown = custom.onKeyDown, onKeyDown(event) {
            return true
        }

        let keyCode = Int(event.keyCode)
        let modifiers = event.modifierFlags.intersection(KeyShortcut.relevantModifiers)
        let isReturn = keyCode == kVK_Return || keyCode == kVK_ANSI_KeypadEnter

        if keyCode == kVK_Tab, modifiers.isEmpty, !model.canGoBack, model.pendingConfirmation == nil,
           model.query.isEmpty, let editor = panel.firstResponder as? LauncherSearchTextView, editor.string.isEmpty {
            if !event.isARepeat { onCaptureText() }
            return true
        }

        // Selecting card text took focus from the search field. Anything but copying it gives
        // focus back first, so the keystroke still lands in the search.
        if panel.firstResponder is SelectableTextView, !(keyCode == kVK_ANSI_C && modifiers == .command) {
            focusSearchFieldNow()
        }

        // Typing in a page's own field (e.g. settings or a form): keys belong to that field.
        // ⌘↩ still submits a form, and Esc leaves the field (or pops a form page).
        if let editor = panel.firstResponder as? NSTextView, editor.isFieldEditor {
            if editor.handlePanelEditShortcut(event) { return true }
            if isReturn && modifiers == .command {
                switch model.current.page {
                case .form: model.performPrimary(); return true
                case .detail: model.performSecondary(); return true
                default: break
                }
            }
            guard keyCode == kVK_Escape else { return false }
            panel.makeFirstResponder(nil)
            if model.current.page.isSearchable {
                model.focusSearchField()
            } else if case .form = model.current.page {
                if !model.handleEscape() { hide() }
            }
            return true
        }

        if model.pendingConfirmation != nil {
            if isReturn {
                model.confirmPending()
            } else if keyCode == kVK_Escape {
                model.cancelPending()
            }
            return true
        }

        if keyCode == kVK_ANSI_C && modifiers == .command && copySelectedText() {
            return true
        }

        if let editor = panel.firstResponder as? LauncherSearchTextView {
            if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "v" {
                editor.paste(nil)
                return true
            }
            if isReturn && modifiers == .shift {
                editor.insertText("\n", replacementRange: editor.selectedRange())
                return true
            }
            // In a multiline query the arrows move the caret. Control-P/N still select results.
            if modifiers.isEmpty, [kVK_UpArrow, kVK_DownArrow, kVK_LeftArrow, kVK_RightArrow].contains(keyCode),
               editor.string.contains(where: \.isNewline) {
                return false
            }
        }

        // Form pages submit with ⌘↩, leaving plain ↩ to focused form controls.
        if case .form = model.current.page {
            if isReturn && modifiers == .command {
                model.performPrimary()
                return true
            }
        } else {
            if isReturn && modifiers.isEmpty {
                model.performPrimary()
                return true
            }
            if isReturn && modifiers == .command {
                model.performSecondary()
                return true
            }
        }

        switch keyCode {
        case kVK_UpArrow where modifiers.isEmpty,
             kVK_ANSI_P where modifiers == .control:
            model.moveSelectionVertically(by: -1)
            return true
        case kVK_DownArrow where modifiers.isEmpty,
             kVK_ANSI_N where modifiers == .control:
            model.moveSelectionVertically(by: 1)
            return true
        case kVK_LeftArrow where modifiers.isEmpty && isGridPage:
            model.moveSelection(by: -1)
            return true
        case kVK_RightArrow where modifiers.isEmpty && isGridPage:
            model.moveSelection(by: 1)
            return true
        case kVK_ANSI_K where modifiers == .command:
            showActionMenu()
            return true
        case kVK_Escape:
            if !model.handleEscape() { hide() }
            return true
        case kVK_Delete where modifiers.isEmpty && model.query.isEmpty && model.canGoBack:
            model.pop()
            return true
        case kVK_ANSI_Comma where modifiers == .command:
            onOpenSettings?()
            return true
        default:
            return model.performShortcut(matching: event)
        }
    }

    private var isGridPage: Bool {
        if case .grid = model.current.page { return true }
        return false
    }

    private func focusSearchFieldNow() {
        guard let editor = hostingView.firstSubview(of: LauncherSearchTextView.self) else {
            model.focusSearchField()
            return
        }
        editor.focusAtEnd()
    }

    /// ⌘C copies whatever text is selected: in the search field, in a card's selectable text, or in
    /// a rendered document. The panel has no Edit menu to route it.
    private func copySelectedText() -> Bool {
        let responder = panel.firstResponder
        if let editor = responder as? NSTextView, editor.selectedRange().length > 0 {
            editor.copy(nil)
            return true
        }
        if let text = TSXDocument.selectedText {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            return true
        }
        return false
    }
}

private extension NSView {
    func firstSubview<T: NSView>(of type: T.Type) -> T? {
        for subview in subviews {
            if let match = subview as? T ?? subview.firstSubview(of: type) { return match }
        }
        return nil
    }
}

/// Fades a value with an `NSAnimation` that can be stopped without snapping to its target.
/// `NSAnimationContext`'s animator proxy keeps running after a task is cancelled and writes the
/// final alpha when it ends.
@MainActor
final class AlphaFade {
    struct Run: Equatable {
        let token: Int
        let start: CGFloat
        let target: CGFloat

        func value(at progress: CGFloat) -> CGFloat {
            start + (target - start) * min(1, max(0, progress))
        }
    }

    private(set) var alpha: CGFloat
    private var animation: ProgressAnimation?
    private var token = 0
    private var run: Run?

    var activeRun: Run? { run }

    init(alpha: CGFloat = 1) {
        self.alpha = alpha
    }

    func animate(
        to target: CGFloat,
        duration: TimeInterval,
        curve: NSAnimation.Curve = .easeIn,
        onChange: @escaping (CGFloat) -> Void,
        completion: @escaping () -> Void
    ) {
        stop(at: alpha)
        let run = Run(token: token, start: alpha, target: target)
        self.run = run
        let animation = ProgressAnimation(duration: duration, animationCurve: curve)
        animation.animationBlockingMode = .nonblocking
        animation.frameRate = 60
        animation.onProgress = { [weak self] progress in
            MainActor.assumeIsolated {
                self?.apply(CGFloat(progress), run: run, onChange: onChange, completion: nil)
            }
        }
        animation.onComplete = { [weak self] in
            MainActor.assumeIsolated {
                self?.apply(1, run: run, onChange: onChange, completion: completion)
            }
        }
        self.animation = animation
        animation.start()
    }

    /// Applies one tick of `run`. A stopped or replaced fade ignores it, including a late progress of 1.
    @discardableResult
    func apply(_ progress: CGFloat, run: Run, onChange: (CGFloat) -> Void, completion: (() -> Void)?) -> Bool {
        guard run.token == token, self.run == run else { return false }
        alpha = run.value(at: progress)
        onChange(alpha)
        guard let completion else { return true }
        self.run = nil
        completion()
        return true
    }

    /// Invalidates the in-flight fade and pins `alpha`. Later ticks and its completion do nothing.
    func stop(at alpha: CGFloat) {
        token += 1
        run = nil
        let running = animation
        animation = nil
        running?.onProgress = nil
        running?.onComplete = nil
        running?.stop()
        self.alpha = alpha
    }
}

nonisolated private final class ProgressAnimation: NSAnimation, NSAnimationDelegate {
    var onProgress: ((NSAnimation.Progress) -> Void)?
    var onComplete: (() -> Void)?
    private var didStop = false

    override init(duration: TimeInterval, animationCurve: NSAnimation.Curve) {
        super.init(duration: duration, animationCurve: animationCurve)
        delegate = self
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        delegate = self
    }

    override var currentProgress: NSAnimation.Progress {
        didSet {
            guard !didStop else { return }
            onProgress?(currentProgress)
        }
    }

    func animationDidEnd(_ animation: NSAnimation) {
        guard !didStop else { return }
        onComplete?()
        onComplete = nil
    }

    func animationDidStop(_ animation: NSAnimation) {
        didStop = true
    }

    override func stop() {
        didStop = true
        onComplete = nil
        onProgress = nil
        super.stop()
    }
}
