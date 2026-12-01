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
}
