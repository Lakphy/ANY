import Foundation

struct WeatherQuery: Hashable {
    enum Place: Hashable {
        case here
        case named(String)
    }

    enum Focus: Hashable {
        case overview
        case temperature
        case feelsLike
        case high
        case low
        case humidity
        case wind
        case precipitation
        case snow
    }

    enum When: Hashable {
        case now
        case today
        case tomorrow
        /// 1...12, matching the forecast window Raycast documents for `weather in N hours`.
        case hoursAhead(Int)
    }

    struct Units: Hashable {
        var temperature: String?
        var wind: String?

        static func parse(token: String) -> Self? {
            switch token {
            case "celsius", "°c", "摄氏", "摄氏度":
                Self(temperature: "celsius")
            case "fahrenheit", "°f", "华氏", "华氏度":
                Self(temperature: "fahrenheit")
            case "km/h", "kmh", "公里/小时":
                Self(wind: "kmh")
            case "m/s":
                Self(wind: "ms")
            case "mph":
                Self(wind: "mph")
            case "kn", "knot", "knots", "节":
                Self(wind: "kn")
            default:
                nil
            }
        }
    }

    let place: Place
    let focus: Focus
    let when: When
    let units: Units

    /// Open-Meteo matches names of three or more letters as prefixes, and two letters only
    /// as a whole name, so the short place codes used in the Raycast examples never resolve.
    static let placeAliases = [
        "sf": "San Francisco", "sfo": "San Francisco",
        "nyc": "New York", "jfk": "New York",
        "ldn": "London", "lhr": "London",
        "la": "Los Angeles", "lax": "Los Angeles",
        "hk": "Hong Kong", "hkg": "Hong Kong",
    ]

    static func geocodeName(for place: String) -> String {
        placeAliases[place] ?? place
    }

    static func temperatureUnit(preference: String, locale: Locale, units: Units) -> String {
        if let requested = units.temperature { return requested }
        if preference == "celsius" || preference == "fahrenheit" { return preference }
        return locale.measurementSystem == .us ? "fahrenheit" : "celsius"
    }

    static func windUnit(locale: Locale, units: Units) -> String {
        if let requested = units.wind { return requested }
        return locale.measurementSystem == .us ? "mph" : "kmh"
    }

    static func parse(_ text: String) -> Self? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 80 else { return nil }
        let collapsed = trimmed
            .lowercased(with: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        let (query, units) = splitUnit(collapsed)
        switch chineseHours(query, units: units) {
        case .found(let parsed): return parsed
        case .reject: return nil
        case .miss: break
        }
        if let parsed = chineseWeather(query, units: units) { return parsed }
        switch englishHours(query, units: units) {
        case .found(let parsed): return parsed
        case .reject: return nil
        case .miss: break
        }
        if let parsed = englishWeather(query, units: units) { return parsed }
        if let parsed = englishFocus(query, units: units) { return parsed }
        if let parsed = chineseFocus(query, units: units) { return parsed }
        return nil
    }

    private enum Step {
        case miss
        case reject
        case found(WeatherQuery)
    }

    private static func splitUnit(_ query: String) -> (String, Units) {
        var parts = query.split(separator: " ").map(String.init)
        guard let last = parts.last, var units = Units.parse(token: last) else { return (query, Units()) }
        parts.removeLast()
        if parts.last == "in" { parts.removeLast() }
        // A second trailing unit, as in `temperature in paris in fahrenheit` after the wind
        // token was already removed. Queries in the manual only carry one.
        if let earlier = parts.last, let extra = Units.parse(token: earlier) {
            parts.removeLast()
            if parts.last == "in" { parts.removeLast() }
            units.temperature = units.temperature ?? extra.temperature
            units.wind = units.wind ?? extra.wind
        }
        return (parts.joined(separator: " "), units)
    }

    private static func hours(_ value: Int) -> When? {
        (1...12).contains(value) ? .hoursAhead(value) : nil
    }

    private static func chineseHours(_ query: String, units: Units) -> Step {
        guard let match = query.wholeMatch(of: /^([0-9]{1,2})个?小时后(.*?)的?天气$/) else { return .miss }
        guard let count = Int(match.1), let when = hours(count),
              let place = interpretPlace(String(match.2), emptyIsHere: true) else { return .reject }
        return .found(Self(place: place, focus: .overview, when: when, units: units))
    }

    private static func chineseWeather(_ query: String, units: Units) -> Self? {
        if query.hasPrefix("天气") {
            let tail = query.dropFirst("天气".count).trimmingCharacters(in: .whitespaces)
            let (when, placeText) = stripChineseDay(String(tail))
            // Bare 「天气」 is what the field contains while a longer query is being typed.
            // Location starts only for an explicit 「这里」.
            guard !placeText.isEmpty, let place = interpretPlace(placeText, emptyIsHere: false) else { return nil }
            return Self(place: place, focus: .overview, when: when, units: units)
        }
        let (when, rest) = stripChineseDay(query)
        guard rest.hasSuffix("天气") else { return nil }
        if rest.wholeMatch(of: /^(这里的|当地的|这里|当地|本地)的?天气$/) != nil {
            return Self(place: .here, focus: .overview, when: when, units: units)
        }
        guard let match = rest.wholeMatch(of: /^(.*?)的?天气$/) else { return nil }
        guard let place = interpretPlace(String(match.1), emptyIsHere: true) else { return nil }
        return Self(place: place, focus: .overview, when: when, units: units)
    }

    private static func englishHours(_ query: String, units: Units) -> Step {
        if let match = query.wholeMatch(of: /^weather in ([0-9]{1,2}) hours? in (.+)$/) {
            guard let count = Int(match.1), let when = hours(count),
                  let place = interpretPlace(String(match.2), emptyIsHere: false) else { return .reject }
            return .found(Self(place: place, focus: .overview, when: when, units: units))
        }
        if let match = query.wholeMatch(of: /^weather in ([0-9]{1,2}) hours?$/) {
            guard let count = Int(match.1), let when = hours(count) else { return .reject }
            return .found(Self(place: .here, focus: .overview, when: when, units: units))
        }
        if let match = query.wholeMatch(of: /^weather in (.+) in ([0-9]{1,2}) hours?$/) {
            guard let count = Int(match.2), let when = hours(count),
                  let place = interpretPlace(String(match.1), emptyIsHere: false) else { return .reject }
            return .found(Self(place: place, focus: .overview, when: when, units: units))
        }
        return .miss
    }

    private static func englishWeather(_ query: String, units: Units) -> Self? {
        let forms: [(String, When, Bool)] = [
            ("weather today in ", .today, false),
            ("weather tomorrow in ", .tomorrow, false),
            ("weather now in ", .now, false),
            ("weather in ", .now, false),
            ("weather today", .today, true),
            ("weather tomorrow", .tomorrow, true),
            ("weather now", .now, true),
            ("weather here", .now, true),
        ]
        for (prefix, when, exact) in forms {
            if exact {
                guard query == prefix else { continue }
                return Self(place: .here, focus: .overview, when: when, units: units)
            }
            guard query.hasPrefix(prefix) else { continue }
            guard let place = interpretPlace(String(query.dropFirst(prefix.count)), emptyIsHere: false) else { return nil }
            return Self(place: place, focus: .overview, when: when, units: units)
        }
        return nil
    }

    private static func englishFocus(_ query: String, units: Units) -> Self? {
        let prefixes: [(String, Focus)] = [
            ("high temperature in ", .high),
            ("low temperature in ", .low),
            ("humidity in ", .humidity),
            ("temperature in ", .temperature),
            ("temp in ", .temperature),
            ("wind in ", .wind),
            ("precipitation in ", .precipitation),
            ("precip in ", .precipitation),
            ("rain in ", .precipitation),
            ("snow in ", .snow),
        ]
        for (prefix, focus) in prefixes {
            guard query.hasPrefix(prefix) else { continue }
            guard let place = interpretPlace(String(query.dropFirst(prefix.count)), emptyIsHere: false) else { return nil }
            return Self(place: place, focus: focus, when: .now, units: units)
        }
        let suffix = " feels like"
        guard query.hasSuffix(suffix) else { return nil }
        guard let place = interpretPlace(String(query.dropLast(suffix.count)), emptyIsHere: false) else { return nil }
        return Self(place: place, focus: .feelsLike, when: .now, units: units)
    }

    private static func chineseFocus(_ query: String, units: Units) -> Self? {
        let (when, rest) = stripChineseDay(query)
        let suffixes: [(String, Focus)] = [
            ("最高气温", .high), ("最低气温", .low), ("最高温度", .high), ("最低温度", .low),
            ("湿度", .humidity), ("体感", .feelsLike), ("风速", .wind), ("风力", .wind),
            ("降水", .precipitation), ("降雨", .precipitation), ("降雪", .snow),
            ("气温", .temperature), ("温度", .temperature),
        ]
        for (suffix, focus) in suffixes {
            guard rest.hasSuffix(suffix), rest.count > suffix.count else { continue }
            let head = String(rest.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            guard let place = interpretPlace(head, emptyIsHere: false) else { return nil }
            return Self(place: place, focus: focus, when: when, units: units)
        }
        return nil
    }

    private static func stripChineseDay(_ query: String) -> (When, String) {
        for (word, when) in [("今天", When.today), ("明天", .tomorrow), ("现在", .now)] {
            guard query.hasPrefix(word) else { continue }
            return (when, String(query.dropFirst(word.count)).trimmingCharacters(in: .whitespaces))
        }
        return (.now, query)
    }

    private static func interpretPlace(_ raw: String, emptyIsHere: Bool) -> Place? {
        let name = raw.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { return emptyIsHere ? .here : nil }
        if ["预报", "怎么样", "怎样", "如何", "好吗", "咋样"].contains(name) { return nil }
        if ["here", "这里", "当地", "本地"].contains(name) { return .here }
        guard (2...40).contains(name.count), name.contains(where: \.isLetter) else { return nil }
        let allowed = name.allSatisfy { character in
            character.isLetter || character.isNumber || character.isWhitespace || ".'-,".contains(character)
        }
        return allowed ? .named(name) : nil
    }
}
