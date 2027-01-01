import AppKit
import Foundation
import OSLog
import Testing
@testable import ANY

struct RuntimeDiagnosticsTests {
    private func waitUntil(_ condition: () -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(condition())
    }

    @Test func stalledWriterDoesNotBlockProducersOrGrowTheInbox() async throws {
        let resume = DispatchSemaphore(value: 0)
        let batches = OSAllocatedUnfairLock(initialState: [[RuntimeLog.Event]]())
        let log = RuntimeLog(capacity: 4) { events in
            let first = batches.withLock {
                $0.append(events)
                return $0.count == 1
            }
            if first {
                #expect(resume.wait(timeout: .now() + 5) == .success)
            }
        }
        let item = RuntimeLog.makeEvent("test", .ok)
        log.submit(item)
        try await waitUntil { batches.withLock { !$0.isEmpty } }
        DispatchQueue.concurrentPerform(iterations: 100) { _ in log.submit(item) }
        resume.signal()
        try await waitUntil { batches.withLock { $0.count == 2 } }
        let second = batches.withLock { $0.last ?? [] }
        #expect(second.filter { $0.event == "test" }.count == 4)
        #expect(second.last?.metrics?["count"] == 96)
    }

    @Test func writerFailureBacksOffAndReportsLossOnRecovery() async throws {
        let attempts = OSAllocatedUnfairLock(initialState: [[RuntimeLog.Event]]())
        let log = RuntimeLog(retryDelay: .milliseconds(100)) { events in
            let first = attempts.withLock {
                $0.append(events)
                return $0.count == 1
            }
            if first { throw POSIXError(.ENOSPC) }
        }
        let item = RuntimeLog.makeEvent("test", .ok)
        log.submit(item)
        let limit = ContinuousClock.now + .seconds(5)
        while attempts.withLock({ $0.count < 2 }) && ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(10))
            log.submit(item)
        }
        let recovered = attempts.withLock { $0.dropFirst().first ?? [] }
        #expect(recovered.contains { $0.event == "diagnostics.dropped" && ($0.metrics?["count"] ?? 0) >= 1 })
    }

    @Test func writesPrivateBoundedJSONLinesAndExpiresOnlyOwnedFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = DiagnosticFiles(maxBytes: 600)
        let old = Date(timeIntervalSince1970: 86_400 * 100)
        let new = old.addingTimeInterval(86_400 * 7)
        let error = NSError(domain: "sensitive-domain", code: 13, userInfo: [
            NSLocalizedDescriptionKey: "sensitive-message", NSFilePathErrorKey: "sensitive-path"
        ])
        let event = RuntimeLog.makeEvent("history.save", .failed, error: error)
        try files.append([event], in: directory, now: old)
        let unrelated = directory.appending(path: "notes.txt")
        try Data().write(to: unrelated)
        try files.append(Array(repeating: event, count: 20), in: directory, now: new)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(Set(names) == ["runtime.107.jsonl", "runtime.107.previous", "notes.txt"])
        for name in names where name.hasPrefix("runtime.") {
            let url = directory.appending(path: name)
            let data = try Data(contentsOf: url)
            #expect(data.count <= 600)
            #expect(!String(decoding: data, as: UTF8.self).contains("sensitive-"))
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            #expect(attributes[.posixPermissions] as? Int == 0o600)
            for line in data.split(separator: 10) {
                let json = try #require(JSONSerialization.jsonObject(with: Data(line)) as? [String: Any])
                let record = try #require(json["record"] as? [String: Any])
                #expect(record["code"] as? Int == 13)
                #expect(record["domain"] as? String == "application")
            }
        }
    }

    @Test func interruptedAppendKeepsEarlierRowsAndRepairsTheTail() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = DiagnosticFiles()
        let now = Date(timeIntervalSince1970: 86_400)
        try files.append([RuntimeLog.makeEvent("before", .ok)], in: directory, now: now)
        let url = directory.appending(path: "runtime.1.jsonl")
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{incomplete".utf8))
        try handle.close()
        try files.append([RuntimeLog.makeEvent("after", .ok)], in: directory, now: now)
        let actual = try Data(contentsOf: url).split(separator: 10).map { line in
            let object = try #require(JSONSerialization.jsonObject(with: Data(line)) as? [String: Any])
            let record = try #require(object["record"] as? [String: Any])
            return try #require(record["event"] as? String)
        }
        #expect(actual == ["before", "after"])
    }

    @MainActor @Test func corruptHistoryReturnsNormallyAndDoesNotLogItsContents() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("private-history-text".utf8).write(to: url)
        let captured = OSAllocatedUnfairLock(initialState: [RuntimeLog.Event]())
        let log = RuntimeLog { batch in
            captured.withLock { $0.append(contentsOf: batch) }
        }
        let history = RuntimeLog.$destination.withValue(log) { TranslationHistory(fileURL: url) }
        #expect(history.entries.isEmpty)
        try await waitUntil { captured.withLock { !$0.isEmpty } }
        let events = captured.withLock { $0 }
        #expect(events.map(\.event) == ["translate.history.load"])
        let encoded = String(decoding: try JSONEncoder().encode(events), as: UTF8.self)
        #expect(!encoded.contains("private-history-text"))
        #expect(!encoded.contains(url.lastPathComponent))
    }

    @MainActor @Test func searchActionAndCardRequestShareOperationIDWithoutLeakingSensitiveFields() async throws {
        let captured = OSAllocatedUnfairLock(initialState: [RuntimeLog.Event]())
        let log = RuntimeLog { batch in
            captured.withLock { $0.append(contentsOf: batch) }
        }
        let capabilities = CapabilityRegistry()
        let commands = CommandStore(defaults: makeIsolatedDefaults())
        let usage = UsageStore(defaults: makeIsolatedDefaults())
        let secretAppPath = "/Applications/SecretApp.app"
        let secretTitle = "SecretAppTitle"
        let secretQuery = "SecretApp"
        capabilities.register(searchProvider: SearchProvider(id: "apps", mode: .fast) { _ in
            [ResultItem(
                id: secretAppPath,
                title: secretTitle,
                icon: .symbol("app"),
                kind: .application,
                actions: [ItemAction("Open Secret") { _ in .dismiss }]
            )]
        }, for: "applications")

        let engine = SearchEngine(capabilities: capabilities, commands: commands, usage: usage)
        let model = LauncherViewModel(root: engine, usage: usage)
        let host = SpyExtensionHost()
        model.host = host
        let sessionOp = UUID()

        try await RuntimeLog.$destination.withValue(log) {
            model.prepareForPresentation(resetToRoot: true, rootQuery: secretQuery, operation: sessionOp)
            try await waitUntil {
                captured.withLock { events in
                    events.contains { $0.event == "search.finished" }
                }
            }
            model.performPrimary()
            try await waitUntil {
                captured.withLock { events in
                    events.contains { $0.event == "action.executed" }
                }
            }
            let cardRequest = CardRequest<Int, String>()
            let cardTask = cardRequest.load(for: 1, operationID: sessionOp) {
                RuntimeLog.record("card.load", .ok, component: "weather",
                                  metrics: ["cached": 0, "stale": 0],
                                  tags: ["placeKind": "named", "result": "ready"])
                return "ok"
            }
            await cardTask?.value
            try await waitUntil {
                captured.withLock { events in
                    events.contains { $0.event == "card.load" }
                }
            }
        }

        let events = captured.withLock { $0 }
        let names = Set(events.map(\.event))
        #expect(names.contains("search.firstSnapshot"))
        #expect(names.contains("search.finished"))
        #expect(names.contains("search.provider"))
        #expect(names.contains("search.rank"))
        #expect(names.contains("launcher.applySnapshot"))
        #expect(names.contains("action.executed"))
        #expect(names.contains("card.load"))

        for event in events {
            #expect(event.operation == sessionOp)
        }

        let finished = try #require(events.first { $0.event == "search.finished" })
        #expect(finished.metrics?["isEmpty"] == 0)
        #expect(finished.metrics?["lengthBucket"] == 10)
        #expect(finished.metrics?["isRoot"] == 1)
        #expect(finished.metrics?["isLoading"] == 0)
        #expect((finished.metrics?["results"] ?? 0) >= 1)
        #expect(finished.tags?["page"] == "root")
        #expect(finished.tags?["queryShape"] == "plain")

        let action = try #require(events.first { $0.event == "action.executed" })
        #expect(action.tags?["page"] == "root")
        #expect(action.tags?["resultKind"] == "application")
        #expect(action.tags?["slot"] == "primary")
        #expect(action.tags?["actionOutcome"] == "dismiss")
        #expect(action.metrics?["rank"] == 0)

        let encoded = String(decoding: try JSONEncoder().encode(events), as: UTF8.self)
        #expect(!encoded.contains(secretAppPath))
        #expect(!encoded.contains(secretTitle))
        #expect(!encoded.contains(secretQuery))
        #expect(!encoded.contains("Open Secret"))
    }

    @MainActor @Test func gridSearchEmitsStandardSearchEventsWithoutLeakingQuery() async throws {
        final class TestGrid: GridDataSource {
            let title = "Grid"
            let icon = ItemIcon.symbol("square.grid.2x2")
            let searchPlaceholder = "Search"
            func sections(for query: SearchQuery) async -> [ResultSection] {
                [ResultSection(id: "s", title: nil, items: [
                    ResultItem(id: "secret-grid-item", title: "SecretGridTitle", icon: .symbol("star"), actions: [])
                ])]
            }
        }
        let captured = OSAllocatedUnfairLock(initialState: [RuntimeLog.Event]())
        let log = RuntimeLog { batch in
            captured.withLock { $0.append(contentsOf: batch) }
        }
        let engine = SearchEngine(capabilities: CapabilityRegistry(), commands: CommandStore(defaults: makeIsolatedDefaults()), usage: UsageStore(defaults: makeIsolatedDefaults()))
        let model = LauncherViewModel(root: engine, usage: UsageStore(defaults: makeIsolatedDefaults()))
        let sessionOp = UUID()

        try await RuntimeLog.$destination.withValue(log) {
            model.beginSession(operation: sessionOp)
            await model.open(.grid(TestGrid()), animated: false)
            model.query = "private-grid-query"
            try await waitUntil {
                captured.withLock { events in
                    events.contains { $0.event == "search.finished" && $0.tags?["page"] == "grid" }
                }
            }
        }

        let events = captured.withLock { $0 }
        let first = try #require(events.first { $0.event == "search.firstSnapshot" && $0.tags?["page"] == "grid" })
        let finished = try #require(events.first { $0.event == "search.finished" && $0.tags?["page"] == "grid" })
        #expect(first.operation == sessionOp)
        #expect(finished.operation == sessionOp)
        #expect(finished.metrics?["isRoot"] == 0)
        #expect(finished.metrics?["isEmpty"] == 0)
        #expect(finished.metrics?["results"] == 1)

        let encoded = String(decoding: try JSONEncoder().encode(events), as: UTF8.self)
        #expect(!encoded.contains("private-grid-query"))
        #expect(!encoded.contains("secret-grid-item"))
        #expect(!encoded.contains("SecretGridTitle"))
    }

    @MainActor @Test func queryShapeClassifiesAllSupportedForms() {
        let capabilities = CapabilityRegistry()
        capabilities.register(instantProvider: InstantAnswerProvider(
            id: "prefix",
            mode: .async,
            canHandle: { $0.raw.hasPrefix("tr ") },
            items: { _ in [] }
        ), for: "translate")
        let engine = SearchEngine(capabilities: capabilities, commands: CommandStore(defaults: makeIsolatedDefaults()), usage: UsageStore(defaults: makeIsolatedDefaults()))

        func snapshot(_ id: String) -> ListSnapshot {
            ListSnapshot(sections: [ResultSection(id: "s", title: nil, items: [
                ResultItem(id: id, title: "t", icon: .symbol("star"), actions: [])
            ])])
        }

        #expect(engine.queryShape(for: SearchQuery(raw: "2+2"), snapshot: snapshot("calculator/result")) == .calculator)
        #expect(engine.queryShape(for: SearchQuery(raw: "weather"), snapshot: snapshot("weather/forecast")) == .weather)
        #expect(engine.queryShape(for: SearchQuery(raw: "BA1444"), snapshot: snapshot("flight/status")) == .flight)
        #expect(engine.queryShape(for: SearchQuery(raw: "100USD"), snapshot: snapshot("currency/conversion")) == .currency)
        #expect(engine.queryShape(for: SearchQuery(raw: "tr hello"), snapshot: ListSnapshot(sections: [])) == .translatePrefix)
        #expect(engine.queryShape(for: SearchQuery(raw: "github.com"), snapshot: snapshot("web-search/open-url")) == .url)
        #expect(engine.queryShape(for: SearchQuery(raw: "cb test"), snapshot: snapshot("clipboard/history#arg")) == .aliasArgument)
        #expect(engine.queryShape(for: SearchQuery(raw: "safari"), snapshot: snapshot("applications/Safari")) == .plain)
    }

    @Test func mainThreadDelayBucketsSplitAt16_50_100Ms() {
        var buckets = RuntimeHealth.DelayBuckets()
        buckets.record(5)
        buckets.record(15)
        buckets.record(16)
        buckets.record(49)
        buckets.record(50)
        buckets.record(99)
        buckets.record(100)
        buckets.record(260)
        #expect(buckets.under16 == 2)
        #expect(buckets.ms16To50 == 2)
        #expect(buckets.ms50To100 == 2)
        #expect(buckets.over100 == 2)
        #expect(buckets.maxMs == 260)
    }

    @MainActor @Test func weatherFlightAndCityFailuresNeverLogLocationOrFlightText() async throws {
        let captured = OSAllocatedUnfairLock(initialState: [RuntimeLog.Event]())
        let log = RuntimeLog { batch in
            captured.withLock { $0.append(contentsOf: batch) }
        }
        let weather = WeatherService(load: { _ in
            WeatherHTTP(status: 200, data: Data(#"{"results":[]}"#.utf8))
        })
        let flight = FlightService(load: { _ in
            FlightHTTP(status: 404, data: Data())
        })
        let city = CityWeatherService(load: { _ in
            CityWeatherHTTP(status: 200, data: Data("not-json".utf8))
        })

        try await RuntimeLog.$destination.withValue(log) {
            let weatherQuery = try #require(WeatherQuery.parse("weather in SecretTown"))
            _ = await weather.forecast(for: weatherQuery, preference: "", locale: .current)
            _ = await flight.lookup(FlightQuery(airline: "ZZ", number: "9999", day: nil))
            _ = city.cached(id: "secret-city-id")
            _ = await city.current(id: "secret-city-id", latitude: 35.6762, longitude: 139.6503)
            try await waitUntil {
                captured.withLock { $0.count >= 4 }
            }
        }

        let events = captured.withLock { $0 }
        let names = Set(events.map(\.event))
        #expect(names.contains("weather.geocode"))
        #expect(names.contains("flight.lookup"))
        #expect(names.contains("cache.access"))
        #expect(names.contains("city.weather.decode"))

        let encoded = String(decoding: try JSONEncoder().encode(events), as: UTF8.self)
        #expect(!encoded.contains("SecretTown"))
        #expect(!encoded.contains("ZZ9999"))
        #expect(!encoded.contains("secret-city-id"))
        #expect(!encoded.contains("35.6762"))
        #expect(!encoded.contains("139.6503"))
    }

    @MainActor @Test func clipboardPollSummaryCountsWithoutLeakingBody() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let storage = ExtensionStorage(extensionID: "clipboard", defaults: makeIsolatedDefaults(),
                                       secretStore: InMemorySecretStore(), supportDirectory: dir)
        let history = ClipboardHistory(fileURL: dir.appending(path: "history.json"),
                                       preferences: ClipboardPreferences(storage: storage))
        let pasteboard = NSPasteboard(name: .init("test.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }

        let captured = OSAllocatedUnfairLock(initialState: [RuntimeLog.Event]())
        let log = RuntimeLog { batch in
            captured.withLock { $0.append(contentsOf: batch) }
        }

        try await RuntimeLog.$destination.withValue(log) {
            pasteboard.clearContents()
            pasteboard.setString("top-secret-clipboard-body", forType: .string)
            history.captureChange(from: pasteboard, access: .alwaysDeny)
            history.captureChange(from: pasteboard, access: .alwaysAllow)

            pasteboard.clearContents()
            let secretItem = NSPasteboardItem()
            secretItem.setString("hunter2-password", forType: .string)
            secretItem.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
            pasteboard.writeObjects([secretItem])
            history.captureChange(from: pasteboard, access: .alwaysAllow)

            history.flushPollSummary()
            try await waitUntil {
                captured.withLock { events in
                    events.contains { $0.event == "clipboard.poll.summary" }
                }
            }
        }

        let events = captured.withLock { $0 }
        let summary = try #require(events.first { $0.event == "clipboard.poll.summary" })
        #expect(summary.metrics?["polls"] == 3)
        #expect(summary.metrics?["pausedForPermission"] == 1)
        #expect(summary.metrics?["recorded"] == 1)
        #expect(summary.metrics?["skippedSensitive"] == 1)
        #expect(summary.metrics?["blobFailures"] == 0)

        let encoded = String(decoding: try JSONEncoder().encode(events), as: UTF8.self)
        #expect(!encoded.contains("top-secret-clipboard-body"))
        #expect(!encoded.contains("hunter2-password"))
    }
}
