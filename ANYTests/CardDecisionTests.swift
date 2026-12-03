import SwiftUI
import Testing
@testable import ANY

@MainActor
struct CardDecisionTests {
    private func configured(_ transport: @escaping SystemOneClient.Transport) -> CardDecisionService {
        let decisions = CardDecisionService(defaults: makeIsolatedDefaults(), secretStore: InMemorySecretStore(),
                                            client: SystemOneClient(transport: transport))
        decisions.apiKey = "fixture-key"
        decisions.searchEnabled = true
        decisions.selectionEnabled = true
        return decisions
    }

    nonisolated private static func response(_ request: URLRequest, body: String, status: Int = 200) throws -> (Data, URLResponse) {
        let url = try #require(request.url)
        return (Data(body.utf8), try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)))
    }

    @Test("Decision settings persist independently of the default model and the two sources default to off")
    func independentSettings() {
        let defaults = makeIsolatedDefaults()
        let secrets = InMemorySecretStore()
        let general = AIService(defaults: defaults, secretStore: secrets)
        general.model = "translator"
        general.apiKey = "default-key"
        secrets.set("old-chat-key", forAccount: "service.ai.decision.apiKey")
        let decisions = CardDecisionService(defaults: defaults, secretStore: secrets)
        #expect(!decisions.searchEnabled && !decisions.selectionEnabled)
        #expect(decisions.configuration == nil)
        decisions.endpoint = "https://example.invalid/v1/systemone"
        decisions.model = "router"
        decisions.apiKey = "decision-key"
        decisions.selectionEnabled = true

        let restored = CardDecisionService(defaults: defaults, secretStore: secrets)
        #expect(restored.configuration == decisions.configuration)
        #expect(restored.isEnabled(for: .selection))
        #expect(!restored.isEnabled(for: .search))
        #expect(defaults.object(forKey: "service.ai.decision.systemOne.apiKey") == nil)
        #expect(secrets.string(forAccount: "service.ai.decision.systemOne.apiKey") == "decision-key")
        #expect(AIService(defaults: defaults, secretStore: secrets).configuration == general.configuration)
    }

    @Test("Root search routes fast and async cards together while ordinary rows stay usable")
    func searchCards() async throws {
        let services = makeIsolatedServices()
        let decisions = configured { request in
            #expect(request.url?.absoluteString == "https://zenmux.ai/api/v1/systemone")
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key")
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            let data = try #require(request.httpBody)
            let input = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(Set(input.keys) == ["model", "state", "questions"])
            #expect(input["model"] as? String == "typesafe/jev-1.14")
            #expect(input["state"] as? String == "query")
            let questions = try #require(input["questions"] as? [String: [String: Any]])
            #expect(questions.count == 3)
            var answers: [String: [String: Any]] = [:]
            for (key, question) in questions {
                let prompt = try #require(question["instructions"] as? String)
                #expect(question["type"] as? String == "score")
                #expect((question["criteria"] as? [String])?.count == 3)
                #expect(!prompt.contains("Private result content"))
                let score: Double
                if prompt.contains("slow/c") {
                    #expect(prompt.contains("Clock"))
                    score = 1.95
                } else {
                    score = prompt.contains("fast/a") ? 1.1 : 0.2
                }
                answers[key] = ["type": "score", "score": score]
            }
            let body = try JSONSerialization.data(withJSONObject: ["answers": answers])
            return try Self.response(request, body: String(decoding: body, as: UTF8.self))
        }
        let registry = services.capabilities
        registry.register(command: CommandDescriptor(id: "row", title: "query", icon: .symbol("magnifyingglass")) { _ in
            .keepOpen
        }, for: "core")

        func card(_ id: String) -> ResultItem {
            ResultItem(id: id, title: "Private result content", decisionTitle: id == "c" ? "Clock" : nil, icon: .symbol("square"),
                       kind: .instant(score: 200), actions: [], card: AnyView(Text(id)))
        }
        registry.register(instantProvider: InstantAnswerProvider(id: "instant") { _ in [card("a"), card("b")] }, for: "fast")
        registry.register(instantProvider: InstantAnswerProvider(id: "more", mode: .async) { _ in [card("c")] }, for: "slow")
        let engine = SearchEngine(capabilities: registry, commands: services.commands,
                                  usage: UsageStore(defaults: services.defaults), decisions: decisions)
        var snapshots: [ListSnapshot] = []
        for await snapshot in engine.sectionStream(for: SearchQuery(raw: "query")) { snapshots.append(snapshot) }
        let first = try #require(snapshots.first)
        #expect(first.isLoading && first.sections.flatMap(\.items).map(\.id) == ["core/row"])
        let final = try #require(snapshots.last)
        #expect(!final.isLoading)
        #expect(final.sections.flatMap(\.items).map(\.id) == ["slow/c", "fast/a", "core/row"])
    }

    @Test("Selection honors a subset, explicit empty selection, and the local fallback for unusable replies")
    func selectionReplies() async {
        let matches = ["a", "b", "c"].map { id in
            SelectionTool.Match(id: id, title: id, symbol: "square", score: 1) { _ in
                Issue.record("Routing must not start a tool session")
                return StubSelectionSession()
            }
        }
        let cases: [(String, [String]?)] = [
            (#"{"answers":{"card_0":{"type":"score","score":0.9},"card_1":{"type":"score","score":1.2},"card_2":{"type":"score","score":1.8}}}"#, ["c", "b"]),
            (#"{"answers":{"card_0":{"type":"score","score":1},"card_1":{"type":"score","score":1},"card_2":{"type":"score","score":0}}}"#, ["a", "b"]),
            (#"{"answers":{"card_0":{"type":"score","score":0},"card_1":{"type":"score","score":0.5},"card_2":{"type":"score","score":0}}}"#, []),
            (#"{"answers":{}}"#, nil), (#"{"cards":["c"]}"#, nil), ("invalid", nil)
        ]
        for (reply, expected) in cases {
            let decisions = configured { request in
                let body = try #require(request.httpBody)
                let input = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
                #expect(input["state"] as? String == "selected text")
                return try Self.response(request, body: reply)
            }
            let tools = await decisions.selectionTools(for: "selected text", matches: matches)
            #expect(tools?.map(\.id) == expected)
        }
    }

    @Test("A recommended currency card still offers enabled translation and search tools")
    func switchFromCurrency() async throws {
        let services = makeIsolatedServices()
        let host = SpyExtensionHost()
        let registry = ExtensionRegistry(services: services)
        let web = WebSearchExtension(storage: services.storage(for: "web-search"))
        registry.register(CurrencyExtension(storage: services.storage(for: "currency")))
        registry.register(TranslateExtension(storage: services.storage(for: "translate")))
        registry.register(web)
        registry.activateEnabled(host: host)
        defer { registry.deactivateAll() }

        let selection = TextSelection(text: "₩25,000", bounds: nil)
        let decisions = configured { request in
            let data = try #require(request.httpBody)
            let input = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let questions = try #require(input["questions"] as? [String: [String: Any]])
            let answers = questions.mapValues { question in
                let currency = (question["instructions"] as? String)?.contains("currency/convert") == true
                return ["type": "score", "score": currency ? 2.0 : 0.0] as [String: Any]
            }
            let body = try JSONSerialization.data(withJSONObject: ["answers": answers])
            return try Self.response(request, body: String(decoding: body, as: UTF8.self))
        }
        func toolIDs() async -> [String]? {
            let matches = await services.capabilities.matchingSelectionTools(for: selection)
            return await decisions.selectionTools(for: selection.text, matches: matches)?.map(\.id)
        }
        #expect(await toolIDs() == ["currency/convert", "translate/translate", "web-search/engines"])
        registry.setEnabled(false, for: "translate")
        for engine in web.engines { web.setEngine(engine.id, enabled: false) }
        #expect(await toolIDs() == ["currency/convert"])
    }

    @Test("Low scores keep the selection popup open and start the preferred local tool")
    func lowScoresKeepSelectionPopup() async throws {
        let decisions = configured { request in
            try Self.response(request, body: #"{"answers":{"card_0":{"type":"score","score":0.1},"card_1":{"type":"score","score":0.2}}}"#)
        }
        let selection = TextSelection(text: "fixture text", bounds: nil)
        let popup = SelectionPopupController()
        defer { popup.close(animated: false) }
        var started: [String] = []
        let tools = ["dictionary", "translate"].map { id in
            SelectionTool.Match(id: id, title: id, symbol: "text.book.closed", score: 1) { context in
                #expect(context.selection == selection)
                started.append(id)
                return StubSelectionSession()
            }
        }
        popup.show(selection, near: .zero, toolID: "translate", matches: { tools }) { tools in
            await decisions.selectionTools(for: selection.text, matches: tools)
        }
        #expect(popup.isVisible && started.isEmpty)
        let deadline = ContinuousClock.now + .seconds(2)
        while started.isEmpty && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(popup.isVisible)
        #expect(popup.selection == selection)
        #expect(started == ["translate"])
    }

    @Test("The popup appears before matching finishes and a dismissed selection cannot reopen")
    func visibleWhileLoading() async throws {
        let popup = SelectionPopupController()
        defer { popup.close(animated: false) }
        let selection = TextSelection(text: "fixture", bounds: nil)
        var started: [String] = []
        let tools = ["local", "ranked"].map { id in
            SelectionTool.Match(id: id, title: id, symbol: "clock", score: 1) { _ in
                started.append(id)
                return StubSelectionSession()
            }
        }
        for dismiss in [true, false] {
            var ranking: CheckedContinuation<[SelectionTool.Match]?, Never>?
            popup.show(selection, near: .zero, toolID: "local", matches: { tools }) { _ in
                await withCheckedContinuation { ranking = $0 }
            }
            let panel = try #require(NSApp.windows.first { $0 is SelectionPopupPanel && $0.isVisible })
            let view = try #require(panel.contentView as? NSHostingView<SelectionPopupView>)
            let model = view.rootView.model
            #expect(model.isLoading && model.selection == selection && started.isEmpty)
            let readyBy = ContinuousClock.now + .seconds(2)
            while ranking == nil && ContinuousClock.now < readyBy { await Task.yield() }
            let pending = try #require(ranking)
            #expect(popup.isVisible && popup.selection == selection && started.isEmpty)
            if dismiss { popup.close(animated: false) }
            pending.resume(returning: [tools[1]])
            await Task.yield()
            if dismiss {
                #expect(!popup.isVisible && popup.selection == nil && started.isEmpty)
            } else {
                let deadline = ContinuousClock.now + .seconds(2)
                while started.isEmpty && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(10))
                }
                #expect(popup.isVisible && !model.isLoading && started == ["ranked"])
            }
        }
    }

    @Test("Testing a custom endpoint sends a System One probe and validates the typed reply before opt-in")
    func probe() async throws {
        let decisions = configured { request in
            #expect(request.url?.absoluteString == "http://localhost:8080/custom-decisions")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            let data = try #require(request.httpBody)
            let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(body["model"] as? String == "custom")
            #expect(body["state"] as? String == "2 + 2")
            return try Self.response(request, body: #"{"model":"custom","answers":{"card_0":{"type":"score","score":1.99}}}"#)
        }
        decisions.apiKey = ""
        decisions.endpoint = "http://localhost:8080/custom-decisions"
        decisions.model = "custom"
        decisions.searchEnabled = false
        decisions.selectionEnabled = false
        #expect(try await decisions.testConnection() == "已连接")
    }

    @Test("Rejected, out-of-range and wrong-type answers fall back to the local result")
    func invalidReplies() async {
        for (status, reply) in [(401, #"{"error":"unauthorized"}"#),
                                (200, #"{"answers":{"card_0":{"type":"score","score":2.1}}}"#),
                                (200, #"{"answers":{"card_0":{"type":"noul","noul":0.9}}}"#)] {
            let decisions = configured { try Self.response($0, body: reply, status: status) }
            #expect(await decisions.order(for: .selection, text: "2 + 2", candidates: [.init(id: "calc")]) == nil)
        }
    }

    @Test("A slow decision gives way to local results even when the endpoint stays open")
    func decisionTimeout() async {
        let decisions = configured { _ in
            try await Task.sleep(for: .seconds(30))
            Issue.record("The timed-out request was not cancelled")
            throw CancellationError()
        }
        let clock = ContinuousClock.now
        let order = await decisions.order(for: .selection, text: "example", candidates: [.init(id: "translate")])
        #expect(order == nil)
        #expect(ContinuousClock.now - clock < .seconds(10))
    }

    @Test("Disabled sources, empty candidates and superseded typing skip the request")
    func skipsUnneededRequests() async {
        let decisions = configured { _ in
            Issue.record("Unexpected model request")
            throw CancellationError()
        }
        let choices = [CardDecisionService.Candidate(id: "calculator/result")]
        decisions.selectionEnabled = false
        #expect(await decisions.order(for: .selection, text: "12", candidates: choices) == nil)
        #expect(await decisions.order(for: .search, text: "12", candidates: []) == nil)
        let typing = Task { await decisions.order(for: .search, text: "12", candidates: choices) }
        await Task.yield()
        typing.cancel()
        #expect(await typing.value == nil)
    }
}
