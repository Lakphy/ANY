import Observation

@Observable
final class ClipboardPreferences {
    static let limitOptions = [50, 100, 200, 500, 1000]

    let historyLimitPref: Preference<Int>
    let ignoresSensitiveContentPref: Preference<Bool>

    var historyLimit: Int {
        get { historyLimitPref.value }
        set { historyLimitPref.value = newValue }
    }

    /// Skip content flagged as concealed or transient, e.g. passwords copied from a password manager.
    var ignoresSensitiveContent: Bool {
        get { ignoresSensitiveContentPref.value }
        set { ignoresSensitiveContentPref.value = newValue }
    }

    @ObservationIgnored var onLimitChange: (() -> Void)? {
        didSet {
            historyLimitPref.onChange = { [weak self] _ in self?.onLimitChange?() }
        }
    }

    init(storage: ExtensionStorage) {
        self.historyLimitPref = storage.preference("historyLimit", default: 200)
        self.ignoresSensitiveContentPref = storage.preference("ignoresSensitiveContent", default: true)
    }
}
