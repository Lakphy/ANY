import Foundation
import Observation
import ServiceManagement

/// How long the launcher remembers a subpage or query after being hidden before resetting to root.
enum PopToRootPolicy: String, CaseIterable, Identifiable, Codable {
    case immediately
    case after10Seconds
    case after1Minute
    case never

    var id: String { rawValue }

    var title: String {
        switch self {
        case .immediately: "立即"
        case .after10Seconds: "10 秒后"
        case .after1Minute: "1 分钟后"
        case .never: "从不"
        }
    }

    var interval: TimeInterval? {
        switch self {
        case .immediately: 0
        case .after10Seconds: 10
        case .after1Minute: 60
        case .never: nil
        }
    }
}

protocol LaunchAtLoginService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
    func openSystemSettings()
}

struct SystemLaunchAtLoginService: LaunchAtLoginService {
    var status: SMAppService.Status { SMAppService.mainApp.status }
    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
    func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}

@Observable
final class AppSettings {
    var hotKey: HotKeyPreset {
        didSet {
            defaults.set(hotKey.rawValue, forKey: Keys.hotKey)
            onHotKeyChange?()
        }
    }

    /// With text selected in the frontmost app, the hotkey opens the selection popup beside it
    /// instead of the launcher.
    var hotKeyUsesSelection: Bool {
        didSet { defaults.set(hotKeyUsesSelection, forKey: Keys.hotKeyUsesSelection) }
    }

    var popToRootPolicy: PopToRootPolicy {
        didSet { defaults.set(popToRootPolicy.rawValue, forKey: Keys.popToRootPolicy) }
    }

    private(set) var launchAtLoginStatus: SMAppService.Status
    private(set) var launchAtLoginError: String?

    var launchAtLogin: Bool { launchAtLoginStatus == .enabled }
    var launchAtLoginRequiresApproval: Bool { launchAtLoginStatus == .requiresApproval }

    @ObservationIgnored var onHotKeyChange: (() -> Void)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let loginService: any LaunchAtLoginService

    private enum Keys {
        static let hotKey = "settings.hotKey"
        static let hotKeyUsesSelection = "settings.hotKeyUsesSelection"
        static let popToRootPolicy = "settings.popToRootPolicy"
    }

    init(defaults: UserDefaults = .standard, loginService: any LaunchAtLoginService = SystemLaunchAtLoginService()) {
        self.defaults = defaults
        self.loginService = loginService
        hotKey = defaults.string(forKey: Keys.hotKey).flatMap(HotKeyPreset.init) ?? .optionSpace
        hotKeyUsesSelection = defaults.object(forKey: Keys.hotKeyUsesSelection) as? Bool ?? true
        popToRootPolicy = defaults.string(forKey: Keys.popToRootPolicy).flatMap(PopToRootPolicy.init) ?? .immediately
        launchAtLoginStatus = loginService.status
    }

    func refreshLaunchAtLogin() {
        launchAtLoginStatus = loginService.status
        if launchAtLoginStatus == .enabled { launchAtLoginError = nil }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            if enabled {
                try loginService.register()
            } else {
                try loginService.unregister()
            }
            launchAtLoginStatus = loginService.status
            RuntimeLog.record("loginItem.update", .ok, metrics: [
                "enabled": enabled ? 1 : 0,
                "status": launchAtLoginStatus.rawValue,
            ])
            if enabled && launchAtLoginStatus == .requiresApproval {
                loginService.openSystemSettings()
            }
        } catch {
            launchAtLoginStatus = loginService.status
            launchAtLoginError = error.localizedDescription
            RuntimeLog.record("loginItem.update", .failed, error: error)
        }
    }

    func openLoginItemsSettings() {
        loginService.openSystemSettings()
    }
}
