import Foundation
import Observation

@Observable
final class CardDecisionService {
    typealias Source = SystemOneClient.Source
    typealias Candidate = SystemOneClient.Candidate

    static let defaultEndpoint = "https://zenmux.ai/api/v1/systemone"
    static let defaultModel = "typesafe/jev-1.14"

    // A distinct credential scope avoids sending a previously saved chat key to a new host.
    private static let prefix = "service.ai.decision.systemOne."
    var endpoint: String { didSet { defaults.set(endpoint, forKey: Self.prefix + "endpoint") } }
    var model: String { didSet { defaults.set(model, forKey: Self.prefix + "model") } }
    var apiKey: String { didSet { secrets.set(apiKey.trimmingCharacters(in: .whitespacesAndNewlines), forAccount: Self.prefix + "apiKey") } }
    var searchEnabled: Bool { didSet { defaults.set(searchEnabled, forKey: Self.prefix + "searchEnabled") } }
    var selectionEnabled: Bool { didSet { defaults.set(selectionEnabled, forKey: Self.prefix + "selectionEnabled") } }

    private let defaults: UserDefaults
    private let secrets: any SecretStore
    private let client: SystemOneClient

    init(defaults: UserDefaults, secretStore: any SecretStore, client: SystemOneClient = SystemOneClient()) {
        self.defaults = defaults
        self.secrets = secretStore
        self.client = client
        endpoint = defaults.string(forKey: Self.prefix + "endpoint") ?? Self.defaultEndpoint
        model = defaults.string(forKey: Self.prefix + "model") ?? Self.defaultModel
        apiKey = secretStore.string(forAccount: Self.prefix + "apiKey") ?? ""
        searchEnabled = defaults.bool(forKey: Self.prefix + "searchEnabled")
        selectionEnabled = defaults.bool(forKey: Self.prefix + "selectionEnabled")
    }

    var configuration: SystemOneClient.Configuration? {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let url = URL(string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(url.scheme?.lowercased()), let host = url.host, !host.isEmpty,
              host.lowercased() != "zenmux.ai" || !key.isEmpty else { return nil }
        return .init(endpoint: url, model: name, key: key)
    }

    func isEnabled(for source: Source) -> Bool {
        (source == .search ? searchEnabled : selectionEnabled) && configuration != nil
    }

    func selectionTools(for text: String, matches: [SelectionTool.Match]) async -> [SelectionTool.Match]? {
        let direct = matches.filter(\.isDirectAnswer)
        let optional = matches.filter { !$0.isDirectAnswer }
        if !direct.isEmpty, optional.allSatisfy(\.alwaysAvailable) { return direct + optional }
        let candidates = optional.map { Candidate(id: $0.id, title: $0.decisionTitle ?? $0.title) }
        guard let ids = await order(for: .selection, text: text, candidates: candidates) else { return nil }
        // An empty model selection already falls back to all local matches in the popup.
        guard !ids.isEmpty else { return direct.isEmpty ? [] : direct + optional }
        let byID = Dictionary(uniqueKeysWithValues: matches.map { ($0.id, $0) })
        let recommended = ids.compactMap { byID[$0] }
        let recommendedIDs = Set(ids)
        return direct + recommended + optional.filter { $0.alwaysAvailable && !recommendedIDs.contains($0.id) }
    }

    func testConnection() async throws -> String {
        guard let configuration else { throw SystemOneClient.ServiceError.configuration }
        _ = try await evaluate(configuration, source: .search, text: "2 + 2", candidates: [.init(id: "calculator")])
        return "已连接"
    }

    /// nil preserves the local ranking. An empty array means every card scored below the display threshold.
    func order(for source: Source, text: String, candidates: [Candidate]) async -> [String]? {
        guard !Task.isCancelled, isEnabled(for: source), let config = configuration,
              !candidates.isEmpty, !text.isEmpty else { return nil }
        let span = RuntimeLog.Span()
        do {
            if source == .search { try await Task.sleep(for: .milliseconds(250)) }
            try Task.checkCancellation()
            guard isEnabled(for: source), config == configuration else { return nil }
            let ids = try await evaluate(config, source: source, text: String(text.prefix(5000)), candidates: candidates)
            guard !Task.isCancelled, isEnabled(for: source), config == configuration else { return nil }
            RuntimeLog.record("ai.rank", component: source.rawValue, span: span)
            return ids
        } catch {
            if case SystemOneClient.ServiceError.http(let status) = error {
                RuntimeLog.record("ai.rank", .fallback, component: source.rawValue, span: span, code: status)
            } else {
                RuntimeLog.record("ai.rank", .fallback, component: source.rawValue, span: span, error: error)
            }
            return nil
        }
    }

    private func evaluate(_ config: SystemOneClient.Configuration, source: Source, text: String,
                          candidates: [Candidate]) async throws -> [String] {
        try await withThrowingTaskGroup(of: [String].self) { group in
            group.addTask { [client] in try await client.rankedCards(config, source: source, text: text, candidates: candidates) }
            group.addTask {
                try await Task.sleep(for: .seconds(5))
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }
}
