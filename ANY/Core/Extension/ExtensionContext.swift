import Foundation

/// App-level capabilities exposed to extensions and actions.
protocol ExtensionHost: AnyObject {
    func showLauncher()
    func hideLauncher(animated: Bool)
    /// Shows the launcher on `page`.
    func open(_ page: LauncherPage)
    /// Shows the launcher on `source`, optionally selecting one row.
    func open(_ source: any ListDataSource, selecting itemID: String?)
    /// Opens settings inside the launcher, optionally selecting a specific page ID (e.g. `"ai"` or `"extension.translate"`).
    func openSettings(pageID: String?)
    /// Invokes any registered command by qualified ID (`"<extID>/<cmdID>"`), enabling cross-extension workflows.
    func invoke(commandID: String, argument: String?)
    /// Acquire exclusive pointer selection and suppress the launcher hotkey until the picker exits.
    func beginScreenSelection() -> Bool
    func endScreenSelection()
    func showToast(_ toast: Toast)
    /// Re-checks every required permission right before a feature starts. When one is missing,
    /// shows the permission onboarding and returns false; the feature must not start.
    func confirmPermissions() async -> Bool
}

extension ExtensionHost {
    func hideLauncher() {
        hideLauncher(animated: true)
    }

    func open(_ source: any ListDataSource) {
        open(source, selecting: nil)
    }

    func openSettings() {
        openSettings(pageID: nil)
    }

    func openSettings(extensionID: String?) {
        openSettings(pageID: extensionID.map { "extension.\($0)" })
    }

    func invoke(commandID: String) {
        invoke(commandID: commandID, argument: nil)
    }

    func showToast(_ message: String, style: Toast.Style = .success) {
        showToast(Toast(message: message, style: style))
    }
}

/// Platform-wide shared services injected into every extension and settings page.
final class ServiceContainer {
    let defaults: UserDefaults
    let secretStore: any SecretStore
    private let supportDirectory: URL
    let ai: AIService
    let cardDecisions: CardDecisionService
    let hotKeys: HotKeyManager
    let commands: CommandStore
    let capabilities: CapabilityRegistry
    let permissionReadiness = PermissionReadiness()

    init(
        defaults: UserDefaults = .standard,
        secretStore: any SecretStore = KeychainSecretStore.shared,
        supportDirectory: URL = .applicationSupportDirectory,
        ai: AIService? = nil,
        hotKeys: HotKeyManager = HotKeyManager(),
        commands: CommandStore? = nil,
        capabilities: CapabilityRegistry = CapabilityRegistry()
    ) {
        self.defaults = defaults
        self.secretStore = secretStore
        self.supportDirectory = supportDirectory
        self.ai = ai ?? AIService(defaults: defaults, secretStore: secretStore)
        self.cardDecisions = CardDecisionService(defaults: defaults, secretStore: secretStore)
        self.hotKeys = hotKeys
        self.commands = commands ?? CommandStore(defaults: defaults)
        self.capabilities = capabilities
    }

    func storage(for extensionID: String) -> ExtensionStorage {
        ExtensionStorage(extensionID: extensionID, defaults: defaults, secretStore: secretStore,
                         supportDirectory: supportDirectory)
    }
}

/// Per-extension handle given in `activate(context:)`.
final class ExtensionContext {
    let extensionID: String
    let storage: ExtensionStorage
    let services: ServiceContainer
    let capabilities: ExtensionCapabilityRegistrar
    private(set) weak var host: (any ExtensionHost)?

    init(extensionID: String, services: ServiceContainer, host: any ExtensionHost) {
        self.extensionID = extensionID
        self.storage = services.storage(for: extensionID)
        self.services = services
        self.capabilities = ExtensionCapabilityRegistrar(extensionID: extensionID, registry: services.capabilities)
        self.host = host
    }
}

/// Passed to `ANYExtension.makeSettingsView(context:)`, available even while an extension is disabled.
struct SettingsContext {
    let extensionID: String
    let storage: ExtensionStorage
    let services: ServiceContainer
    weak var host: (any ExtensionHost)?
}

/// Namespaced persistence for an extension: small values in UserDefaults, secrets in the
/// configured `SecretStore`, larger data as files.
struct ExtensionStorage {
    let extensionID: String
    private let defaults: UserDefaults
    private let secretStore: any SecretStore
    private let supportDirectory: URL

    init(
        extensionID: String,
        defaults: UserDefaults = .standard,
        secretStore: any SecretStore = KeychainSecretStore.shared,
        supportDirectory: URL = .applicationSupportDirectory
    ) {
        self.extensionID = extensionID
        self.defaults = defaults
        self.secretStore = secretStore
        self.supportDirectory = supportDirectory
    }

    var dataDirectory: URL {
        let base = supportDirectory
            .appending(path: "ANY", directoryHint: .isDirectory)
            .appending(path: "Extensions", directoryHint: .isDirectory)
            .appending(path: extensionID, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    func value<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        guard let data = defaults.data(forKey: namespaced(key)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    func set<T: Encodable>(_ value: T?, forKey key: String) {
        guard let value, let data = try? JSONEncoder().encode(value) else {
            defaults.removeObject(forKey: namespaced(key))
            return
        }
        defaults.set(data, forKey: namespaced(key))
    }

    func secret(forKey key: String) -> String? {
        secretStore.string(forAccount: namespaced(key))
    }

    /// Stores a secret such as an API key; nil or empty removes it.
    func setSecret(_ value: String?, forKey key: String) {
        secretStore.set(value, forAccount: namespaced(key))
    }

    private func namespaced(_ key: String) -> String {
        "extension.\(extensionID).\(key)"
    }
}
