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

    private(set) var launchAtLogin: Bool

    @ObservationIgnored var onHotKeyChange: (() -> Void)?
    @ObservationIgnored private let defaults: UserDefaults

    private enum Keys {
        static let hotKey = "settings.hotKey"
        static let hotKeyUsesSelection = "settings.hotKeyUsesSelection"
        static let popToRootPolicy = "settings.popToRootPolicy"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        hotKey = defaults.string(forKey: Keys.hotKey).flatMap(HotKeyPreset.init) ?? .optionSpace
        hotKeyUsesSelection = defaults.object(forKey: Keys.hotKeyUsesSelection) as? Bool ?? true
        popToRootPolicy = defaults.string(forKey: Keys.popToRootPolicy).flatMap(PopToRootPolicy.init) ?? .immediately
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            RuntimeLog.record("loginItem.update", .failed, error: error)
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}
