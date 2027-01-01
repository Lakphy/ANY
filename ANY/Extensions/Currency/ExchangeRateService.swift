import Foundation

enum RateLoadFailure: Error, Equatable {
    /// Cloudflare challenge, HTTP 403, or a body that is not JSON.
    case blocked
    /// JSON or transport failure that is not a challenge page.
    case unavailable
}

enum RateSource: String, Codable, CaseIterable {
    case hourly = "ExchangeRate.fun"
    case daily = "ExchangeRate-API"

    var interval: TimeInterval { self == .hourly ? 3600 : 86400 }
    var website: URL {
        switch self {
        case .hourly: URL(string: "https://www.exchangerate.fun")!
        case .daily: URL(string: "https://www.exchangerate-api.com")!
        }
    }

    func fetch() async throws -> RateTable {
        let endpoint = self == .hourly ? "https://api.exchangerate.fun/latest?base=USD" : "https://open.er-api.com/v6/latest/USD"
        let request = URLRequest(url: URL(string: endpoint)!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        let (data, response) = try await HTTPTransport.data(for: request, operation: "currency.rates.http")
        guard let http = response as? HTTPURLResponse else { throw RateLoadFailure.unavailable }
        let headers = Dictionary(uniqueKeysWithValues: http.allHeaderFields.compactMap { key, value -> (String, String)? in
            guard let name = key as? String, let text = value as? String else { return nil }
            return (name, text)
        })
        return try interpret(status: http.statusCode, headers: headers, data: data)
    }

    /// Classifies a challenge page before JSON decoding, so HTML is not reported as a schema miss.
    func interpret(status: Int, headers: [String: String] = [:], data: Data) throws -> RateTable {
        if Self.isBlocked(status: status, headers: headers, data: data) { throw RateLoadFailure.blocked }
        guard status == 200 else { throw RateLoadFailure.unavailable }
        do {
            return try decode(data)
        } catch {
            throw RateLoadFailure.unavailable
        }
    }

    static func isBlocked(status: Int, headers: [String: String], data: Data) -> Bool {
        let fields = Dictionary(headers.map { ($0.key.lowercased(), $0.value.lowercased()) }, uniquingKeysWith: { _, new in new })
        if fields["cf-mitigated"] != nil { return true }
        if fields["content-type"]?.contains("html") == true { return true }
        if status == 403 { return true }
        return !looksLikeJSON(data)
    }

    func decode(_ data: Data) throws -> RateTable {
        struct Payload: Decodable {
            let base, base_code, result: String?
            let timestamp, time_last_update_unix: TimeInterval?
            let rates: [String: Decimal]
        }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        let hourly = self == .hourly
        guard (hourly ? payload.base : payload.base_code) == "USD", hourly || payload.result == "success",
              let time = hourly ? payload.timestamp : payload.time_last_update_unix, time > 0,
              payload.rates["USD"] == 1 else { throw URLError(.cannotParseResponse) }
        return RateTable(source: self, published: Date(timeIntervalSince1970: time), rates: payload.rates)
    }

    private static func looksLikeJSON(_ data: Data) -> Bool {
        guard let first = data.first(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0A && $0 != 0x0D }) else { return false }
        return first == UInt8(ascii: "{") || first == UInt8(ascii: "[")
    }
}

struct RateTable: Codable, Equatable {
    let source: RateSource
    let published: Date
    let rates: [String: Decimal]

    func rate(from: String, to: String) -> Decimal? {
        guard let base = rates[from], let target = rates[to], base > 0, target > 0 else { return nil }
        let rate = target / base
        return rate > 0 && !rate.isNaN ? rate : nil
    }
}

struct ExchangeQuote {
    let rate: Decimal
    let table: RateTable?
    var isStale = false
    /// The hourly feed answered with a challenge or non-JSON body. `table` is then the daily reference.
    var hourlyBlocked = false

    var sourceLabel: String {
        if hourlyBlocked, table?.source == .daily { return "小时源被拦截，当前为每日参考价" }
        return table?.source == .hourly ? "小时参考价" : "每日参考价"
    }
}

/// A single USD table serves all amounts and pairs. Overlapping searches share each
/// download, and a failed refresh never overwrites a newer persisted observation.
final class ExchangeRateService {
    private static let historyKey = "hourlyHistory"

    private let storage: ExtensionStorage
    private let load: (RateSource) async throws -> RateTable
    private let historyFetch: (URL) async throws -> Data
    private let now: () -> Date
    private var tables: [RateSource: RateTable] = [:]
    private var inFlight: [RateSource: Task<Void, Never>] = [:]
    private var retryAfter: [RateSource: Date] = [:]
    private var hourlyFailures = 0
    private var hourlyBlocked = false
    private var observations: [RateObservation] = []
    private var historyTask: Task<Void, Never>?
    private var historyAttemptedAt: Date?
    private var historySucceeded = false
    private var historyProblem: HistoryProblem?
    private var catchUpHeadline: HeadlineQuote?
    private var catchUpStarted: Date?

    private struct HeadlineQuote: Equatable {
        var published: Date
        var rate: Decimal
    }

    private enum HistoryProblem {
        case none
        case catalogFailed
        case unreadable
    }

    init(storage: ExtensionStorage, now: @escaping () -> Date = { .now },
         load: @escaping (RateSource) async throws -> RateTable = { try await $0.fetch() },
         historyFetch: @escaping (URL) async throws -> Data = { try await RateHistory.fetch($0) }) {
        self.storage = storage
        self.now = now
        self.load = load
        self.historyFetch = historyFetch
        for source in RateSource.allCases {
            tables[source] = storage.value(RateTable.self, forKey: source.rawValue)
        }
        observations = storage.value([RateObservation].self, forKey: Self.historyKey) ?? []
        // A fresh archive already on disk is the last successful read. Age it from the newest
        // snapshot so the next hour is fetched once, without a request on every search.
        if let newest = observations.map(\.collectedAt).max() {
            historyProblem = HistoryProblem.none
            historySucceeded = true
            historyAttemptedAt = newest
        }
    }

    /// A healthy card rechecks once a minute. While the hourly feed is failing, wait
    /// 2, 4, 8… minutes, capped at an hour, instead of hitting it every minute.
    func pollInterval() -> TimeInterval { hourlyBackoff }

    private var hourlyBackoff: TimeInterval {
        guard hourlyFailures > 0 else { return 60 }
        return min(3600, TimeInterval(60 << min(hourlyFailures, 6)))
    }

    private func cachedQuote(_ source: RateSource, from: String, to: String) -> ExchangeQuote? {
        guard let table = tables[source], let rate = table.rate(from: from, to: to) else { return nil }
        let age = now().timeIntervalSince(table.published)
        guard age >= -300, age < 7 * 86400 else { return nil }
        return ExchangeQuote(rate: rate, table: table, isStale: age >= source.interval)
    }

    func cachedQuote(from: String, to: String) -> ExchangeQuote? {
        if from == to { return ExchangeQuote(rate: 1, table: nil) }
        // A blocked hourly response must not win just because its cached table is newer.
        if hourlyBlocked, let daily = cachedQuote(.daily, from: from, to: to) { return signaled(daily) }
        return signaled(RateSource.allCases.compactMap { cachedQuote($0, from: from, to: to) }
            .max { ($0.table?.published ?? .distantPast) < ($1.table?.published ?? .distantPast) })
    }

    func quote(from: String, to: String, retry: Bool = false) async -> ExchangeQuote? {
        if from == to { return ExchangeQuote(rate: 1, table: nil) }
        await refresh(.hourly, retry: retry)
        if !hourlyBlocked, let hourly = cachedQuote(.hourly, from: from, to: to), !hourly.isStale { return hourly }
        guard !Task.isCancelled else { return nil }
        await refresh(.daily, retry: retry)
        return cachedQuote(from: from, to: to)
    }

    private func signaled(_ quote: ExchangeQuote?) -> ExchangeQuote? {
        guard var quote else { return nil }
        if hourlyBlocked, quote.table?.source == .daily { quote.hourlyBlocked = true }
        return quote
    }

    private func refresh(_ source: RateSource, retry: Bool) async {
        let date = now()
        let sourceTag: StaticString = source == .hourly ? "hourly" : "daily"
        if let table = tables[source] {
            if (-300..<source.interval).contains(date.timeIntervalSince(table.published)) {
                RuntimeLog.record("cache.access", component: "currency.rates", metrics: ["hit": 1], tags: ["source": sourceTag])
                return
            }
            RuntimeLog.record("cache.access", component: "currency.rates", metrics: ["stale": 1], tags: ["source": sourceTag])
        } else {
            RuntimeLog.record("cache.access", component: "currency.rates", metrics: ["miss": 1], tags: ["source": sourceTag])
        }
        if let pending = inFlight[source] {
            await pending.value
            return
        }
        guard retry || date >= retryAfter[source, default: .distantPast] else { return }
        let task = Task {
            defer { inFlight[source] = nil }
            retryAfter[source] = now().addingTimeInterval(source == .hourly ? hourlyBackoff : 60)
            let span = RuntimeLog.Span()
            do {
                let table = try await load(source)
                guard table.source == source, table.published <= now().addingTimeInterval(300) else {
                    RuntimeLog.record("currency.invalidTable", .failed, component: source.rawValue, span: span)
                    if source == .hourly { markHourlyFailure(blocked: false) }
                    return
                }
                if let old = tables[source], old.published <= now().addingTimeInterval(300), old.published > table.published { return }
                RuntimeLog.record("currency.refresh", component: source.rawValue, span: span)
                tables[source] = table
                storage.set(table, forKey: source.rawValue)
                if source == .hourly {
                    hourlyFailures = 0
                    hourlyBlocked = false
                    retryAfter[source] = now().addingTimeInterval(60)
                }
            } catch let failure as RateLoadFailure where failure == .blocked && source == .hourly {
                RuntimeLog.record("currency.blocked", .fallback, component: source.rawValue, span: span)
                markHourlyFailure(blocked: true)
            } catch {
                RuntimeLog.record("currency.refresh", .failed, component: source.rawValue, span: span, error: error)
                if source == .hourly { markHourlyFailure(blocked: false) }
            }
        }
        inFlight[source] = task
        await task.value
    }

    private func markHourlyFailure(blocked: Bool) {
        hourlyFailures = min(hourlyFailures + 1, 8)
        if blocked { hourlyBlocked = true }
        retryAfter[.hourly] = now().addingTimeInterval(hourlyBackoff)
    }

    /// Read a single UTC day's latest archived observation on demand. Keep historical
    /// tables separate from the current quote and the rolling 24-hour chart.
    func archivedObservation(on date: Date) async throws -> RateObservation? {
        let day = UTCClock.dayString(date)
        let data = try await historyFetch(RateHistory.url(HistorySlot.indexPath(day: day)))
        let index = try JSONDecoder().decode(HistoryDayIndex.self, from: data)
        guard let hour = (0..<24).reversed().map({ String(format: "%02d", $0) }).first(where: index.hours.contains)
        else { return nil }
        let slot = HistorySlot(day: day, hour: hour)
        if let existing = observations.first(where: { UTCClock.hourKey($0.collectedAt) == slot.hourKey }) {
            return existing
        }
        try Task.checkCancellation()
        let bytes = try await historyFetch(RateHistory.url(slot.path))
        let result = try RateHistory.snapshot(from: bytes)
        guard UTCClock.hourKey(result.collectedAt) == slot.hourKey else { return nil }
        return result
    }

    /// The series behind the pair chart. One USD archive serves every pair. A headline that
    /// has moved past that archive extends the line at once, and each poll fetches the next
    /// hour instead of waiting out the success lock. The open daily source has no history endpoint.
    func trend(
        from: String,
        to: String,
        source: RateSource,
        headlinePublished: Date? = nil,
        headlineRate: Decimal? = nil,
        retry: Bool = false
    ) async -> RateTrend {
        guard source == .hourly else { return .noHistory }
        let headline = headlinePublished.flatMap { published in
            headlineRate.map { HeadlineQuote(published: published, rate: $0) }
        }
        let catching = headline.map { shouldCatchUp($0, from: from, to: to) } ?? false
        await refreshHistory(force: retry || catching)
        if let headline { settleCatchUp(headline, from: from, to: to) }
        return trendFromCache(from: from, to: to, headline: headline)
    }

    /// A successful fetch locks the archive for an hour. While the headline is ahead, each
    /// card poll fetches again until the matching hour is archived or the catch-up window runs out.
    private func shouldCatchUp(_ headline: HeadlineQuote, from: String, to: String) -> Bool {
        guard archiveLags(headline, from: from, to: to) else { return false }
        if catchUpHeadline != headline {
            catchUpHeadline = headline
            catchUpStarted = now()
        }
        guard let catchUpStarted, now().timeIntervalSince(catchUpStarted) <= RateHistory.catchUpWindow else { return false }
        return observations.contains { isInWindow($0, now: now()) }
    }

    private func settleCatchUp(_ headline: HeadlineQuote, from: String, to: String) {
        guard archiveLags(headline, from: from, to: to) else {
            catchUpHeadline = nil
            catchUpStarted = nil
            return
        }
        if catchUpHeadline != headline {
            catchUpHeadline = headline
            catchUpStarted = now()
        }
        let elapsed = catchUpStarted.map { now().timeIntervalSince($0) } ?? 0
        if elapsed > RateHistory.catchUpWindow {
            if !historySucceeded {
                historySucceeded = true
                historyAttemptedAt = now()
            }
            return
        }
        if observations.contains(where: { isInWindow($0, now: now()) }) {
            historySucceeded = false
        }
    }

    private func archiveLags(_ headline: HeadlineQuote, from: String, to: String) -> Bool {
        let recent = observations.filter { isInWindow($0, now: now()) }
        guard let newest = recent.max(by: { $0.collectedAt < $1.collectedAt }) else { return false }
        if newest.table.published < headline.published.addingTimeInterval(-5) { return true }
        return newest.table.rate(from: from, to: to) != headline.rate
    }

    private func refreshHistory(force: Bool) async {
        if let historyTask {
            await historyTask.value
            return
        }
        guard force || shouldRefreshHistory(at: now()) else { return }
        let task = Task { await self.loadHistory() }
        historyTask = task
        await task.value
    }

    private func shouldRefreshHistory(at date: Date) -> Bool {
        if let historyAttemptedAt {
            let wait = historySucceeded ? RateHistory.successInterval : RateHistory.failureInterval
            return date >= historyAttemptedAt.addingTimeInterval(wait)
        }
        guard let newest = observations.map(\.collectedAt).max() else { return true }
        return date.timeIntervalSince(newest) > RateHistory.freshSnapshotAge
    }

    private func loadHistory() async {
        defer { historyTask = nil }
        let catalog: HistoryCatalog
        do {
            let data = try await historyFetch(RateHistory.url("history/index.json"))
            catalog = try JSONDecoder().decode(HistoryCatalog.self, from: data)
        } catch {
            RuntimeLog.record("currency.history.load", .failed, component: "currency", error: error, tags: ["stage": "catalog"])
            // Keep a window we already have and try again on the hourly cadence.
            if observations.contains(where: { isInWindow($0, now: now()) }) {
                finishHistoryLoad(problem: .none, succeeded: true)
            } else {
                finishHistoryLoad(problem: .catalogFailed, succeeded: false)
            }
            return
        }

        let date = now()
        var hoursByDay: [String: [String]] = [:]
        let expectedDays = RateHistory.days(coveringLookbackFrom: date).filter { catalog.dates.contains($0) }
        for day in expectedDays {
            do {
                let data = try await historyFetch(RateHistory.url(HistorySlot.indexPath(day: day)))
                let index = try JSONDecoder().decode(HistoryDayIndex.self, from: data)
                hoursByDay[day] = index.hours
            } catch {
                continue
            }
        }

        let slots = RateHistory.slots(now: date, hoursByDay: hoursByDay)
        let known = Set(observations.map { UTCClock.hourKey($0.collectedAt) })
        var failed = 0
        var attempted = 0
        for slot in slots where !known.contains(slot.hourKey) {
            attempted += 1
            do {
                let data = try await historyFetch(RateHistory.url(slot.path))
                let observation = try RateHistory.snapshot(from: data)
                let key = UTCClock.hourKey(observation.collectedAt)
                observations.removeAll { UTCClock.hourKey($0.collectedAt) == key }
                observations.append(observation)
            } catch {
                failed += 1
            }
        }
        pruneObservations()

        let readable = observations.contains { isInWindow($0, now: date) }
        let indexesMissing = !expectedDays.isEmpty && hoursByDay.isEmpty
        let samplesMissing = attempted > 0 && failed == attempted && !readable
        let problem: HistoryProblem = (indexesMissing || samplesMissing) ? .unreadable : .none
        if problem != .none {
            RuntimeLog.record("currency.history.load", .failed, component: "currency",
                              metrics: ["attempted": attempted, "failed": failed],
                              tags: ["stage": indexesMissing ? "dayIndex" : "samples"])
        }
        finishHistoryLoad(problem: problem, succeeded: problem == .none)
    }

    private func finishHistoryLoad(problem: HistoryProblem, succeeded: Bool) {
        historyProblem = problem
        historySucceeded = succeeded
        historyAttemptedAt = now()
        storage.set(observations, forKey: Self.historyKey)
    }

    private func trendFromCache(from: String, to: String, headline: HeadlineQuote?) -> RateTrend {
        let date = now()
        var recent = observations.filter { isInWindow($0, now: date) }
        if let headline {
            recent = RateHistory.includingHeadline(
                recent, published: headline.published, rate: headline.rate, from: from, to: to
            )
        }
        let points = RateHistory.points(observations: recent, from: from, to: to)
        if points.count >= 2 { return .series(points) }
        return historyProblem == HistoryProblem.none ? .notEnoughHistory : .unavailable
    }

    private func isInWindow(_ observation: RateObservation, now date: Date) -> Bool {
        let cutoff = date.addingTimeInterval(-RateHistory.lookback)
        return observation.collectedAt >= cutoff && observation.collectedAt <= date.addingTimeInterval(300)
    }

    private func pruneObservations() {
        let date = now()
        let earliest = date.addingTimeInterval(-(RateHistory.lookback + 12 * 3600))
        let latest = date.addingTimeInterval(300)
        var byHour: [String: RateObservation] = [:]
        for observation in observations where observation.collectedAt >= earliest && observation.collectedAt <= latest {
            let key = UTCClock.hourKey(observation.collectedAt)
            if byHour[key] == nil { byHour[key] = observation }
        }
        observations = byHour.values.sorted { $0.collectedAt < $1.collectedAt }
    }
}
