import Foundation

nonisolated struct ClockPlace: Identifiable, Sendable {
    let id: String
    let name: String
    let detail: String
    let zone: TimeZone
    let searchNames: Set<String>

    static func fixed(minutes: Int, name: String? = nil, code: String = "UTC") -> Self {
        let seconds = minutes * 60
        return Self(id: "offset/\(code)/\(minutes)", name: name ?? WorldClockOffset.label(seconds: seconds),
                    detail: name == nil ? "固定时差" : code, zone: TimeZone(secondsFromGMT: seconds)!, searchNames: [])
    }
}

nonisolated struct WorldClockCatalog: Sendable {
    // Loading city names and ICU exemplar names does not block the launcher's main actor.
    static let shared = Task.detached(priority: .userInitiated) { WorldClockCatalog() }

    let cities: [ClockPlace]
    private let zones: [ClockPlace]
    private let zonesByID: [String: ClockPlace]
    private let exactNames: [String: [ClockPlace]]

    init() {
        let locale = Locale(identifier: "zh_Hans")
        let contents = Bundle.main.url(forResource: "world-clock-cities", withExtension: "tsv")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        cities = contents.split(separator: "\n").compactMap { line in
            guard !line.hasPrefix("#") else { return nil }
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 6, let zone = TimeZone(identifier: fields[2]) else { return nil }
            let region = locale.localizedString(forRegionCode: fields[1]) ?? fields[1]
            let name = fields[3].isEmpty ? fields[5] : fields[3]
            let aliases = fields[4].split(separator: "|").map(String.init) + [fields[5], name]
            return ClockPlace(id: "city/\(fields[0])", name: name,
                              detail: name == fields[5] ? region : "\(region) · \(fields[5])",
                              zone: zone, searchNames: Set(aliases.map(Self.key)))
        }

        // Foundation and GeoNames may use different, equally valid IANA identifiers.
        let identifiers = Set(TimeZone.knownTimeZoneIdentifiers).union(cities.map(\.zone.identifier))
        let exemplar = DateFormatter()
        exemplar.locale = locale
        exemplar.dateFormat = "VVV"
        zones = identifiers.sorted().compactMap { identifier in
            guard let zone = TimeZone(identifier: identifier) else { return nil }
            exemplar.timeZone = zone
            let name = exemplar.string(from: .now)
            let city = identifier.split(separator: "/").last.map(String.init) ?? identifier
            return ClockPlace(id: "zone/\(identifier)", name: name, detail: identifier, zone: zone,
                              searchNames: [Self.key(name), Self.key(city)])
        }
        zonesByID = Dictionary(uniqueKeysWithValues: zones.map { ($0.zone.identifier.lowercased(), $0) })

        // Prefer the city record (with its country) when an exemplar names the same place.
        var index: [String: [ClockPlace]] = [:]
        for city in cities {
            for name in city.searchNames { index[name, default: []].append(city) }
        }
        for zone in zones {
            for name in zone.searchNames where index[name]?.contains(where: { $0.zone == zone.zone }) != true {
                index[name, default: []].append(zone)
            }
        }
        exactNames = index
    }

    func matches(_ input: String, browsing: Bool, at date: Date = .now) -> [ClockPlace] {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return browsing ? zones : [] }
        if let minutes = WorldClockOffset.minutes(in: query) {
            let fixed = ClockPlace.fixed(minutes: minutes)
            return browsing ? [fixed] + zones.filter { $0.zone.secondsFromGMT(for: date) == minutes * 60 } : [fixed]
        }
        if query.contains("/") {
            if let exact = zonesByID[query.lowercased()] { return [exact] }
            // Also accept backwards-compatible IANA links such as US/Pacific.
            if let zone = TimeZone(identifier: query) {
                return [ClockPlace(id: "zone/\(query)", name: query, detail: "IANA 时区", zone: zone, searchNames: [])]
            }
            return browsing ? zones.filter { $0.zone.identifier.localizedCaseInsensitiveContains(query) } : []
        }

        let key = Self.key(query)
        let code = query.uppercased()
        let fixed = (WorldClockOffset.abbreviations[code] ?? []).map {
            ClockPlace.fixed(minutes: $0.minutes, name: $0.name, code: code)
        }
        let exact = fixed + (exactNames[key] ?? [])
        guard browsing else { return Array(exact.prefix(3)) }
        let ids = Set(exact.map(\.id))
        let partial = (cities + zones).filter { place in
            !ids.contains(place.id) && place.searchNames.contains { $0.hasPrefix(key) && $0 != key }
        }
        return exact + partial
    }

    private static func key(_ text: String) -> String {
        text.replacingOccurrences(of: "_", with: " ")
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}
