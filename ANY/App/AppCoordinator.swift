import AppKit

/// Owns the app's long-lived services and wires them together.
final class AppCoordinator {
    let settings = AppSettings()
    let services = ServiceContainer()
    let registry: ExtensionRegistry

    private let usage = UsageStore()
    private let toasts = ToastController()
    private lazy var launcher = makeLauncher()
    private lazy var settingsPage = SettingsDataSource(settings: settings, registry: registry)
    private lazy var selection = SelectionController(settings: settings, capabilities: services.capabilities, host: self)

    private static let launcherHotKeyID = "launcher.toggle"
    private static let commandHotKeyPrefix = "command."

    init() {
        self.registry = ExtensionRegistry(services: services)
        BuiltinExtensions.all.forEach(registry.register)
    }

    func start() {
        registry.onCapabilitiesChanged = { [weak self] in self?.syncCommandHotKeys() }
        services.commands.onHotKeyChange = { [weak self] commandID, hotKey in
            self?.updateCommandHotKey(commandID: commandID, hotKey: hotKey, notifyOnFailure: true)
        }
        registry.activateEnabled(host: self)
        registerLauncherHotKey()
        settings.onHotKeyChange = { [weak self] in self?.registerLauncherHotKey() }
    }

    func stop() {
        services.hotKeys.unregisterAll()
        selection.stop()
        registry.deactivateAll()
    }

    @discardableResult
    func handleURL(_ url: URL) -> Bool {
        services.capabilities.route(url: url, host: self, commands: services.commands)
    }

    private func registerLauncherHotKey() {
        let hotKey = settings.hotKey.hotKey
        if !services.hotKeys.register(id: Self.launcherHotKeyID, hotKey: hotKey, handler: { [weak self] in
            self?.handleHotKey()
        }) {
            toasts.show(Toast(message: "快捷键 \(hotKey.displayText) 注册失败，可能已被占用", style: .warning))
        }
    }

    private func syncCommandHotKeys() {
        // Re-sync all registered command hotkeys; drop any belonging to disabled extensions or commands.
        let activeCommandIDs = Set(services.capabilities.commands.compactMap { entry -> String? in
            services.commands.isEnabled(entry.qualifiedID, canBeDisabled: entry.descriptor.canBeDisabled)
                ? entry.qualifiedID
                : nil
        })

        for (commandID, hotKey) in services.commands.hotKeys {
            if activeCommandIDs.contains(commandID) {
                updateCommandHotKey(commandID: commandID, hotKey: hotKey, notifyOnFailure: false)
            } else {
                services.hotKeys.unregister(id: Self.commandHotKeyPrefix + commandID)
            }
        }
    }

    private func updateCommandHotKey(commandID: String, hotKey: HotKey?, notifyOnFailure: Bool) {
        let registrationID = Self.commandHotKeyPrefix + commandID
        guard let hotKey,
              let registered = services.capabilities.command(qualifiedID: commandID),
              services.commands.isEnabled(commandID, canBeDisabled: registered.descriptor.canBeDisabled)
        else {
            services.hotKeys.unregister(id: registrationID)
            return
        }

        if services.hotKeys.registeredHotKey(for: registrationID) == hotKey {
            return
        }

        let ok = services.hotKeys.register(id: registrationID, hotKey: hotKey) { [weak self] in
            self?.invoke(commandID: commandID, argument: nil)
        }
        if !ok && notifyOnFailure {
            toasts.show(Toast(message: "快捷键 \(hotKey.displayText) 注册失败，可能已被占用", style: .warning))
        }
    }

    /// Closes an open launcher; otherwise text selected in the frontmost app gets the selection
    /// popup, and anything else opens the launcher.
    private func handleHotKey() {
        guard !launcher.isVisible else {
            launcher.hide()
            return
        }
        selection.handleHotKey { [weak self] in self?.launcher.show() }
    }

    private func makeLauncher() -> LauncherWindowController {
        let root = SearchEngine(
            capabilities: services.capabilities,
            commands: services.commands,
            usage: usage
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

    func hideLauncher() {
        launcher.hide()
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
        guard let registered = services.capabilities.command(qualifiedID: commandID),
              services.commands.isEnabled(commandID, canBeDisabled: registered.descriptor.canBeDisabled)
        else { return }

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
