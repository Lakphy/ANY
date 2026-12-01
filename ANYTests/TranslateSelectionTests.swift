import Testing
@testable import ANY

@MainActor
struct TranslateSelectionTests {
    @Test("A rate-limited provider card follows successful translations and stays visible")
    func rateLimitedProviderFollowsSuccessfulTranslations() {
        // 法语 → 简体中文 for 春节: Google is rate-limited while AI already has a translation.
        let translated = Translation(text: "春节", source: .french, target: .chinese, service: .ai)
        let rateLimit = TranslationSelectionSession.Outcome.failure(
            "免费接口请求过于频繁，稍后再试或填写 API Key",
            needsConfiguration: false
        )
        let needsKey = TranslationSelectionSession.Outcome.failure(
            "Google API Key 无效",
            needsConfiguration: true
        )

        #expect(TranslationSelectionSession.isDisplayedFailure(rateLimit))
        #expect(TranslationSelectionSession.isDisplayedFailure(needsKey))
        #expect(!TranslationSelectionSession.isDisplayedFailure(.success(translated)))
        #expect(!TranslationSelectionSession.isDisplayedFailure(.loading))
        #expect(TranslationSelectionSession.isDisplayedFailure(AITranslationSession.Phase.failed("请求失败", isConfigurationProblem: false)))
        #expect(TranslationSelectionSession.isDisplayedFailure(AITranslationSession.Phase.cancelled))
        #expect(!TranslationSelectionSession.isDisplayedFailure(AITranslationSession.Phase.done))
        #expect(!TranslationSelectionSession.isDisplayedFailure(AITranslationSession.Phase.fallback(translated.text)))
        #expect(!TranslationSelectionSession.isDisplayedFailure(AITranslationSession.Phase.generating))

        let failed: [TranslationService: Bool] = [
            .google: TranslationSelectionSession.isDisplayedFailure(rateLimit),
            .ai: TranslationSelectionSession.isDisplayedFailure(AITranslationSession.Phase.done),
        ]
        let googleThenAI = TranslationSelectionSession.displayOrder(of: [.google, .ai]) { failed[$0] ?? false }
        #expect(googleThenAI == [.ai, .google])

        // A successful quick service stays ahead of AI; the error still follows both.
        let withDeepL = TranslationSelectionSession.displayOrder(of: [.deepL, .google, .ai]) { $0 == .google }
        #expect(withDeepL == [.deepL, .ai, .google])

        // Several errors keep their relative order and are not dropped.
        let onlyAISucceeded = TranslationSelectionSession.displayOrder(of: [.google, .deepL, .ai]) { $0 != .ai }
        #expect(onlyAISucceeded == [.ai, .google, .deepL])

        // Still loading is not an error, so a quick service keeps its place above a later translation.
        let stillLoading = TranslationSelectionSession.displayOrder(of: [.google, .ai]) { _ in false }
        #expect(stillLoading == [.google, .ai])
    }

    @Test("The default highlight stays on the first translation when a failure sorts to the end")
    func defaultSelectionStaysOnFirstTranslation() {
        let services = makeIsolatedServices()
        let ext = TranslateExtension(storage: services.storage(for: "translate"))
        let configuration = LanguageModelConfiguration(api: .chatCompletions, baseURL: "", apiKey: "sk-test", model: "gpt-4o")
        let ai = AITranslationSession(text: "春节", source: .french, target: .chinese, configuration: configuration)
        ai.restore(Translation(text: "春节", source: .french, target: .chinese, service: .ai))

        let session = TranslationSelectionSession(
            ext: ext,
            host: SpyExtensionHost(),
            text: "春节",
            entries: [TranslationSelectionSession.Entry(service: .google, outcome: .loading)],
            aiSession: ai
        )
        #expect(session.rows == [.google, .ai])
        #expect(session.selected == .google)

        // 法语 → 简体中文: Google is rate-limited after AI already translated 春节.
        session.receive(
            .failure(TranslationError.rejected(.google, status: 429, message: nil, usedAPIKey: false)),
            for: .google
        )

        #expect(session.rows == [.ai, .google])
        #expect(session.selected == .ai)
        guard case .failure(let message, needsConfiguration: false) = session.outcome(for: .google) else {
            Issue.record("Google's rate-limit error should stay visible")
            return
        }
        #expect(message == "免费接口请求过于频繁，稍后再试或填写 API Key")

        // The error is the next card down, so the user does not have to arrow up past it.
        #expect(session.moveSelection(by: 1))
        #expect(session.selected == .google)
    }
}
