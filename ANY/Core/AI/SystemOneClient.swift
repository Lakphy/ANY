import Foundation

/// A single System One call evaluates every candidate against the same input and rubric.
nonisolated struct SystemOneClient: Sendable {
    struct Configuration: Hashable, Sendable {
        let endpoint: URL
        let model: String
        let key: String
    }

    struct Candidate: Sendable {
        let id: String
        var title: String? = nil
    }

    enum Source: String, Sendable { case search, selection }

    enum ServiceError: LocalizedError {
        case configuration, invalidAnswers, http(Int)

        var errorDescription: String? {
            switch self {
            case .configuration: "请检查 System One 接口地址、模型和 API Key。"
            case .invalidAnswers: "System One 接口未返回完整、有效的卡片评分。"
            case .http(let status): "System One 接口返回 HTTP \(status)。"
            }
        }
    }

    private struct Question: Encodable {
        let type = "score"
        let instructions: String
        let criteria = ["Irrelevant to this input", "Useful secondary card", "Directly answers the user's intent"]
    }

    private struct Body: Encodable {
        let model: String
        let state: String
        let questions: [String: Question]
    }

    private struct Response: Decodable {
        struct Answer: Decodable {
            let type: String
            let score: Double
        }
        let answers: [String: Answer]
    }

    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    let transport: Transport

    init(transport: @escaping Transport = { try await HTTPTransport.data(for: $0, operation: "ai.rank.http") }) {
        self.transport = transport
    }

    func rankedCards(_ config: Configuration, source: Source, text: String, candidates: [Candidate]) async throws -> [String] {
        var seen = Set<String>()
        let candidates = candidates.filter { seen.insert($0.id).inserted }
        var questions: [String: Question] = [:]
        let context = source == .search ? "launcher search query" : "text selected by the user"
        for (index, candidate) in candidates.enumerated() {
            let card = [candidate.id, candidate.title].compactMap { $0 }.joined(separator: " · ")
            questions["card_\(index)"] = Question(instructions: "How useful is the card ‘\(card)’ for this \(context)?")
        }

        var request = URLRequest(url: config.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 5
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if !config.key.isEmpty {
            request.setValue("Bearer \(config.key)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONEncoder().encode(Body(model: config.model, state: text, questions: questions))
        let (data, response) = try await transport(request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else { throw ServiceError.http(http.statusCode) }
        guard let reply = try? JSONDecoder().decode(Response.self, from: data) else { throw ServiceError.invalidAnswers }

        var ranked: [(index: Int, score: Double)] = []
        for index in candidates.indices {
            guard let answer = reply.answers["card_\(index)"], answer.type == "score", (0...2).contains(answer.score)
            else { throw ServiceError.invalidAnswers }
            if answer.score >= 1 { ranked.append((index, answer.score)) }
        }
        return ranked.sorted { $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score }
            .map { candidates[$0.index].id }
    }
}
