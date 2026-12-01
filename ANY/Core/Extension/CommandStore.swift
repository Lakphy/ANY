import Foundation
import Observation

/// Persists user alias overrides for first-class commands across all extensions.
/// Commands stay enabled whenever their owning extension is enabled.
@Observable
final class CommandStore {
    /// Keyed by qualified command ID (`"<extID>/<cmdID>"`). An empty string means the user
    /// explicitly cleared the default alias; nil falls back to `CommandDescriptor.defaultAlias`.
    private(set) var aliasOverrides: [String: String]

    @ObservationIgnored private let defaults: UserDefaults

    private enum Keys {
        static let aliasOverrides = "commands.aliasOverrides"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.aliasOverrides = defaults.dictionary(forKey: Keys.aliasOverrides) as? [String: String] ?? [:]
    }

    /// The primary alias displayed and editable in Settings.
    func alias(for qualifiedID: String, default defaultAlias: String?) -> String {
        if let override = aliasOverrides[qualifiedID] {
            return override
        }
        return defaultAlias ?? ""
    }

    /// All active aliases that trigger or boost this command (primary alias + descriptor extras).
    func allAliases(for qualifiedID: String, descriptor: CommandDescriptor) -> [String] {
        var result: [String] = []
        let primary = alias(for: qualifiedID, default: descriptor.defaultAlias)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !primary.isEmpty {
            result.append(primary)
        }
        for extra in descriptor.extraAliases where !extra.isEmpty && !result.contains(extra) {
            result.append(extra)
        }
        return result
    }

    func setAlias(_ alias: String, for qualifiedID: String, default defaultAlias: String?) {
        let cleaned = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned == (defaultAlias ?? "") {
            aliasOverrides.removeValue(forKey: qualifiedID)
        } else {
            aliasOverrides[qualifiedID] = cleaned
        }
        defaults.set(aliasOverrides, forKey: Keys.aliasOverrides)
    }
}
