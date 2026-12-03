import AppKit

enum LauncherHotKeyAction: Equatable {
    /// A color pick is in progress; leave the screen alone.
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
        BuiltinExtensions.all.forEach(registry.register)
    }

    func start() {
        registry.activateEnabled(host: self)
        registerLauncherHotKey()
        Task {
            let system = registry.isEnabled("system")
            let fans = registry.isEnabled("fan-control")
            let clipboard = registry.isEnabled("clipboard")
            var missingAutomation = false
            if system {
                for id in Permissions.targets {
                    try? await Permissions.startTarget(id)
                    if await Task.detached(operation: { Permissions.automation(id) }).value != noErr { missingAutomation = true }
                }
            }
            if missingAutomation || !SelectionReader.hasAccess(prompt: false)
                || (fans && Permissions.fan.status != .enabled)
                || (clipboard && NSPasteboard.general.accessBehavior != .alwaysAllow) {
                openSettings(pageID: "permissions")
                await Permissions.beginInitialSetup(fans: fans, system: system, clipboard: clipboard)
            }
        }
        settings.onHotKeyChange = { [weak self] in self?.registerLauncherHotKey() }
    }

    func stop() {
        services.hotKeys.unregisterAll()
        selection.stop()
        registry.deactivateAll()
    }

    @discardableResult
    func handleURL(_ url: URL) -> Bool {
        services.capabilities.route(url: url, host: self)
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
    /// popup, and anything else opens the launcher. A color pick suppresses this so the hotkey
    /// cannot cover the screen again while the loupe is up.
    private func handleHotKey() {
        switch LauncherHotKeyPolicy.action(hotKeySuppressed: suppressesLauncherHotKey, launcherVisible: launcher.isVisible) {
        case .ignore:
            return
        case .hide:
            launcher.hide()
        case .present:
            selection.handleHotKey { [weak self] in self?.launcher.show() }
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
        let controller = LauncherWindowController(model: model, registry: registry, settings: settings)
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

    func setSuppressesLauncherHotKey(_ suppressed: Bool) {
        suppressesLauncherHotKey = suppressed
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
