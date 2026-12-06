import Foundation

enum RateTrend: Equatable {
    case series([RateSeriesPoint])
    /// The source that priced the card has no history the app can request.
    case noHistory
    /// History was read, but the pair has fewer than two recent observations.
    case notEnoughHistory
    /// The history request failed and nothing cached can be drawn.
    case unavailable
}

struct RateSeriesPoint: Equatable, Identifiable {
    let collectedAt: Date
    let rate: Decimal
    /// Archive gaps wider than one collection interval break the line instead of inventing a rate.
    let segment: Int
    /// A segment of one point has no line. The chart draws it as a dot.
    let isolated: Bool

    var id: Date { collectedAt }

    var rateDouble: Double { NSDecimalNumber(decimal: rate).doubleValue }
}

struct RateObservation: Codable, Equatable {
    let collectedAt: Date
    let table: RateTable
}

struct HistorySlot: Hashable {
    let day: String
    let hour: String

    var path: String { "history/\(day.replacingOccurrences(of: "-", with: "/"))/\(hour).json" }
    var hourKey: String { "\(day)T\(hour)" }

    static func indexPath(day: String) -> String {
        "history/\(day.replacingOccurrences(of: "-", with: "/"))/index.json"
    }
}

struct HistoryCatalog: Decodable {
    struct Day: Decodable { let date: String }
    let days: [Day]
    var dates: Set<String> { Set(days.map(\.date)) }
}

struct HistoryDayIndex: Decodable {
    let hours: [String]
}

/// UTC calendar helpers for the hourly archive, which is filed by UTC collection time.
enum UTCClock {
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }

    static func date(year: Int, month: Int, day: Int, hour: Int, minute: Int = 0, second: Int = 0) -> Date {
        let parts = DateComponents(timeZone: TimeZone(secondsFromGMT: 0), year: year, month: month, day: day,
                                    hour: hour, minute: minute, second: second)
        return calendar.date(from: parts) ?? .distantPast
    }

    static func startOfHour(_ date: Date) -> Date {
        let parts = calendar.dateComponents([.year, .month, .day, .hour], from: date)
        return calendar.date(from: parts) ?? date
    }

    static func date(byAddingHours hours: Int, to date: Date) -> Date? {
        calendar.date(byAdding: .hour, value: hours, to: date)
    }

    static func dayString(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return "" }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    static func hourString(_ date: Date) -> String {
        String(format: "%02d", calendar.component(.hour, from: date))
    }

    static func hourKey(_ date: Date) -> String {
        "\(dayString(date))T\(hourString(date))"
    }
}

/// Recent cross rates from the hourly source's static archive.
///
/// ExchangeRate.fun publishes one USD snapshot per UTC hour under
/// `FreeExchangeRateStatic/history`. `collected_at` is the chart's time: the upstream
/// `timestamp` can stay the same across hours. The open daily feed has no history
/// endpoint, so a daily quote is reported as `noHistory` instead of an empty line.
enum RateHistory {
    static let lookback: TimeInterval = 24 * 3600
    static let successInterval: TimeInterval = 3600
    static let failureInterval: TimeInterval = 120
    /// After the headline moves, keep looking for the matching archive hour instead of waiting out the hour.
    static let catchUpWindow: TimeInterval = 20 * 60
    /// A snapshot collected around minute 7 is still the current hour until the next one lands.
    static let freshSnapshotAge: TimeInterval = 75 * 60
    /// One missed collection is about two hours. A shorter gap is still the same continuous run.
    static let segmentGap: TimeInterval = 90 * 60

    static func url(_ path: String) -> URL {
        URL(string: "https://raw.githubusercontent.com/haxqer/FreeExchangeRateStatic/main/\(path)")!
    }

    /// Hour files never change once archived. Indexes gain a new hour on each collection.
    static func fetch(_ url: URL) async throws -> Data {
        let immutable = url.lastPathComponent != "index.json"
        let policy: URLRequest.CachePolicy = immutable ? .returnCacheDataElseLoad : .reloadIgnoringLocalCacheData
        let request = URLRequest(url: url, cachePolicy: policy, timeoutInterval: 8)
        let (data, response) = try await HTTPTransport.data(for: request, operation: "currency.history.http")
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, looksLikeJSON(data) else {
            throw RateLoadFailure.unavailable
        }
        return data
    }

    static func snapshot(from data: Data) throws -> RateObservation {
        struct Envelope: Decodable { let collected_at: String? }
        let table = try RateSource.hourly.decode(data)
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        let collectedAt = envelope.collected_at.flatMap(parseDate) ?? table.published
        return RateObservation(collectedAt: collectedAt, table: table)
    }

    /// Cross rates in collection order. Hours that cannot price the pair are omitted,
    /// and a gap between the points that remain starts a new line segment.
    static func points(observations: [RateObservation], from: String, to: String) -> [RateSeriesPoint] {
        let ordered = observations.sorted {
            if $0.collectedAt != $1.collectedAt { return $0.collectedAt < $1.collectedAt }
            return $0.table.published < $1.table.published
        }
        var seen = Set<Date>()
        var points: [RateSeriesPoint] = []
        var segment = 0
        var previous: Date?
        for observation in ordered {
            guard seen.insert(observation.collectedAt).inserted,
                  let rate = observation.table.rate(from: from, to: to) else { continue }
            if let previous, observation.collectedAt.timeIntervalSince(previous) > segmentGap {
                segment += 1
            }
            points.append(RateSeriesPoint(collectedAt: observation.collectedAt, rate: rate, segment: segment, isolated: false))
            previous = observation.collectedAt
        }
        let counts = Dictionary(grouping: points, by: \.segment).mapValues(\.count)
        return points.map { point in
            RateSeriesPoint(
                collectedAt: point.collectedAt,
                rate: point.rate,
                segment: point.segment,
                isolated: counts[point.segment] == 1
            )
        }
    }

    /// The headline quote is a rate the card is already showing. Until the newest archived hour
    /// carries that same publication and price, the series ends on the headline so the line
    /// moves with it. The extra point is not an archive snapshot and must not be stored.
    static func includingHeadline(
        _ observations: [RateObservation],
        published: Date,
        rate: Decimal,
        from: String,
        to: String
    ) -> [RateObservation] {
        guard let newest = observations.max(by: { $0.collectedAt < $1.collectedAt }) else { return observations }
        let covered = newest.table.published >= published.addingTimeInterval(-5)
            && newest.table.rate(from: from, to: to) == rate
        guard !covered else { return observations }
        var rates = [from: Decimal(1), to: rate]
        if from == to { rates = [from: 1] }
        let headline = RateObservation(
            collectedAt: max(published, newest.collectedAt.addingTimeInterval(1)),
            table: RateTable(source: .hourly, published: published, rates: rates)
        )
        return observations + [headline]
    }

    static func yDomain(for points: [RateSeriesPoint]) -> ClosedRange<Double> {
        let values = points.map(\.rateDouble).filter(\.isFinite)
        guard let low = values.min(), let high = values.max() else { return 0...1 }
        let span = high - low
        let pad = span > 0 ? span * 0.12 : max(abs(high) * 0.002, 0.000_001)
        return (low - pad)...(high + pad)
    }

    static func xDomain(for points: [RateSeriesPoint]) -> ClosedRange<Date> {
        let times = points.map(\.collectedAt)
        guard let first = times.min(), let last = times.max() else {
            let now = Date()
            return now...now.addingTimeInterval(3600)
        }
        let pad = max(last.timeIntervalSince(first) * 0.02, 60)
        return first.addingTimeInterval(-pad)...last.addingTimeInterval(pad)
    }

    /// UTC days touched by the trailing 24 hours, oldest first. A window never needs more than two.
    static func days(coveringLookbackFrom now: Date) -> [String] {
        var days: [String] = []
        for instant in hours(coveringLookbackFrom: now) {
            let day = UTCClock.dayString(instant)
            if days.last != day { days.append(day) }
        }
        return days
    }

    /// Archived hours inside the trailing 24 hours. Hours the index does not list stay missing.
    static func slots(now: Date, hoursByDay: [String: [String]]) -> [HistorySlot] {
        hours(coveringLookbackFrom: now).compactMap { instant in
            let day = UTCClock.dayString(instant)
            let hour = UTCClock.hourString(instant)
            guard hoursByDay[day]?.contains(hour) == true else { return nil }
            return HistorySlot(day: day, hour: hour)
        }
    }

    private static func hours(coveringLookbackFrom now: Date) -> [Date] {
        let cutoff = now.addingTimeInterval(-lookback)
        var cursor = UTCClock.startOfHour(cutoff)
        let end = UTCClock.startOfHour(now)
        var hours: [Date] = []
        while cursor <= end, hours.count < 48 {
            hours.append(cursor)
            guard let next = UTCClock.date(byAddingHours: 1, to: cursor), next > cursor else { break }
            cursor = next
        }
        return hours
    }

    private static func parseDate(_ text: String) -> Date? {
        let parser = ISO8601DateFormatter()
        if let date = parser.date(from: text) { return date }
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return parser.date(from: text)
    }

    private static func looksLikeJSON(_ data: Data) -> Bool {
        guard let first = data.first(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0A && $0 != 0x0D }) else { return false }
        return first == UInt8(ascii: "{") || first == UInt8(ascii: "[")
    }
}
