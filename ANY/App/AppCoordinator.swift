import AppKit

enum LauncherHotKeyAction: Equatable {
    /// Screen selection is in progress; leave the screen alone.
    case ignore
    case hide
    case present
}

enum LauncherHotKeyPolicy {
    static func action(hotKeySuppressed: Bool, launcherVisible: Bool) -> LauncherHotKeyAction {
        if hotKeySuppressed { return .ignore }
        return launcherVisible ? .hide : .present
    }
}

/// Owns the app's long-lived services and wires them together.
final class AppCoordinator {
    let settings = AppSettings()
    let services = ServiceContainer()
    let registry: ExtensionRegistry

    private let usage = UsageStore()
    private let toasts = ToastController()
    private var suppressesLauncherHotKey = false
    private lazy var launcher = makeLauncher()
    private lazy var settingsPage = SettingsDataSource(settings: settings, registry: registry)
    private lazy var selection = SelectionController(settings: settings, capabilities: services.capabilities, decisions: services.cardDecisions, host: self)

    private static let launcherHotKeyID = "launcher.toggle"

    init() {
        self.registry = ExtensionRegistry(services: services)
        BuiltinExtensions.all(services: services).forEach(registry.register)
    }

    private var health: RuntimeHealth?

    func start() {
        let span = RuntimeLog.Span()
        RuntimeLog.record("app.start", .started, span: span)
        health = RuntimeHealth()
        registry.activateEnabled(host: self)
        registerLauncherHotKey()
        Task {
            let system = registry.isEnabled("system")
            let fans = registry.isEnabled("fan-control")
            let clipboard = registry.isEnabled("clipboard")
            var missingAutomation = false
            if system {
                for id in Permissions.targets {
                    do { try await Permissions.startTarget(id) }
                    catch { RuntimeLog.record("permissions.startTarget", .failed, component: id, error: error) }
                    let status = await Task.detached(operation: { Permissions.automation(id) }).value
                    if status != noErr {
                        missingAutomation = true
                        RuntimeLog.record("permissions.automation", .failed, component: id, code: Int(status))
                    }
                }
            }
            if missingAutomation || !Permissions.accessibilityGranted
                || (fans && Permissions.fan.status != .enabled)
                || (clipboard && NSPasteboard.general.accessBehavior != .alwaysAllow) {
                openSettings(pageID: "permissions")
                await Permissions.beginInitialSetup(fans: fans, system: system, clipboard: clipboard)
            }
        }
        RuntimeLog.record("app.services.ready", span: span)
        settings.onHotKeyChange = { [weak self] in self?.registerLauncherHotKey() }
    }

    func stop() {
        health = nil
        RuntimeLog.record("app.stop")
        services.hotKeys.unregisterAll()
        selection.stop()
        registry.deactivateAll()
    }

    @discardableResult
    func handleURL(_ url: URL) -> Bool {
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
        let span = RuntimeLog.Span()
        switch LauncherHotKeyPolicy.action(hotKeySuppressed: suppressesLauncherHotKey, launcherVisible: launcher.isVisible) {
        case .ignore:
            return
        case .hide:
            launcher.hide()
        case .present:
            selection.handleHotKey { [weak self] in
                self?.launcher.show()
                RuntimeLog.record("hotkey.launcher.presented", span: span)
            }
        }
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
                launcher.show(rootQuery: originalQuery)
                openScreenRecordingPermission()
                return
            } catch {
                RuntimeLog.record("ocr.captureOrRecognize", .failed, error: error)
                showToast(error.localizedDescription, style: .failure)
            }
            launcher.show(rootQuery: query)
        }
    }

    private func openScreenRecordingPermission() {
        openSettings(pageID: "permissions")
        showToast("请在「屏幕录制」一项中允许 ANY。", style: .info)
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
        launcher.open(page)
    }

    func open(_ source: any ListDataSource, selecting itemID: String?) {
        launcher.open(source, selecting: itemID)
    }

    func openSettings(pageID: String?) {
        launcher.open(settingsPage, selecting: pageID)
    }

    func invoke(commandID: String, argument: String?) {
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
}
