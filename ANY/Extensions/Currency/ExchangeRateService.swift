import Foundation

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
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try decode(data)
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

    init(storage: ExtensionStorage, now: @escaping () -> Date = { .now },
         load: @escaping (RateSource) async throws -> RateTable = { try await $0.fetch() }) {
        self.storage = storage
        self.now = now
        self.load = load
        for source in RateSource.allCases {
            tables[source] = storage.value(RateTable.self, forKey: source.rawValue)
        }
    }

    private func cachedQuote(_ source: RateSource, from: String, to: String) -> ExchangeQuote? {
        guard let table = tables[source], let rate = table.rate(from: from, to: to) else { return nil }
        let age = now().timeIntervalSince(table.published)
        guard age >= -300, age < 7 * 86400 else { return nil }
        return ExchangeQuote(rate: rate, table: table, isStale: age >= source.interval)
    }

    func cachedQuote(from: String, to: String) -> ExchangeQuote? {
        if from == to { return ExchangeQuote(rate: 1, table: nil) }
        return RateSource.allCases.compactMap { cachedQuote($0, from: from, to: to) }
            .max { ($0.table?.published ?? .distantPast) < ($1.table?.published ?? .distantPast) }
    }

    func quote(from: String, to: String, retry: Bool = false) async -> ExchangeQuote? {
        if from == to { return ExchangeQuote(rate: 1, table: nil) }
        await refresh(.hourly, retry: retry)
        if let hourly = cachedQuote(.hourly, from: from, to: to), !hourly.isStale { return hourly }
        guard !Task.isCancelled else { return nil }
        await refresh(.daily, retry: retry)
        return cachedQuote(from: from, to: to)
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
            // Bound retries for outages and delayed publications, including repeated keystrokes.
            retryAfter[source] = now().addingTimeInterval(60)
            guard let table = try? await load(source), table.source == source,
                  table.published <= now().addingTimeInterval(300) else { return }
            if let old = tables[source], old.published <= now().addingTimeInterval(300), old.published > table.published { return }
            tables[source] = table
            storage.set(table, forKey: source.rawValue)
        }
        inFlight[source] = task
        await task.value
    }
}
