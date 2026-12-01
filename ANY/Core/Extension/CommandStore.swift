import Foundation
import Observation

/// Persists user overrides for first-class commands across all extensions:
/// visibility (enabled/disabled), custom alias, and global hotkey bindings.
@Observable
final class CommandStore {
    private(set) var enabledOverrides: [String: Bool]
    /// Keyed by qualified command ID (`"<extID>/<cmdID>"`). An empty string means the user
    /// explicitly cleared the default alias; nil falls back to `CommandDescriptor.defaultAlias`.
    private(set) var aliasOverrides: [String: String]
    private(set) var hotKeys: [String: HotKey]

    @ObservationIgnored var onHotKeyChange: ((String, HotKey?) -> Void)?
    @ObservationIgnored private let defaults: UserDefaults

    private enum Keys {
        static let enabledOverrides = "commands.enabledOverrides"
        static let aliasOverrides = "commands.aliasOverrides"
        static let hotKeys = "commands.hotKeys"
        static let migratedSystemHidden = "commands.migratedSystemHidden"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var enabled = defaults.dictionary(forKey: Keys.enabledOverrides) as? [String: Bool] ?? [:]

        // Migrate legacy SystemExtension.hiddenCommandIDs seamlessly.
        if !defaults.bool(forKey: Keys.migratedSystemHidden) {
            defaults.set(true, forKey: Keys.migratedSystemHidden)
            if let data = defaults.data(forKey: "extension.system.hiddenCommandIDs"),
               let hidden = try? JSONDecoder().decode(Set<String>.self, from: data) {
                for id in hidden {
                    enabled["system/\(id)"] = false
                }
                defaults.set(enabled, forKey: Keys.enabledOverrides)
            }
        }

        self.enabledOverrides = enabled
        self.aliasOverrides = defaults.dictionary(forKey: Keys.aliasOverrides) as? [String: String] ?? [:]
        if let data = defaults.data(forKey: Keys.hotKeys),
           let decoded = try? JSONDecoder().decode([String: HotKey].self, from: data) {
            self.hotKeys = decoded
        } else {
            self.hotKeys = [:]
        }
    }

    func isEnabled(_ qualifiedID: String, canBeDisabled: Bool = true) -> Bool {
        guard canBeDisabled else { return true }
        return enabledOverrides[qualifiedID] ?? true
    }

    func setEnabled(_ enabled: Bool, for qualifiedID: String, canBeDisabled: Bool = true) {
        guard canBeDisabled else { return }
        guard isEnabled(qualifiedID) != enabled else { return }
        enabledOverrides[qualifiedID] = enabled
        defaults.set(enabledOverrides, forKey: Keys.enabledOverrides)
        if !enabled, hotKeys[qualifiedID] != nil {
            onHotKeyChange?(qualifiedID, nil)
        } else if enabled, let hotKey = hotKeys[qualifiedID] {
            onHotKeyChange?(qualifiedID, hotKey)
        }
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

    func hotKey(for qualifiedID: String) -> HotKey? {
        hotKeys[qualifiedID]
    }

    func setHotKey(_ hotKey: HotKey?, for qualifiedID: String) {
        guard hotKeys[qualifiedID] != hotKey else { return }
        if let hotKey {
            // Avoid two commands fighting over the same global hotkey.
            for (otherID, existing) in hotKeys where existing == hotKey && otherID != qualifiedID {
                hotKeys.removeValue(forKey: otherID)
                onHotKeyChange?(otherID, nil)
            }
            hotKeys[qualifiedID] = hotKey
        } else {
            hotKeys.removeValue(forKey: qualifiedID)
        }
        persistHotKeys()
        onHotKeyChange?(qualifiedID, hotKey)
    }

    private func persistHotKeys() {
        if let data = try? JSONEncoder().encode(hotKeys) {
            defaults.set(data, forKey: Keys.hotKeys)
        }
    }
}
