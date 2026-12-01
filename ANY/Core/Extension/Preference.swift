import Foundation
import Observation

/// An observable value persisted in an extension's storage. Bind settings controls to
/// `Bindable(preference).value`; extensions read `.value` directly.
@Observable
final class Preference<Value: Codable & Equatable> {
    var value: Value {
        didSet {
            guard value != oldValue else { return }
            storage.set(value, forKey: key)
            onChange?(value)
        }
    }

    @ObservationIgnored var onChange: ((Value) -> Void)?
    @ObservationIgnored private let storage: ExtensionStorage
    @ObservationIgnored private let key: String

    init(_ key: String, default defaultValue: Value, storage: ExtensionStorage, onChange: ((Value) -> Void)? = nil) {
        self.key = key
        self.storage = storage
        self.onChange = onChange
        self.value = storage.value(Value.self, forKey: key) ?? defaultValue
    }
}

/// An observable secret string persisted in the login Keychain under an extension's namespace.
@Observable
final class SecretPreference {
    var value: String {
        didSet {
            guard value != oldValue else { return }
            storage.setSecret(trimmed, forKey: key)
            onChange?(trimmed)
        }
    }

    var trimmed: String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @ObservationIgnored var onChange: ((String) -> Void)?
    @ObservationIgnored private let storage: ExtensionStorage
    @ObservationIgnored private let key: String

    init(_ key: String, storage: ExtensionStorage, onChange: ((String) -> Void)? = nil) {
        self.key = key
        self.storage = storage
        self.onChange = onChange
        self.value = storage.secret(forKey: key) ?? ""
    }
}

extension ExtensionStorage {
    func preference<Value: Codable & Equatable>(
        _ key: String,
        default defaultValue: Value,
        onChange: ((Value) -> Void)? = nil
    ) -> Preference<Value> {
        Preference(key, default: defaultValue, storage: self, onChange: onChange)
    }

    func secretPreference(_ key: String, onChange: ((String) -> Void)? = nil) -> SecretPreference {
        SecretPreference(key, storage: self, onChange: onChange)
    }
}
