import Foundation
import Testing
@testable import ANY

@MainActor
struct CityOverviewTests {
    @Test("Chinese and English names resolve to one city with time, place, population and a fact")
    func beijing() async throws {
        let catalog = await WorldClockCatalog.shared.value
        let chinese = try #require(catalog.cityMatches(named: " 北京 "))
        let english = try #require(catalog.cityMatches(named: "Beijing"))
        #expect(chinese.best.id == english.best.id)
        #expect(chinese.best.zone.identifier == "Asia/Shanghai")
        #expect(chinese.best.geonamesID == "1816670")
        #expect(chinese.others.isEmpty)

        let overview = CityOverview.make(best: chinese.best, others: [])
        #expect(overview.name == "北京")
        let country = try #require(Locale(identifier: "zh_Hans").localizedString(forRegionCode: "CN"))
        #expect(overview.identityLine == "Beijing · \(country) · 亚洲")
        #expect(overview.fact == "故宫")
        #expect(overview.populationText == "人口 1896万")
        #expect(overview.ambiguity == nil)
        #expect(near(overview.latitude, 39.9075))
        #expect(near(overview.longitude, 116.39723))

        let winter = try Date("2026-01-15T04:00:00Z", strategy: .iso8601)
        #expect(overview.offsetLabel(at: winter) == "UTC+08:00")
        let summary = overview.summary(at: winter, weather: CityWeather.make(temperature: 2.6, code: 3))
        for field in ["北京", "Beijing", country, "亚洲", "UTC+08:00", "阴 2.6°C", "故宫", "人口 1896万"] {
            #expect(summary.contains(field), "summary missing \(field)")
        }

        let nyc = try #require(catalog.cityMatches(named: "NYC"))
        let newYork = try #require(catalog.cityMatches(named: "New York"))
        #expect(nyc.best.id == newYork.best.id)
        let ny = CityOverview.make(best: newYork.best, others: [])
        let summer = try Date("2026-07-15T12:00:00Z", strategy: .iso8601)
        #expect(ny.offsetLabel(at: winter) == "UTC-05:00")
        #expect(ny.offsetLabel(at: summer) == "UTC-04:00")
        #expect(ny.fact == "自由女神像")
        #expect(ny.continent == "北美洲")
        #expect(ny.populationText == "人口 880万")
    }

    @Test("Ambiguous names keep the largest city and name the others")
    func ambiguousNames() async throws {
        let catalog = await WorldClockCatalog.shared.value
        let auckland = try #require(catalog.cityMatches(named: "奥克兰"))
        #expect(auckland.best.zone.identifier == "Pacific/Auckland")
        #expect(auckland.others.map(\.zone.identifier) == ["America/Los_Angeles"])
        let aucklandOverview = CityOverview.make(best: auckland.best, others: auckland.others)
        #expect(aucklandOverview.fact == "天空塔")
        #expect(aucklandOverview.ambiguity == "另有同名城市：Oakland（美国）")
        #expect(aucklandOverview.populationText == "人口 155万")

        let kingston = try #require(catalog.cityMatches(named: "金斯敦"))
        #expect(kingston.best.zone.identifier == "America/Jamaica")
        #expect(kingston.best.isCapital)
        #expect(Set(kingston.others.map(\.zone.identifier)) == ["America/St_Vincent", "Pacific/Norfolk"])
        let kingstonOverview = CityOverview.make(best: kingston.best, others: kingston.others)
        #expect(kingstonOverview.fact == "首都")
        #expect(kingstonOverview.populationText == "人口 93.8万")
        #expect(kingstonOverview.ambiguity?.contains("Kingstown（") == true)
        #expect(kingstonOverview.ambiguity?.contains("Kingston（") == true)

        let london = try #require(catalog.cityMatches(named: "London"))
        #expect(london.best.zone.identifier == "Europe/London")
        #expect(london.others.contains { $0.zone.identifier == "America/Toronto" })
        #expect(CityOverview.make(best: london.best, others: london.others).ambiguity?.contains("加拿大") == true)
    }

    @Test("The fact is a landmark, otherwise capital, otherwise the main language")
    func facts() async throws {
        let catalog = await WorldClockCatalog.shared.value
        let wellington = try #require(catalog.cityMatches(named: "惠灵顿")?.best)
        let capital = CityOverview.make(best: wellington, others: [])
        #expect(wellington.isCapital)
        #expect(capital.fact == "首都")
        #expect(capital.country == "新西兰")
        #expect(capital.continent == "大洋洲")

        let washington = try #require(catalog.cityMatches(named: "Washington")?.best)
        #expect(washington.zone.identifier == "America/New_York")
        #expect(CityOverview.make(best: washington, others: []).fact == "首都")

        let weifang = try #require(catalog.cityMatches(named: "潍坊")?.best)
        let plain = CityOverview.make(best: weifang, others: [])
        #expect(weifang.isCapital == false)
        #expect(plain.fact == "主要语言：汉语")
        #expect(plain.populationText == "人口 939万")

        #expect(CityFacts.populationText(880) == "人口 880")
        #expect(CityFacts.populationText(24_518) == "人口 2.5万")
        #expect(CityFacts.populationText(10_000) == "人口 1万")
        #expect(CityFacts.populationText(100_000_000) == "人口 1亿")
        #expect(CityFacts.populationText(120_000_000) == "人口 1.2亿")
        #expect(CityFacts.populationText(0) == nil)
        #expect(CityFacts.ambiguity([
            ("Oakland", "美国"), ("X", "甲"), ("Y", "乙"), ("Z", "丙"),
        ]) == "另有同名城市：Oakland（美国）、X（甲）、Y（乙）等 4 座")
    }

    @Test("Time queries and short codes are not city overviews")
    func notACityName() async throws {
        let catalog = await WorldClockCatalog.shared.value
        for query in ["tz 北京", "UTC+8", "UTC+05:45", "PST", "Asia/Shanghai", "san", "git", "8", "北京天气", ""] {
            #expect(catalog.cityMatches(named: query) == nil, "\(query) must not be a city overview")
        }
        #expect(catalog.cityMatches(named: "Fes")?.best.zone.identifier == "Africa/Casablanca")
    }

    @Test("Every catalog country has a continent and a language")
    func countryCoverage() async {
        let catalog = await WorldClockCatalog.shared.value
        let codes = Set(catalog.cities.map(\.countryCode))
        #expect(!codes.contains(""))
        #expect(codes.isSubset(of: CityFacts.countryCodes))
        #expect(catalog.cities.allSatisfy { $0.population != nil && $0.latitude != nil && $0.longitude != nil })
    }

    @Test("Capitals with population 0 keep coordinates, the capital flag, and a weather fix")
    func zeroPopulationCapitals() async throws {
        let catalog = await WorldClockCatalog.shared.value
        let plymouth = try #require(catalog.cities.first { $0.geonamesID == "3578069" })
        #expect(plymouth.name == "普利茅斯")
        #expect(plymouth.countryCode == "MS")
        #expect(plymouth.isCapital)
        #expect(plymouth.population == 0)
        #expect(near(plymouth.latitude, 16.70555))
        #expect(near(plymouth.longitude, -62.21292))
        let plymouthCard = CityOverview.make(best: plymouth, others: [])
        #expect(plymouthCard.fact == "首都")
        #expect(plymouthCard.populationText == nil)
        #expect(plymouthCard.continent == "北美洲")
        #expect(near(plymouthCard.latitude, 16.70555))

        let ngerulmud = try #require(catalog.cities.first { $0.geonamesID == "8063361" })
        #expect(ngerulmud.englishName == "Ngerulmud")
        #expect(ngerulmud.countryCode == "PW")
        #expect(ngerulmud.isCapital)
        #expect(ngerulmud.population == 0)
        #expect(near(ngerulmud.latitude, 7.50077))
        #expect(near(ngerulmud.longitude, 134.6238))
        let palau = CityOverview.make(best: ngerulmud, others: [])
        #expect(palau.fact == "首都")
        #expect(palau.populationText == nil)
        #expect(palau.continent == "大洋洲")
        #expect(near(palau.latitude, 7.50077))
        #expect(near(palau.longitude, 134.6238))
    }

    @Test("Continent and language come from the city")
    func cityLocale() async throws {
        let catalog = await WorldClockCatalog.shared.value

        let montreal = try #require(catalog.cityMatches(named: "蒙特利尔")?.best)
        let montrealCard = CityOverview.make(best: montreal, others: [])
        #expect(montrealCard.fact == "主要语言：法语")
        #expect(montrealCard.continent == "北美洲")
        #expect(CityFacts.language(latitude: 45.50884, longitude: -73.58781, countryCode: "CA") == "法语")

        for name in ["魁北克市", "拉瓦勒", "加蒂诺"] {
            let city = try #require(catalog.cityMatches(named: name)?.best)
            #expect(CityOverview.make(best: city, others: []).fact == "主要语言：法语", "\(name) speaks French")
        }
        let calgary = try #require(catalog.cityMatches(named: "卡尔加里")?.best)
        #expect(CityOverview.make(best: calgary, others: []).fact == "主要语言：英语")
        let ottawa = try #require(catalog.cityMatches(named: "渥太华")?.best)
        #expect(ottawa.isCapital)
        #expect(CityOverview.make(best: ottawa, others: []).fact == "首都")
        #expect(CityOverview.make(best: ottawa, others: []).continent == "北美洲")

        let vladivostok = try #require(catalog.cityMatches(named: "海参崴")?.best)
        #expect(vladivostok.zone.identifier == "Asia/Vladivostok")
        let vladivostokCard = CityOverview.make(best: vladivostok, others: [])
        #expect(vladivostokCard.continent == "亚洲")
        #expect(vladivostokCard.identityLine == "Vladivostok · 俄罗斯 · 亚洲")
        #expect(vladivostokCard.fact == "主要语言：俄语")

        for name in ["新西伯利亚", "伊尔库茨克", "伯力", "叶卡捷琳堡"] {
            let city = try #require(catalog.cityMatches(named: name)?.best)
            #expect(CityOverview.make(best: city, others: []).continent == "亚洲", "\(name) is in Asia")
        }
        let moscow = try #require(catalog.cityMatches(named: "莫斯科")?.best)
        #expect(CityOverview.make(best: moscow, others: []).continent == "欧洲")
        // Perm is on Asia/Yekaterinburg, west of 60°E, and the card keeps it in Europe.
        let perm = try #require(catalog.cityMatches(named: "彼尔姆")?.best)
        #expect(perm.zone.identifier == "Asia/Yekaterinburg")
        #expect((perm.longitude ?? 0) < 60)
        #expect(CityOverview.make(best: perm, others: []).continent == "欧洲")

        let russians = catalog.cities.filter { $0.countryCode == "RU" }
        let eastOfTheUrals = russians.filter { ($0.longitude ?? 0) > 60 }
        #expect(eastOfTheUrals.count == 19)
        #expect(eastOfTheUrals.allSatisfy { CityOverview.make(best: $0, others: []).continent == "亚洲" })
        let westOfTheUrals = russians.filter { ($0.longitude ?? 0) <= 60 }
        #expect(westOfTheUrals.allSatisfy { CityOverview.make(best: $0, others: []).continent == "欧洲" })

        let istanbul = try #require(catalog.cityMatches(named: "伊斯坦布尔")?.best)
        #expect(istanbul.zone.identifier == "Europe/Istanbul")
        #expect(CityOverview.make(best: istanbul, others: []).continent == "欧洲")
        let ankara = try #require(catalog.cityMatches(named: "安卡拉")?.best)
        #expect(ankara.isCapital)
        #expect(CityOverview.make(best: ankara, others: []).continent == "亚洲")
        let izmir = try #require(catalog.cityMatches(named: "伊兹密尔")?.best)
        #expect(CityOverview.make(best: izmir, others: []).continent == "亚洲")
    }

    @Test("Open-Meteo fixtures decode the current reading and reject a body without it")
    func weatherFixtures() throws {
        let current = try CityWeather.decode(fixture("open-meteo-current.json"))
        let reading = try #require(current)
        #expect(reading.temperature == 2.6)
        #expect(reading.code == 3)
        #expect(reading.condition == "阴")
        #expect(reading.temperatureText == "2.6°C")
        #expect(reading.symbol == "cloud")
        #expect(CityWeather.decode(try fixture("open-meteo-missing.json")) == nil)
        #expect(CityWeather.make(temperature: 18, code: 0).temperatureText == "18°C")
        #expect(CityWeather.make(temperature: -2.6, code: 71) == CityWeather(
            temperature: -2.6, code: 71, condition: "小雪", temperatureText: "-2.6°C", symbol: "cloud.snow"
        ))
    }

    @Test("The client reads current temperature and weather code from Open-Meteo")
    func weatherClient() async throws {
        let payload = try fixture("open-meteo-current.json")
        let service = CityWeatherService { url in
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(url.host == "api.open-meteo.com")
            #expect(items.contains(URLQueryItem(name: "current", value: "temperature_2m,weather_code")))
            #expect(items.contains(URLQueryItem(name: "latitude", value: "39.9075")))
            #expect(items.contains(URLQueryItem(name: "longitude", value: "116.39723")))
            return CityWeatherHTTP(status: 200, data: payload)
        }
        let reading = try #require(await service.current(id: "1816670", latitude: 39.9075, longitude: 116.39723))
        #expect(reading.condition == "阴")
        #expect(reading.temperatureText == "2.6°C")
        #expect(service.cached(id: "1816670") == reading)

        let unavailable = CityWeatherService { _ in CityWeatherHTTP(status: 503, data: Data()) }
        #expect(await unavailable.current(id: "x", latitude: 1, longitude: 2) == nil)
        let offline = CityWeatherService { _ in throw URLError(.notConnectedToInternet) }
        #expect(await offline.current(id: "x", latitude: 1, longitude: 2) == nil)
    }

    @Test("Root search shows one city card and leaves tz and offsets on the world clock")
    func rootSearch() async throws {
        let (engine, registry, host) = try activated("world-clock", "city")
        #expect(registry.services.capabilities.instantProviders.contains { $0.qualifiedID == CityExtension.overviewProviderID })

        let beijing = try await cards(engine, query: "北京")
        #expect(beijing.map(\.id) == ["city/overview/1816670"])
        #expect(try await cards(engine, query: " Beijing ").map(\.id) == ["city/overview/1816670"])

        let auckland = try await cards(engine, query: "奥克兰")
        #expect(auckland.map(\.id) == ["city/overview/2193733"])

        let offset = try await cards(engine, query: "UTC+05:45")
        #expect(offset.count == 1)
        #expect(offset[0].id.hasPrefix("world-clock/offset/"))
        let zone = try await cards(engine, query: "Asia/Shanghai")
        #expect(zone.count == 1)
        #expect(zone[0].id.hasPrefix("world-clock/zone/"))
        #expect(try await cards(engine, query: "PST").allSatisfy { $0.id.hasPrefix("world-clock/") && !$0.id.contains("overview") })
        #expect(try await cards(engine, query: "san").isEmpty)
        #expect(try await cards(engine, query: "北京天气").isEmpty)

        let tzItems = await engine.sections(for: SearchQuery(raw: "tz 北京")).flatMap(\.items)
        #expect(!tzItems.contains { $0.id.hasPrefix("city/") })
        let command = try #require(tzItems.first { $0.id == "world-clock/open#arg" })
        let outcome = await command.actions[0].handler(ActionContext(query: "tz 北京", host: host))
        guard case .push(.list(let source)) = outcome else {
            Issue.record("tz 北京 should open the world clock")
            return
        }
        #expect(source.initialQuery == "北京")
        let selected = try #require(await source.sections(for: SearchQuery(raw: "北京")).first?.items.first)
        #expect(source.showsDetail && source.detail(for: selected) != nil)
        #expect(selected.id.hasPrefix("city/"))

        registry.setEnabled(false, for: "city")
        let clockAgain = try await cards(engine, query: "北京")
        #expect(clockAgain.map(\.id) == ["world-clock/city/1816670"])

        registry.setEnabled(true, for: "city")
        registry.setEnabled(false, for: "world-clock")
        #expect(try await cards(engine, query: "北京").map(\.id) == ["city/overview/1816670"])
        #expect(try await cards(engine, query: "UTC+8").isEmpty)
    }

    private func near(_ value: Double?, _ expected: Double) -> Bool {
        guard let value else { return false }
        return abs(value - expected) < 0.000001
    }

    private func fixture(_ name: String) throws -> Data {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
            .appendingPathComponent(name)
        return try Data(contentsOf: url)
    }

    private func activated(_ ids: String...) throws -> (SearchEngine, ExtensionRegistry, SpyExtensionHost) {
        let services = makeIsolatedServices()
        let host = SpyExtensionHost()
        let registry = ExtensionRegistry(services: services)
        let extensions = BuiltinExtensions.all(services: services)
        for id in ids {
            let ext = try #require(extensions.first { $0.manifest.id == id })
            registry.register(ext)
        }
        registry.activateEnabled(host: host)
        let engine = SearchEngine(
            capabilities: services.capabilities, commands: services.commands,
            usage: UsageStore(defaults: services.defaults)
        )
        return (engine, registry, host)
    }

    private func cards(_ engine: SearchEngine, query: String) async throws -> [ResultItem] {
        await engine.sections(for: SearchQuery(raw: query)).flatMap(\.items).filter { $0.card != nil }
    }
}
