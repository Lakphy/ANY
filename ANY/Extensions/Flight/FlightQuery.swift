import Foundation

struct FlightDay: Hashable {
    let year: Int
    let month: Int
    let day: Int

    var label: String { "\(year)年\(month)月\(day)日" }
}

struct FlightQuery: Hashable {
    /// IATA designator, uppercased, such as `BA` or `6E`.
    let airline: String
    /// Flight number as typed, including a leading zero and an optional letter.
    let number: String
    /// Set only when the query names a day. The free sources have no dated flights.
    let day: FlightDay?

    var code: String { airline + number }

    /// ICAO callsign candidates. Schedules are often filed without the leading zeros
    /// a passenger types, so `AY068` looks up `FIN68` and then `FIN068`.
    func callsigns(icao: String) -> [String] {
        let digits = number.prefix(while: \.isNumber)
        let suffix = number.drop(while: \.isNumber)
        let stripped = String(Int(digits) ?? 0) + suffix
        var result = [icao + stripped]
        let typed = icao + digits + suffix
        if typed != result[0] { result.append(typed) }
        return result
    }

    static func parse(_ text: String, now: Date = .now, calendar: Calendar = .current) -> Self? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 80 else { return nil }
        let query = trimmed
            .lowercased(with: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        let explicit = query.hasPrefix("flight ") || query.hasPrefix("航班")
        let body: String
        if query.hasPrefix("flight ") {
            body = String(query.dropFirst("flight ".count))
        } else if query.hasPrefix("航班") {
            body = String(query.dropFirst("航班".count)).trimmingCharacters(in: .whitespaces)
        } else {
            body = query
        }
        guard !body.isEmpty else { return nil }
        let tokens = body.split(separator: " ").map(String.init)
        guard let flight = consume(tokens, explicit: explicit) else { return nil }
        if !explicit {
            guard !isAircraftType(tokens[0]) else { return nil }
            guard AirlineCodes.airline(for: flight.airline) != nil else { return nil }
        }
        switch parseDay(flight.dateTokens.joined(separator: " "), now: now, calendar: calendar) {
        case .none:
            return Self(airline: flight.airline, number: flight.number, day: nil)
        case .day(let day):
            return Self(airline: flight.airline, number: flight.number, day: day)
        case .invalid:
            return nil
        }
    }

    private static func consume(_ tokens: [String], explicit: Bool) -> (airline: String, number: String, dateTokens: [String])? {
        guard let first = tokens.first else { return nil }
        let minimumDigits = explicit ? 1 : 2
        if let compact = compactFlight(first, minimumDigits: minimumDigits) {
            return (compact.airline, compact.number, Array(tokens.dropFirst()))
        }
        guard explicit, tokens.count >= 2, let airline = designator(tokens[0]),
              let number = flightNumber(tokens[1], minimumDigits: 1) else { return nil }
        return (airline, number, Array(tokens.dropFirst(2)))
    }

    private static func compactFlight(_ token: String, minimumDigits: Int) -> (airline: String, number: String)? {
        guard token.count >= 2 + minimumDigits, let airline = designator(String(token.prefix(2))),
              let number = flightNumber(String(token.dropFirst(2)), minimumDigits: minimumDigits) else { return nil }
        return (airline, number)
    }

    private static func designator(_ token: String) -> String? {
        guard token.count == 2, token.contains(where: \.isLetter),
              token.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        return token.uppercased()
    }

    private static func flightNumber(_ token: String, minimumDigits: Int) -> String? {
        guard token.wholeMatch(of: /^[0-9]{1,4}[a-z]?$/) != nil else { return nil }
        let digits = token.prefix(while: \.isNumber).count
        guard digits >= minimumDigits else { return nil }
        return token.uppercased()
    }

    /// Bare `a380` and `b777` are aircraft types. A `flight` prefix still looks them up.
    private static func isAircraftType(_ token: String) -> Bool {
        token.wholeMatch(of: /^[ab][0-9]{3}[a-z]?$/) != nil
    }

    private enum DayParse {
        case none
        case day(FlightDay)
        case invalid
    }

    private static func parseDay(_ text: String, now: Date, calendar: Calendar) -> DayParse {
        if text.isEmpty { return .none }
        let start = calendar.startOfDay(for: now)
        if let offset = ["today": 0, "今天": 0, "tomorrow": 1, "明天": 1, "yesterday": -1, "昨天": -1][text] {
            guard let date = calendar.date(byAdding: .day, value: offset, to: start) else { return .invalid }
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            guard let year = parts.year, let month = parts.month, let day = parts.day else { return .invalid }
            return .day(FlightDay(year: year, month: month, day: day))
        }
        if let match = text.wholeMatch(of: /^([0-9]{4})年([0-9]{1,2})月([0-9]{1,2})日$/) {
            return day(Int(match.1), Int(match.2), Int(match.3), calendar: calendar)
        }
        if let match = text.wholeMatch(of: /^([0-9]{4})-([0-9]{2})-([0-9]{2})$/) {
            return day(Int(match.1), Int(match.2), Int(match.3), calendar: calendar)
        }
        if let match = text.wholeMatch(of: /^([0-9]{1,2})月([0-9]{1,2})日$/) {
            return day(nil, Int(match.1), Int(match.2), now: now, calendar: calendar)
        }
        let dated = text.hasPrefix("on ") ? String(text.dropFirst(3)) : text
        if let match = dated.wholeMatch(of: /^([0-9]{1,2}) ([a-z]+) ([0-9]{4})$/) {
            return day(Int(match.3), monthNumber(String(match.2)), Int(match.1), calendar: calendar)
        }
        if let match = dated.wholeMatch(of: /^([0-9]{1,2}) ([a-z]+)$/) {
            return day(nil, monthNumber(String(match.2)), Int(match.1), now: now, calendar: calendar)
        }
        return .invalid
    }

    private static func day(_ year: Int?, _ month: Int?, _ day: Int?, now: Date? = nil, calendar: Calendar) -> DayParse {
        guard let month, let day else { return .invalid }
        let resolvedYear: Int
        if let year {
            resolvedYear = year
        } else if let now {
            let today = calendar.dateComponents([.year, .month, .day], from: now)
            guard let currentYear = today.year, let currentMonth = today.month, let currentDay = today.day else { return .invalid }
            resolvedYear = (month, day) < (currentMonth, currentDay) ? currentYear + 1 : currentYear
        } else {
            return .invalid
        }
        var parts = DateComponents()
        parts.year = resolvedYear
        parts.month = month
        parts.day = day
        guard let date = calendar.date(from: parts) else { return .invalid }
        let back = calendar.dateComponents([.year, .month, .day], from: date)
        guard back.year == resolvedYear, back.month == month, back.day == day else { return .invalid }
        return .day(FlightDay(year: resolvedYear, month: month, day: day))
    }

    private static func monthNumber(_ name: String) -> Int? {
        let months = [
            "jan": 1, "january": 1, "feb": 2, "february": 2, "mar": 3, "march": 3,
            "apr": 4, "april": 4, "may": 5, "jun": 6, "june": 6, "jul": 7, "july": 7,
            "aug": 8, "august": 8, "sep": 9, "sept": 9, "september": 9, "oct": 10, "october": 10,
            "nov": 11, "november": 11, "dec": 12, "december": 12,
        ]
        return months[name]
    }
}
