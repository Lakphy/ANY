import Foundation
import Observation

/// Platform-wide AI model configuration and streaming client, shared across all extensions
/// (translation, future AI chat, selection tools, etc.) via `ExtensionContext.services.ai`.
@Observable
final class AIService {
    var api: LanguageModelAPI {
        didSet { save(api, forKey: Keys.api) }
    }

    var baseURL: String {
        didSet { save(baseURL, forKey: Keys.baseURL) }
    }

    /// Stored in the configured `SecretStore` (login Keychain in production).
    var apiKey: String {
        didSet { secretStore.set(apiKey.trimmingCharacters(in: .whitespacesAndNewlines), forAccount: Keys.apiKey) }
    }

    var model: String {
        didSet { save(model, forKey: Keys.model) }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let secretStore: any SecretStore

    private enum Keys {
        static let api = "service.ai.api"
        static let baseURL = "service.ai.baseURL"
        static let apiKey = "service.ai.apiKey"
        static let model = "service.ai.model"
        static let migratedFromTranslate = "service.ai.migratedFromTranslate"
    }

    private enum LegacyTranslateKeys {
        static let api = "extension.translate.aiAPI"
        static let baseURL = "extension.translate.aiBaseURL"
        static let apiKey = "extension.translate.aiAPIKey"
        static let model = "extension.translate.aiModel"
    }

    init(defaults: UserDefaults = .standard, secretStore: any SecretStore = KeychainSecretStore.shared) {
        self.defaults = defaults
        self.secretStore = secretStore

        var loadedAPI: LanguageModelAPI? = Self.load(LanguageModelAPI.self, forKey: Keys.api, from: defaults)
        var loadedBaseURL: String? = Self.load(String.self, forKey: Keys.baseURL, from: defaults)
        var loadedAPIKey = secretStore.string(forAccount: Keys.apiKey)
        var loadedModel: String? = Self.load(String.self, forKey: Keys.model, from: defaults)

        // One-time migration from TranslateExtension's legacy per-extension AI settings.
        if !defaults.bool(forKey: Keys.migratedFromTranslate) {
            defaults.set(true, forKey: Keys.migratedFromTranslate)
            if (loadedAPIKey ?? "").isEmpty, (loadedModel ?? "").isEmpty {
                if let legacyAPI: LanguageModelAPI = Self.load(LanguageModelAPI.self, forKey: LegacyTranslateKeys.api, from: defaults) {
                    loadedAPI = legacyAPI
                    Self.persist(legacyAPI, forKey: Keys.api, in: defaults)
                }
                if let legacyBaseURL: String = Self.load(String.self, forKey: LegacyTranslateKeys.baseURL, from: defaults), !legacyBaseURL.isEmpty {
                    loadedBaseURL = legacyBaseURL
                    Self.persist(legacyBaseURL, forKey: Keys.baseURL, in: defaults)
                }
                if let legacyKey = secretStore.string(forAccount: LegacyTranslateKeys.apiKey), !legacyKey.isEmpty {
                    loadedAPIKey = legacyKey
                    secretStore.set(legacyKey, forAccount: Keys.apiKey)
                }
                if let legacyModel: String = Self.load(String.self, forKey: LegacyTranslateKeys.model, from: defaults), !legacyModel.isEmpty {
                    loadedModel = legacyModel
                    Self.persist(legacyModel, forKey: Keys.model, in: defaults)
                }
            }
        }

        self.api = loadedAPI ?? .chatCompletions
        self.baseURL = loadedBaseURL ?? ""
        self.apiKey = loadedAPIKey ?? ""
        self.model = loadedModel ?? ""
    }

    /// Nil until both an API key and a model name are configured.
    var configuration: LanguageModelConfiguration? {
        let config = LanguageModelConfiguration(
            api: api,
            baseURL: baseURL,
            apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
            model: model.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        return config.isComplete ? config : nil
    }

    var isConfigured: Bool { configuration != nil }

    var configurationSignature: String {
        "\(api.rawValue)|\(baseURL)|\(apiKey)|\(model)"
    }

    func stream(
        system: String,
        messages: [LanguageModelMessage],
        maxTokens: Int = 4096
    ) -> AsyncThrowingStream<String, Error> {
        guard let configuration else {
            return AsyncThrowingStream { $0.finish(throwing: LanguageModelError.invalidEndpoint) }
        }
        return LanguageModelClient.stream(configuration, system: system, messages: messages, maxTokens: maxTokens)
    }

    func complete(
        system: String,
        messages: [LanguageModelMessage],
        maxTokens: Int = 4096
    ) async throws -> String {
        guard let configuration else { throw LanguageModelError.invalidEndpoint }
        return try await LanguageModelClient.complete(configuration, system: system, messages: messages, maxTokens: maxTokens)
    }

    func testConnection() async throws -> String {
        let reply = try await complete(
            system: "Reply with 'OK' only.",
            messages: [LanguageModelMessage(role: .user, content: "ping")],
            maxTokens: 16
        )
        return reply.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func save<T: Encodable>(_ value: T, forKey key: String) {
        Self.persist(value, forKey: key, in: defaults)
    }

    private static func load<T: Decodable>(_ type: T.Type, forKey key: String, from defaults: UserDefaults) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private static func persist<T: Encodable>(_ value: T, forKey key: String, in defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        }
    }
}
