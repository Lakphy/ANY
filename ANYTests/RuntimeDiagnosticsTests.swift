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
}
