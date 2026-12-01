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
        let (data, response) = try await URLSession.shared.data(for: request)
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

struct RateTable: Codable {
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
    private let storage: ExtensionStorage
    private let load: (RateSource) async throws -> RateTable
    private let now: () -> Date
    private var tables: [RateSource: RateTable] = [:]
    private var inFlight: [RateSource: Task<Void, Never>] = [:]
    private var retryAfter: [RateSource: Date] = [:]
    private var hourlyFailures = 0
    private var hourlyBlocked = false

    init(storage: ExtensionStorage, now: @escaping () -> Date = { .now },
         load: @escaping (RateSource) async throws -> RateTable = { try await $0.fetch() }) {
        self.storage = storage
        self.now = now
        self.load = load
        for source in RateSource.allCases {
            tables[source] = storage.value(RateTable.self, forKey: source.rawValue)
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
        if let table = tables[source], (-300..<source.interval).contains(date.timeIntervalSince(table.published)) { return }
        if let pending = inFlight[source] {
            await pending.value
            return
        }
        guard retry || date >= retryAfter[source, default: .distantPast] else { return }
        let task = Task {
            defer { inFlight[source] = nil }
            retryAfter[source] = now().addingTimeInterval(source == .hourly ? hourlyBackoff : 60)
            do {
                let table = try await load(source)
                guard table.source == source, table.published <= now().addingTimeInterval(300) else {
                    if source == .hourly { markHourlyFailure(blocked: false) }
                    return
                }
                if let old = tables[source], old.published <= now().addingTimeInterval(300), old.published > table.published { return }
                tables[source] = table
                storage.set(table, forKey: source.rawValue)
                if source == .hourly {
                    hourlyFailures = 0
                    hourlyBlocked = false
                    retryAfter[source] = now().addingTimeInterval(60)
                }
            } catch let failure as RateLoadFailure where failure == .blocked && source == .hourly {
                markHourlyFailure(blocked: true)
            } catch {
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
}
