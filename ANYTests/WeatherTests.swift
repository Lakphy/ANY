import Foundation
import Testing
@testable import ANY

@MainActor
struct WeatherTests {
    private let forecast = """
    {"timezone":"Europe/London","current_units":{"temperature_2m":"°C","wind_speed_10m":"km/h","precipitation":"mm"},"hourly_units":{"wind_speed_10m":"km/h","snowfall":"cm"},"current":{"time":"2026-12-01T12:00","temperature_2m":11.5,"relative_humidity_2m":94,"apparent_temperature":9,"weather_code":53,"wind_speed_10m":18.7,"wind_direction_10m":198,"precipitation":0.15},"hourly":{"time":["2026-12-01T12:00","2026-12-01T13:00","2026-12-01T14:00"],"temperature_2m":[11.5,12,12.2],"relative_humidity_2m":[94,90,88],"apparent_temperature":[9,9.4,9.6],"weather_code":[53,51,3],"wind_speed_10m":[18.7,17,16],"wind_direction_10m":[198,200,190],"precipitation":[0.15,0,0],"precipitation_probability":[40,10,0]},"daily":{"time":["2026-12-01","2026-12-02"],"weather_code":[61,63],"temperature_2m_max":[13.9,13.7],"temperature_2m_min":[10.6,9.4],"precipitation_sum":[5.7,22.7],"wind_speed_10m_max":[21.2,19.1]}}
    """
    private let geocode = """
    {"results":[{"name":"伦敦","latitude":51.5,"longitude":-0.13,"country":"英国"}]}
    """

    @Test func queriesMatchTheRaycastFormsTheSourceCanAnswer() {
        let london = WeatherQuery.parse("weather in London")
        #expect(london?.place == .named("london") && london?.focus == .overview && london?.when == .now)
        #expect(WeatherQuery.parse("weather here")?.place == .here)
        #expect(WeatherQuery.parse("weather today")?.when == .today)
        #expect(WeatherQuery.parse("weather now")?.when == .now)
        #expect(WeatherQuery.parse("weather") == nil)
        #expect(WeatherQuery.parse("weather in 4 hours")?.when == .hoursAhead(4))
        #expect(WeatherQuery.parse("weather in 4 hours")?.place == .here)
        let later = WeatherQuery.parse("weather in 4 hours in London")
        #expect(later?.when == .hoursAhead(4) && later?.place == .named("london"))
        let tomorrow = WeatherQuery.parse("weather tomorrow in sf")
        #expect(tomorrow?.when == .tomorrow && tomorrow?.place == .named("sf"))
        #expect(WeatherQuery.parse("high temperature in paris")?.focus == .high)
        #expect(WeatherQuery.parse("humidity in paris")?.focus == .humidity)
        let wind = WeatherQuery.parse("wind in paris in km/h")
        #expect(wind?.focus == .wind && wind?.units.wind == "kmh" && wind?.place == .named("paris"))
        let converted = WeatherQuery.parse("temperature in Paris in fahrenheit")
        #expect(converted?.focus == .temperature && converted?.units.temperature == "fahrenheit")
        #expect(WeatherQuery.parse("London feels like")?.focus == .feelsLike)
        #expect(WeatherQuery.parse("北京天气")?.place == .named("北京"))
        #expect(WeatherQuery.parse("天气") == nil)
        #expect(WeatherQuery.parse("明天北京天气")?.when == .tomorrow)
        #expect(WeatherQuery.parse("这里的天气")?.place == .here)
        let soon = WeatherQuery.parse("4小时后伦敦天气")
        #expect(soon?.when == .hoursAhead(4) && soon?.place == .named("伦敦"))
        #expect(WeatherQuery.parse("巴黎湿度")?.focus == .humidity)
        #expect(WeatherQuery.parse("巴黎最高气温")?.focus == .high)
        #expect(WeatherQuery.parse("伦敦体感")?.focus == .feelsLike)
        #expect(WeatherQuery.geocodeName(for: "sf") == "San Francisco")
        for text in ["weather in 13 hours", "13小时后天气", "今天天气真好", "天气预报", "天气怎么样", "safari", "2 + 2", "wind"] {
            #expect(WeatherQuery.parse(text) == nil)
        }
    }

    @Test func fixtureBuildsTheCardAndNamesMissingSnow() async throws {
        let service = scripted(forecast: forecast, geocode: geocode)
        let london = try #require(WeatherQuery.parse("weather in London"))
        let ready = await service.forecast(for: london, preference: "", locale: Locale(identifier: "zh_CN"))
        guard case .ready(let snapshot) = ready else {
            Issue.record("Expected a forecast card")
            return
        }
        #expect(snapshot.placeLine == "伦敦 · 英国")
        #expect(snapshot.showsGeonames)
        #expect(snapshot.headline == "11.5°C 中毛毛雨")
        #expect(snapshot.detail == "最高 13.9°C · 最低 10.6°C · 体感 9°C")
        #expect(snapshot.hourlyTitle == "今天")
        #expect(snapshot.hourly.map(\.label) == ["12:00", "13:00", "14:00"])
        #expect(snapshot.dailyTitle == "本周")
        #expect(snapshot.daily.map(\.label) == ["周二", "周三"])
        #expect(!snapshot.notes.contains { $0.contains("免费数据源没有") })
        #expect(snapshot.answerText == "伦敦 · 英国，11.5°C 中毛毛雨，最高 13.9°C · 最低 10.6°C · 体感 9°C")

        let snow = try #require(WeatherQuery.parse("snow in paris"))
        guard case .ready(let snowCard) = await service.forecast(for: snow, preference: "", locale: Locale(identifier: "zh_CN")) else {
            Issue.record("Expected a snow card")
            return
        }
        #expect(snowCard.headline == "降雪")
        #expect(snowCard.notes.contains("降雪：免费数据源没有这一项"))
    }

    @Test func locationGrantAfterDenialWorksWithTheSameServiceAndQuery() async throws {
        var granted = false
        let body = Data(forecast.utf8)
        let service = WeatherService { _ in
            WeatherHTTP(status: 200, data: body)
        } locate: {
            granted ? .success(WeatherFix(latitude: 51.5, longitude: -0.13, name: "伦敦")) : .failure(.denied)
        }
        let here = try #require(WeatherQuery.parse("weather here"))
        let locale = Locale(identifier: "zh_CN")
        let first = await service.forecast(for: here, preference: "", locale: locale)
        #expect(first == .locationFailed(.denied))
        granted = true
        guard case .ready(let snapshot) = await service.forecast(for: here, preference: "", locale: locale) else {
            Issue.record("A new grant must allow retry without recreating the weather service")
            return
        }
        #expect(snapshot.placeLine == "伦敦")
    }

    @Test("Moving a card to the launcher reuses its pending lookup, result and current retry")
    func cardRequestSurvivesExpansion() async throws {
        let request = CardRequest<Int, WeatherOutcome>()
        let popup = try #require(request.load(for: request.retry) { .locationFailed(.denied) })
        let expanded = request.load(for: request.retry) {
            Issue.record("The launcher must not start a duplicate request")
            return .unavailable
        }
        #expect(expanded == popup)
        await expanded?.value
        #expect(request.value == .locationFailed(.denied))
        #expect(!request.isLoading)

        request.copied = true
        let completed = request.load(for: request.retry) { .unavailable }
        #expect(completed == nil && request.copied)
        request.retry += 1
        let previous = try #require(request.load(for: request.retry) { .locationFailed(.timeout) })
        #expect(request.isLoading && request.value == nil && !request.copied)
        request.retry += 1
        let replacement = try #require(request.load(for: request.retry) { .unavailable })
        #expect(previous.isCancelled)
        await replacement.value
        #expect(request.value == .unavailable)
    }

    @Test func unitsAliasLocationAndFailuresStayOnTheFixture() async throws {
        let forecastBody = forecast
        let geocodeBody = geocode
        var urls: [URL] = []
        let service = WeatherService { url in
            urls.append(url)
            if url.host == "geocoding-api.open-meteo.com" {
                let name = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "name" }?.value
                if name == "missing" { return WeatherHTTP(status: 200, data: Data("{}".utf8)) }
                return WeatherHTTP(status: 200, data: Data(geocodeBody.utf8))
            }
            return WeatherHTTP(status: 200, data: Data(forecastBody.utf8))
        } locate: {
            .failure(.denied)
        }

        let wind = try #require(WeatherQuery.parse("wind in paris in mph"))
        guard case .ready(let windCard) = await service.forecast(for: wind, preference: "celsius", locale: Locale(identifier: "zh_CN")) else {
            Issue.record("Expected a wind card")
            return
        }
        #expect(windCard.headline == "南风 18.7 km/h")
        #expect(!windCard.notes.contains("风向：免费数据源没有这一项"))
        let forecastURL = try #require(urls.last)
        let items = URLComponents(url: forecastURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.contains(URLQueryItem(name: "wind_speed_unit", value: "mph")))
        #expect(items.contains(URLQueryItem(name: "temperature_unit", value: "celsius")))

        urls.removeAll()
        let sf = try #require(WeatherQuery.parse("weather tomorrow in sf"))
        guard case .ready(let tomorrow) = await service.forecast(for: sf, preference: "fahrenheit", locale: Locale(identifier: "zh_CN")) else {
            Issue.record("Expected tomorrow")
            return
        }
        #expect(tomorrow.headline == "明天 中雨")
        #expect(tomorrow.detail?.contains("13.7") == true)
        let geocodeURL = try #require(urls.first { $0.host == "geocoding-api.open-meteo.com" })
        let geocodeItems = URLComponents(url: geocodeURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(geocodeItems.contains(URLQueryItem(name: "name", value: "San Francisco")))
        let unitURL = try #require(urls.first { $0.host == "api.open-meteo.com" })
        let unitItems = URLComponents(url: unitURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(unitItems.contains(URLQueryItem(name: "temperature_unit", value: "fahrenheit")))

        let here = try #require(WeatherQuery.parse("weather here"))
        let denied = await service.forecast(for: here, preference: "", locale: Locale(identifier: "zh_CN"))
        #expect(denied == .locationFailed(.denied))
        #expect(WeatherLocationFailure.denied.message == "没有定位权限，无法查询这里的天气")
        #expect(WeatherLocationFailure.servicesOff.message == "定位服务未开启，无法查询这里的天气")
        #expect(WeatherLocationFailure.timeout.message == "定位超时，无法查询这里的天气")

        let missing = try #require(WeatherQuery.parse("weather in missing"))
        let notFound = await service.forecast(for: missing, preference: "", locale: Locale(identifier: "zh_CN"))
        #expect(notFound == .placeNotFound("missing"))
    }

    @Test func rootSearchShowsAWeatherCardWithoutCallingTheNetwork() async {
        let services = makeIsolatedServices()
        let host = SpyExtensionHost()
        let registry = ExtensionRegistry(services: services)
        registry.register(WeatherExtension(storage: services.storage(for: "weather")))
        registry.register(CalculatorExtension(storage: services.storage(for: "calculator")))
        registry.activateEnabled(host: host)
        let engine = SearchEngine(capabilities: services.capabilities, commands: services.commands,
                                  usage: UsageStore(defaults: services.defaults))
        let card = await engine.sections(for: SearchQuery(raw: "weather in London")).first?.items.first
        #expect(card?.id == "weather/forecast" && card?.card != nil && card?.isInteractive == true)
        #expect(await engine.sections(for: SearchQuery(raw: "北京天气")).first?.items.first?.id == "weather/forecast")
        for text in ["天气预报", "天气怎么样", "天气"] {
            #expect(await engine.sections(for: SearchQuery(raw: text)).first?.items.first?.id != "weather/forecast")
        }
        #expect(await engine.sections(for: SearchQuery(raw: "2 + 3")).first?.items.first?.id == "calculator/result")
        registry.setEnabled(false, for: "weather")
        #expect(await engine.sections(for: SearchQuery(raw: "weather in London")).first?.items.first?.id != "weather/forecast")
    }

    private func scripted(forecast: String, geocode: String) -> WeatherService {
        WeatherService { url in
            let body = url.host == "geocoding-api.open-meteo.com" ? geocode : forecast
            return WeatherHTTP(status: 200, data: Data(body.utf8))
        } locate: {
            .success(WeatherFix(latitude: 31.2, longitude: 121.5, name: "上海"))
        }
    }
}
