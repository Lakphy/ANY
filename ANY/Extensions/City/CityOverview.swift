import Foundation

/// The fields shown on the root city card, derived from the world-clock catalog.
nonisolated struct CityOverview: Equatable, Sendable {
    var geonamesID: String
    var name: String
    var englishName: String
    var country: String
    var continent: String
    var populationText: String?
    var fact: String?
    var ambiguity: String?
    var zone: TimeZone
    var latitude: Double?
    var longitude: Double?

    var identityLine: String {
        var parts: [String] = []
        if !englishName.isEmpty, englishName != name { parts.append(englishName) }
        if !country.isEmpty { parts.append(country) }
        if !continent.isEmpty { parts.append(continent) }
        return parts.joined(separator: " · ")
    }

    var detailLine: String {
        [fact, populationText].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    func offsetLabel(at date: Date) -> String {
        WorldClockOffset.label(seconds: zone.secondsFromGMT(for: date))
    }

    func summary(at date: Date, weather: CityWeather?) -> String {
        var parts = [name]
        if !identityLine.isEmpty { parts.append(identityLine) }
        parts.append(date.formatted(Date.FormatStyle(timeZone: zone).year().month().day().hour().minute()))
        parts.append(offsetLabel(at: date))
        if let weather {
            let conditions = [weather.condition, weather.temperatureText].filter { !$0.isEmpty }.joined(separator: " ")
            if !conditions.isEmpty { parts.append(conditions) }
        }
        if let fact, !fact.isEmpty { parts.append(fact) }
        if let populationText { parts.append(populationText) }
        if let ambiguity { parts.append(ambiguity) }
        return parts.joined(separator: " · ")
    }

    static func make(best: ClockPlace, others: [ClockPlace]) -> Self {
        let id = best.geonamesID ?? best.id
        return Self(
            geonamesID: id,
            name: best.name,
            englishName: best.englishName,
            country: best.countryName,
            continent: CityFacts.continent(
                latitude: best.latitude, longitude: best.longitude, countryCode: best.countryCode
            ) ?? "",
            populationText: best.population.flatMap(CityFacts.populationText),
            fact: CityFacts.fact(
                id: id, isCapital: best.isCapital,
                language: CityFacts.language(
                    latitude: best.latitude, longitude: best.longitude, countryCode: best.countryCode
                )
            ),
            ambiguity: CityFacts.ambiguity(others.map { ($0.englishName, $0.countryName) }),
            zone: best.zone,
            latitude: best.latitude,
            longitude: best.longitude
        )
    }
}
