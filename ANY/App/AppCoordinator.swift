import AppKit

enum LauncherHotKeyAction: Equatable {
    /// Screen selection is in progress; leave the screen alone.
    case ignore
    case hide
    /// A required permission is missing; show the permission onboarding instead.
    case onboard
    case present
}

enum LauncherHotKeyPolicy {
    static func action(hotKeySuppressed: Bool, launcherVisible: Bool, permissionsReady: Bool) -> LauncherHotKeyAction {
        if hotKeySuppressed { return .ignore }
        if launcherVisible { return .hide }
        return permissionsReady ? .present : .onboard
    }
}

/// Owns the app's long-lived services and wires them together.
final class AppCoordinator {
    let settings = AppSettings()
    let services: ServiceContainer
    let registry: ExtensionRegistry

    private let usage = UsageStore()
    private let toasts = ToastController()
    private var suppressesLauncherHotKey = false
    private lazy var launcher = makeLauncher()
    private lazy var settingsPage = SettingsDataSource(settings: settings, registry: registry)
    private lazy var selection = SelectionController(settings: settings, capabilities: services.capabilities, decisions: services.cardDecisions, host: self)
    private lazy var permissions = PermissionGate(probe: SystemPermissionProbe(), readiness: services.permissionReadiness)
    private var pendingHotKey: Task<Void, Never>?
    private lazy var onboarding = makeOnboarding()
    private var hasOnboarding = false

    private static let launcherHotKeyID = "launcher.toggle"

    init() {
        let launchID = ANYMain.launchSpan.id
        let initSpan = RuntimeLog.Span(id: launchID)
        let keychainSpan = RuntimeLog.Span(id: launchID)
        let services = ServiceContainer()
        RuntimeLog.record("app.startup.keychain", span: keychainSpan)
        self.services = services
        self.registry = ExtensionRegistry(services: services)
        let registerSpan = RuntimeLog.Span(id: launchID)
        BuiltinExtensions.all(services: services).forEach(registry.register)
        RuntimeLog.record("app.startup.registerExtensions", span: registerSpan, metrics: ["count": registry.extensions.count])
        RuntimeLog.record("app.startup.coordinatorInit", span: initSpan)
    }

    private var health: RuntimeHealth?

    func start() {
        let launchID = ANYMain.launchSpan.id
        let span = RuntimeLog.Span(id: launchID)
        RuntimeLog.record("app.start", .started, span: span)
        health = RuntimeHealth()
        let activateSpan = RuntimeLog.Span(id: launchID)
        registry.activateEnabled(host: self)
        RuntimeLog.record("app.startup.activateExtensions", span: activateSpan, metrics: ["count": registry.enabledExtensions.count])
        let hotKeySpan = RuntimeLog.Span(id: launchID)
        registerLauncherHotKey()
        RuntimeLog.record("app.startup.hotKeyRegistered", span: hotKeySpan)
        DispatchQueue.main.async {
            RuntimeLog.record("app.startup.hotKeyReady", span: ANYMain.launchSpan)
        }
        // Nothing is requested at launch. The onboarding lists what's missing and the user grants
        // each permission from there.
        if !permissions.hasCompletedOnboarding { presentPermissionOnboarding(reason: "first-launch") }
        Task {
            await permissions.refresh()
            let missing = permissions.required.filter { permissions.state(of: $0) != .granted }
            RuntimeLog.record("permissions.check", missing.isEmpty ? .ok : .failed, metrics: ["missing": missing.count])
            if permissions.needsOnboarding && !onboarding.isVisible { presentPermissionOnboarding(reason: "missing") }
        }
        RuntimeLog.record("app.services.ready", span: span)
        settings.onHotKeyChange = { [weak self] in self?.registerLauncherHotKey() }
    }

    func stop() {
        // A normal quit ends the guide. If System Settings kills ANY mid-guide instead, this
        // doesn't run and the guide resumes on the next launch.
        permissions.stopGuide()
        health = nil
        RuntimeLog.record("app.stop")
        services.hotKeys.unregisterAll()
        selection.stop()
        registry.deactivateAll()
    }

    @discardableResult
    func handleURL(_ url: URL) -> Bool {
        guard requirePermissions(reason: "url") else {
            RuntimeLog.record("url.route", .skipped, component: "permissions")
            return false
        }
        let handled = services.capabilities.route(url: url, host: self)
        RuntimeLog.record("url.route", handled ? .ok : .skipped)
        return handled
    }

    private func registerLauncherHotKey() {
        let hotKey = settings.hotKey.hotKey
        if !services.hotKeys.register(id: Self.launcherHotKeyID, hotKey: hotKey, handler: { [weak self] in
            self?.handleHotKey()
        }) {
            toasts.show(Toast(message: "快捷键 \(hotKey.displayText) 注册失败，可能已被占用", style: .warning))
        }
    }

    /// Closes an open launcher; otherwise text selected in the frontmost app gets the selection
    /// popup, and anything else opens the launcher. Leave screen selection sessions uninterrupted.
    private func handleHotKey() {
        // A press while permissions are still being confirmed would open ANY twice.
        guard pendingHotKey == nil else { return }
        let operation = UUID()
        let span = RuntimeLog.Span(id: operation)
        pendingHotKey = Task {
            defer { pendingHotKey = nil }
            // Hiding or ignoring needs no check. Opening ANY re-confirms every permission first,
            // including screen recording and automation, which can be revoked at any time.
            let opens = !suppressesLauncherHotKey && !launcher.isVisible
            let ready = opens ? await confirmReady(operation: operation) : true
            let action = LauncherHotKeyPolicy.action(
                hotKeySuppressed: suppressesLauncherHotKey,
                launcherVisible: launcher.isVisible,
                permissionsReady: ready
            )
            switch action {
            case .ignore:
                return
            case .hide:
                launcher.hide()
            case .onboard:
                presentPermissionOnboarding(reason: "hotkey")
            case .present:
                selection.handleHotKey(operation: operation, needsAccess: { [weak self] in
                    self?.permissions.noteMissing(.accessibility)
                    self?.presentPermissionOnboarding(reason: "selection")
                }, otherwise: { [weak self] in
                    self?.launcher.show(operation: operation)
                    RuntimeLog.record("hotkey.launcher.presented", span: span)
                })
            }
        }
    }

    private func confirmReady(operation: UUID? = nil) async -> Bool {
        let span = RuntimeLog.Span(id: operation ?? UUID())
        let ready = await permissions.confirmReady()
        RuntimeLog.record("permissions.confirm", ready ? .ok : .failed, span: span)
        return ready
    }

    /// Runs a menu bar action once every permission is confirmed; otherwise shows the onboarding.
    /// Running later also lets the menu finish closing before the panel takes key focus.
    func performWhenReady(reason: String, _ action: @escaping () -> Void) {
        Task {
            guard await confirmReady() else {
                presentPermissionOnboarding(reason: reason)
                return
            }
            action()
        }
    }

    /// True when ANY is ready to use; otherwise shows the permission onboarding.
    private func requirePermissions(reason: String) -> Bool {
        guard permissions.checkReady() else {
            presentPermissionOnboarding(reason: reason)
            return false
        }
        return true
    }

    private func presentPermissionOnboarding(reason: String) {
        RuntimeLog.record("permissions.onboarding.presented", component: reason)
        launcher.hide(animated: false)
        onboarding.show()
    }

    /// System Settings asks to quit and reopen ANY after a Screen Recording grant. ANY doesn't need
    /// it, so during onboarding it stays open, re-checks, and moves on to the next step.
    func declinesPermissionRestart() -> Bool {
        let sender = PermissionQuitPolicy.currentQuitSender
        guard PermissionQuitPolicy.declinesQuit(senderBundleID: sender, onboardingVisible: onboardingVisible) else { return false }
        RuntimeLog.record("permissions.restart.declined", component: sender)
        Task { await permissions.refresh() }
        return true
    }

    private var onboardingVisible: Bool {
        hasOnboarding && onboarding.isVisible
    }

    private func makeOnboarding() -> PermissionOnboardingWindowController {
        hasOnboarding = true
        let controller = PermissionOnboardingWindowController(gate: permissions) { [settings] in settings.hotKey.hotKey.displayText }
        controller.onFinish = { [weak self] in
            RuntimeLog.record("permissions.onboarding.completed")
            self?.launcher.show()
        }
        return controller
    }

    private func captureText() {
        guard beginScreenSelection() else { return }
        let originalQuery = launcher.model.query
        launcher.hide(animated: false)
        Task {
            var query = originalQuery
            defer { endScreenSelection() }
            do {
                guard let image = try await ScreenCaptureWorker.selectImage() else {
                    launcher.show(rootQuery: originalQuery)
                    return
                }
                // Vision can take longer the first time macOS prepares its recognition model.
                let progress = Task {
                    try await Task.sleep(for: .seconds(1))
                    showToast("正在识别文字，首次使用可能需要稍候…", style: .info)
                }
                defer { progress.cancel() }
                let recognition = RuntimeLog.Span()
                let text: String
                do { text = try await ScreenTextCapture.query(in: image) }
                catch {
                    RuntimeLog.record("ocr.recognition", .failed, span: recognition, error: error)
                    throw error
                }
                RuntimeLog.record("ocr.recognition", text.isEmpty ? .skipped : .ok, span: recognition)
                if text.isEmpty {
                    showToast("所选区域没有识别到文字", style: .info)
                } else {
                    query = text
                }
            } catch ScreenTextCapture.CaptureError.permission {
                RuntimeLog.record("ocr.permission", .failed)
                permissions.noteMissing(.screenRecording)
                presentPermissionOnboarding(reason: "screen-recording")
                return
            } catch {
                RuntimeLog.record("ocr.captureOrRecognize", .failed, error: error)
                showToast(error.localizedDescription, style: .failure)
            }
            launcher.show(rootQuery: query)
        }
    }

    private func makeLauncher() -> LauncherWindowController {
        let root = SearchEngine(
            capabilities: services.capabilities,
            commands: services.commands,
            usage: usage,
            decisions: services.cardDecisions
        )
        let model = LauncherViewModel(root: root, usage: usage)
        model.host = self
        let controller = LauncherWindowController(model: model, registry: registry, settings: settings) { [weak self] in
            self?.captureText()
        }
        controller.onOpenSettings = { [weak self] in self?.openSettings() }
        return controller
    }
}

extension AppCoordinator: ExtensionHost {
    func showLauncher() {
        guard requirePermissions(reason: "launcher") else { return }
        launcher.show()
    }

    func hideLauncher(animated: Bool) {
        launcher.hide(animated: animated)
    }

    func beginScreenSelection() -> Bool {
        guard !suppressesLauncherHotKey else { return false }
        suppressesLauncherHotKey = true
        return true
    }

    func endScreenSelection() {
        suppressesLauncherHotKey = false
    }

    func open(_ page: LauncherPage) {
        guard requirePermissions(reason: "page") else { return }
        launcher.open(page, operation: RuntimeLog.operation)
    }

    func open(_ source: any ListDataSource, selecting itemID: String?) {
        guard requirePermissions(reason: "page") else { return }
        launcher.open(source, selecting: itemID, operation: RuntimeLog.operation)
    }

    func openSettings(pageID: String?) {
        guard requirePermissions(reason: "settings") else { return }
        launcher.open(settingsPage, selecting: pageID)
    }

    func invoke(commandID: String, argument: String?) {
        guard requirePermissions(reason: "command") else { return }
        guard let registered = services.capabilities.command(qualifiedID: commandID) else { return }

        let descriptor = registered.descriptor

        if let confirmation = descriptor.confirmation {
            // Confirm destructive commands inside the launcher rather than running blindly from a hotkey.
            launcher.show()
            let action = ItemAction(
                descriptor.actionTitle ?? descriptor.title,
                id: commandID,
                systemImage: descriptor.actionSymbol ?? "play.fill",
                style: descriptor.isDestructive ? .destructive : .regular,
                confirmation: confirmation
            ) { [weak self] context in
                self?.usage.recordUse(of: commandID)
                return await descriptor.run(CommandInvocation(argument: argument, query: context.query, host: context.host))
            }
            launcher.model.perform(action)
            return
        }

        usage.recordUse(of: commandID)
        Task {
            let outcome = await descriptor.run(CommandInvocation(argument: argument, query: argument ?? "", host: self))
            applyCommandOutcome(outcome)
        }
    }

    private func applyCommandOutcome(_ outcome: ActionOutcome) {
        switch outcome {
        case .dismiss:
            launcher.hide()
        case .keepOpen:
            break
        case .refresh:
            if launcher.isVisible { launcher.model.reloadCurrent(preservingSelection: true) }
        case .push(let page):
            launcher.open(page)
        case .pop:
            if launcher.isVisible { launcher.model.pop() }
        case .setQuery(let text):
            launcher.show()
            launcher.model.query = text
        }
    }

    func showToast(_ toast: Toast) {
        toasts.show(toast)
    }

    func confirmPermissions() async -> Bool {
        guard await confirmReady() else {
            presentPermissionOnboarding(reason: "feature")
            return false
        }
        return true
    }
}
