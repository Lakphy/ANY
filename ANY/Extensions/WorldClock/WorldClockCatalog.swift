import Foundation

nonisolated struct ClockPlace: Identifiable, Sendable {
    let id: String
    let name: String
    let detail: String
    let zone: TimeZone
    let searchNames: Set<String>

    /// Names that may produce a global instant card. Short aliases stay out of this set.
    let instantNames: Set<String>
    let countryCode: String
    let countryName: String
    let englishName: String
    let population: Int?
    let latitude: Double?
    let longitude: Double?
    let isCapital: Bool

    var geonamesID: String? {
        guard id.hasPrefix("city/") else { return nil }
        return String(id.dropFirst("city/".count))
    }

    init(
        id: String, name: String, detail: String, zone: TimeZone, searchNames: Set<String>, instantNames: Set<String>,
        countryCode: String = "", countryName: String = "", englishName: String = "",
        population: Int? = nil, latitude: Double? = nil, longitude: Double? = nil, isCapital: Bool = false
    ) {
        self.id = id
        self.name = name
        self.detail = detail
        self.zone = zone
        self.searchNames = searchNames
        self.instantNames = instantNames
        self.countryCode = countryCode
        self.countryName = countryName
        self.englishName = englishName
        self.population = population
        self.latitude = latitude
        self.longitude = longitude
        self.isCapital = isCapital
    }

    static func fixed(minutes: Int, name: String? = nil, code: String = "UTC") -> Self {
        let seconds = minutes * 60
        return Self(id: "offset/\(code)/\(minutes)", name: name ?? WorldClockOffset.label(seconds: seconds),
                    detail: name == nil ? "固定时差" : code, zone: TimeZone(secondsFromGMT: seconds)!,
                    searchNames: [], instantNames: [])
    }
}

nonisolated struct WorldClockCatalog: Sendable {
    // Loading city names and ICU exemplar names does not block the launcher's main actor.
    static let shared = Task.detached(priority: .userInitiated) { WorldClockCatalog() }

    let cities: [ClockPlace]
    private let zones: [ClockPlace]
    private let zonesByID: [String: ClockPlace]
    private let exactNames: [String: [ClockPlace]]
    /// Exact names eligible for a global instant card. Two- and three-letter aliases are omitted.
    private let instantNames: [String: [ClockPlace]]

    init() {
        let span = RuntimeLog.Span()
        let locale = Locale(identifier: "zh_Hans")
        let profiles = Self.loadProfiles()
        let contents: String
        if let url = Bundle.main.url(forResource: "world-clock-cities", withExtension: "tsv") {
            do {
                contents = try String(contentsOf: url, encoding: .utf8)
            } catch {
                RuntimeLog.record("catalog.read", .failed, component: "world-clock", error: error, tags: ["file": "cities"])
                contents = ""
            }
        } else {
            RuntimeLog.record("catalog.read", .failed, component: "world-clock", tags: ["file": "cities", "reason": "missing"])
            contents = ""
        }
        cities = contents.split(separator: "\n").compactMap { line in
            guard !line.hasPrefix("#") else { return nil }
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 6, let zone = TimeZone(identifier: fields[2]) else { return nil }
            let region = locale.localizedString(forRegionCode: fields[1]) ?? fields[1]
            let name = fields[3].isEmpty ? fields[5] : fields[3]
            let aliases = fields[4].split(separator: "|").map(String.init) + [fields[5], name]
            let keys = Set(aliases.map(Self.key))
            // IATA and other 2–3 letter aliases (git, san, los) are not city names.
            // Keep a short token only when it is the place's own name, or NYC.
            let proper = Set([name, fields[5]].map(Self.key))
            let instant = keys.filter { Self.includeInInstant($0, properNames: proper) }
            let profile = profiles[fields[0]]
            return ClockPlace(id: "city/\(fields[0])", name: name,
                              detail: name == fields[5] ? region : "\(region) · \(fields[5])",
                              zone: zone, searchNames: keys, instantNames: instant,
                              countryCode: fields[1], countryName: region, englishName: fields[5],
                              population: profile?.population, latitude: profile?.latitude,
                              longitude: profile?.longitude, isCapital: profile?.isCapital ?? false)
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
            let names: Set<String> = [Self.key(name), Self.key(city)]
            return ClockPlace(id: "zone/\(identifier)", name: name, detail: identifier, zone: zone,
                              searchNames: names, instantNames: names)
        }
        zonesByID = Dictionary(uniqueKeysWithValues: zones.map { ($0.zone.identifier.lowercased(), $0) })

        // Prefer the city record (with its country) when an exemplar names the same place.
        var index: [String: [ClockPlace]] = [:]
        var instantIndex: [String: [ClockPlace]] = [:]
        for city in cities {
            for name in city.searchNames { index[name, default: []].append(city) }
            for name in city.instantNames { instantIndex[name, default: []].append(city) }
        }
        for zone in zones {
            for name in zone.searchNames where index[name]?.contains(where: { $0.zone == zone.zone }) != true {
                index[name, default: []].append(zone)
                // "WET" or "Yap" is a short zone token, not a global clock query.
                if !Self.isShortCode(name) {
                    instantIndex[name, default: []].append(zone)
                }
            }
        }
        exactNames = index
        instantNames = instantIndex
        RuntimeLog.record("catalog.load", component: "world-clock", span: span,
                          metrics: ["cities": cities.count, "zones": zones.count])
    }

    /// Use offsets at the input instant so a city moves with its own daylight-saving rules.
    func regionsByOffset(at date: Date) -> [Int: [String]] {
        var byZone: [String: Int] = [:]
        var regions: [Int: [String]] = [:]
        for zone in zones {
            let offset = zone.zone.secondsFromGMT(for: date)
            byZone[zone.zone.identifier] = offset
            if regions[offset] == nil { regions[offset] = [] }
        }
        // These cities share one offset but users commonly look for each by name.
        let featured = ["Beijing", "Shanghai", "Singapore", "Tokyo", "London", "Paris", "New York City", "Los Angeles"]
        var shown: [Int: Set<String>] = [:]
        func add(_ city: ClockPlace) {
            guard let offset = byZone[city.zone.identifier], (regions[offset]?.count ?? 0) < 4,
                  shown[offset, default: []].insert(city.name).inserted else { return }
            regions[offset, default: []].append(city.name)
        }
        for name in featured {
            if let city = cities.first(where: { $0.englishName == name }) { add(city) }
        }
        for city in cities where city.isCapital { add(city) }
        for city in cities { add(city) }
        for zone in zones where regions[byZone[zone.zone.identifier] ?? 0]?.isEmpty == true {
            if !zone.zone.identifier.hasPrefix("Etc/") { add(zone) }
        }
        return regions
    }

    func matches(_ input: String, browsing: Bool, at date: Date = .now) -> [ClockPlace] {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return browsing ? zones : [] }
        // Bare hours, decimals, and clock times still parse, but only a UTC/GMT prefix
        // becomes a global card. The in-page browser keeps the unprefixed form.
        if let minutes = WorldClockOffset.minutes(in: query),
           browsing || WorldClockOffset.isPrefixedOffset(query) {
            let fixed = ClockPlace.fixed(minutes: minutes)
            return browsing ? [fixed] + zones.filter { $0.zone.secondsFromGMT(for: date) == minutes * 60 } : [fixed]
        }
        if query.contains("/") {
            if let exact = zonesByID[query.lowercased()] { return [exact] }
            // Also accept backwards-compatible IANA links such as US/Pacific.
            if let zone = TimeZone(identifier: query) {
                return [ClockPlace(id: "zone/\(query)", name: query, detail: "IANA 时区", zone: zone, searchNames: [],
                                   instantNames: [])]
            }
            return browsing ? zones.filter { $0.zone.identifier.localizedCaseInsensitiveContains(query) } : []
        }

        let key = Self.key(query)
        let code = query.uppercased()
        let fixed = (WorldClockOffset.abbreviations[code] ?? []).map {
            ClockPlace.fixed(minutes: $0.minutes, name: $0.name, code: code)
        }
        let names = browsing ? exactNames : instantNames
        let exact = fixed + (names[key] ?? [])
        guard browsing else { return Array(exact.prefix(3)) }
        let ids = Set(exact.map(\.id))
        let partial = (cities + zones).filter { place in
            !ids.contains(place.id) && place.searchNames.contains { $0.hasPrefix(key) && $0 != key }
        }
        return exact + partial
    }

    /// Exact city-name hits for the root overview card. The catalog is ordered by population,
    /// so the first city is the one to show; `others` share that name.
    func cityMatches(named input: String) -> (best: ClockPlace, others: [ClockPlace])? {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !query.contains("/") else { return nil }
        if WorldClockOffset.isPrefixedOffset(query) || WorldClockOffset.abbreviations[query.uppercased()] != nil {
            return nil
        }
        var seen: Set<String> = []
        let hits = (instantNames[Self.key(query)] ?? []).filter { place in
            place.id.hasPrefix("city/") && seen.insert(place.id).inserted
        }
        guard let best = hits.first else { return nil }
        return (best, Array(hits.dropFirst()))
    }

    /// NYC is the documented city code. Other 2–3 letter aliases stay on the clock page only.
    private static let promotedInstantCodes: Set<String> = ["nyc"]

    private static func includeInInstant(_ key: String, properNames: Set<String>) -> Bool {
        if promotedInstantCodes.contains(key) { return true }
        if isShortCode(key) { return properNames.contains(key) }
        return true
    }

    private static func isShortCode(_ key: String) -> Bool {
        key.wholeMatch(of: /[a-z]{2,3}/) != nil
    }

    private static func loadProfiles() -> [String: CityProfile] {
        guard let url = Bundle.main.url(forResource: "city-profiles", withExtension: "tsv") else {
            RuntimeLog.record("catalog.read", .failed, component: "world-clock", tags: ["file": "profiles", "reason": "missing"])
            return [:]
        }
        let text: String
        do {
            text = try String(contentsOf: url, encoding: .utf8)
        } catch {
            RuntimeLog.record("catalog.read", .failed, component: "world-clock", error: error, tags: ["file": "profiles"])
            return [:]
        }
        var profiles: [String: CityProfile] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard !line.hasPrefix("#") else { continue }
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            // A capital GeoNames does not size still has coordinates. Population 0 is kept so the
            // card can omit the population line without dropping the capital flag or the weather fix.
            guard fields.count >= 5, let population = Int(fields[1]), population >= 0,
                  let latitude = Double(fields[2]), let longitude = Double(fields[3]) else { continue }
            profiles[fields[0]] = CityProfile(
                population: population, latitude: latitude, longitude: longitude, isCapital: fields[4] == "1"
            )
        }
        return profiles
    }

    private static func key(_ text: String) -> String {
        text.replacingOccurrences(of: "_", with: " ")
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}

nonisolated private struct CityProfile {
    var population: Int
    var latitude: Double
    var longitude: Double
    var isCapital: Bool
}
