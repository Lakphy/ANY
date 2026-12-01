import Foundation
import Observation

@Observable
final class TranslatePreferences {
    let deepLAPIKeyPref: SecretPreference
    let googleAPIKeyPref: SecretPreference
    let sourceLanguagePref: Preference<TranslationLanguage?>
    let targetLanguagePref: Preference<TranslationLanguage?>
    let primaryLanguagePref: Preference<TranslationLanguage>
    let secondaryLanguagePref: Preference<TranslationLanguage>
    let usesSearchPrefixPref: Preference<Bool>
    let recordsHistoryPref: Preference<Bool>

    /// DeepL only translates when this is set. Kept in the keychain.
    var deepLAPIKey: String {
        get { deepLAPIKeyPref.value }
        set { deepLAPIKeyPref.value = newValue }
    }

    /// Optional; without it Google's free endpoint is used. Kept in the keychain.
    var googleAPIKey: String {
        get { googleAPIKeyPref.value }
        set { googleAPIKeyPref.value = newValue }
    }

    /// Nil detects the language of the text.
    var sourceLanguage: TranslationLanguage? {
        get { sourceLanguagePref.value }
        set {
            sourceLanguagePref.value = newValue
            invalidateResolvedTarget()
        }
    }

    /// Nil picks between the primary and secondary languages.
    var targetLanguage: TranslationLanguage? {
        get { targetLanguagePref.value }
        set {
            targetLanguagePref.value = newValue
            invalidateResolvedTarget()
        }
    }

    var primaryLanguage: TranslationLanguage {
        get { primaryLanguagePref.value }
        set {
            primaryLanguagePref.value = newValue
            invalidateResolvedTarget()
        }
    }

    /// Used instead of the primary language when the text is already in it.
    var secondaryLanguage: TranslationLanguage {
        get { secondaryLanguagePref.value }
        set {
            secondaryLanguagePref.value = newValue
            invalidateResolvedTarget()
        }
    }

    /// Translate straight from the main search with a prefix such as "tr hello".
    var usesSearchPrefix: Bool {
        get { usesSearchPrefixPref.value }
        set { usesSearchPrefixPref.value = newValue }
    }

    var recordsHistory: Bool {
        get { recordsHistoryPref.value }
        set { recordsHistoryPref.value = newValue }
    }

    /// The target an automatic translation actually used for `resolvedQuery`.
    private(set) var resolvedQuery = ""
    private(set) var resolvedTarget: TranslationLanguage?

    init(storage: ExtensionStorage) {
        deepLAPIKeyPref = storage.secretPreference("deepLAPIKey")
        googleAPIKeyPref = storage.secretPreference("googleAPIKey")
        sourceLanguagePref = storage.preference("sourceLanguage", default: nil)
        targetLanguagePref = storage.preference("targetLanguage", default: nil)
        primaryLanguagePref = storage.preference("primaryLanguage", default: .chinese)
        secondaryLanguagePref = storage.preference("secondaryLanguage", default: .english)
        usesSearchPrefixPref = storage.preference("usesSearchPrefix", default: true)
        recordsHistoryPref = storage.preference("recordsHistory", default: true)
    }

    func apiKey(for service: TranslationService) -> String {
        switch service {
        case .deepL: deepLAPIKeyPref.trimmed
        case .google: googleAPIKeyPref.trimmed
        case .ai: ""
        }
    }

    /// The services that answer through `TranslationClient`: Google always, DeepL once it has an API key.
    var availableServices: [TranslationService] {
        [TranslationService.deepL, .google].filter { !$0.requiresAPIKey || !apiKey(for: $0).isEmpty }
    }

    /// Both sides are still automatic, so a detected source may move the target.
    var correctsAutomatically: Bool {
        sourceLanguage == nil && targetLanguage == nil
    }

    /// The other language of the automatic pair.
    func alternate(to language: TranslationLanguage) -> TranslationLanguage {
        language == primaryLanguage ? secondaryLanguage : primaryLanguage
    }

    func target(for text: String) -> TranslationLanguage {
        if let targetLanguage { return targetLanguage }
        return automaticTarget(for: text, source: sourceLanguage)
    }

    /// The primary language, or the secondary one when the text is already in the primary.
    func automaticTarget(for text: String, source: TranslationLanguage? = nil) -> TranslationLanguage {
        let source = source ?? TranslationLanguage.detect(in: text)
        return source == primaryLanguage ? secondaryLanguage : primaryLanguage
    }

    /// The target a finished automatic translation used for this exact text.
    func resolvedTarget(for text: String) -> TranslationLanguage? {
        resolvedQuery == text ? resolvedTarget : nil
    }

    func resolveTarget(_ target: TranslationLanguage, for text: String) {
        guard !text.isEmpty, resolvedQuery != text || resolvedTarget != target else { return }
        resolvedQuery = text
        resolvedTarget = target
    }

    private func invalidateResolvedTarget() {
        resolvedQuery = ""
        resolvedTarget = nil
    }

    /// Choosing the language on the other side swaps the two, so they never match.
    func setSource(_ language: TranslationLanguage?) {
        if let language, language == targetLanguage { targetLanguage = sourceLanguage }
        sourceLanguage = language
    }

    func setTarget(_ language: TranslationLanguage?) {
        if let language, language == sourceLanguage { sourceLanguage = targetLanguage }
        targetLanguage = language
    }

    /// Flips the direction for `text`, turning detected or automatic sides into concrete languages.
    func swapLanguages(for text: String) {
        let currentTarget = target(for: text)
        let currentSource = sourceLanguage
            ?? TranslationLanguage.detect(in: text).flatMap { $0 == currentTarget ? nil : $0 }
            ?? (currentTarget == primaryLanguage ? secondaryLanguage : primaryLanguage)
        sourceLanguage = currentTarget
        targetLanguage = currentSource
    }
}
