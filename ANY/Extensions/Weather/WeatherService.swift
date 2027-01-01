import CoreLocation
import Foundation

struct WeatherHTTP: Equatable {
    var status: Int
    var data: Data
}

nonisolated struct WeatherFix: Equatable, Sendable {
    var latitude: Double
    var longitude: Double
    var name: String?
}

nonisolated enum WeatherLocationFailure: String, Equatable, Error, Sendable {
    case denied
    case servicesOff
    case timeout
    case unavailable

    var message: String {
        switch self {
        case .denied: "没有定位权限，无法查询这里的天气"
        case .servicesOff: "定位服务未开启，无法查询这里的天气"
        case .timeout: "定位超时，无法查询这里的天气"
        case .unavailable: "无法取得当前位置"
        }
    }
}

enum WeatherOutcome: Equatable {
    case ready(WeatherSnapshot)
    case placeNotFound(String)
    case locationFailed(WeatherLocationFailure)
    case unavailable
}

struct WeatherColumn: Equatable, Identifiable {
    let id: String
    let label: String
    let value: String
    let detail: String
}

struct WeatherSnapshot: Equatable {
    var placeLine: String
    var headline: String
    var detail: String?
    var hourlyTitle: String
    var hourly: [WeatherColumn]
    var dailyTitle: String
    var daily: [WeatherColumn]
    var notes: [String]
    var answerText: String
    var showsGeonames: Bool

    static let openMeteo = URL(string: "https://open-meteo.com/")!
    static let geonames = URL(string: "https://www.geonames.org/")!
}

struct WeatherReport: Equatable {
    struct Slot: Equatable {
        var temperature: Double?
        var apparent: Double?
        var humidity: Double?
        var wind: Double?
        var direction: Double?
        var precipitation: Double?
        var probability: Double?
        var snowfall: Double?
        var code: Int?
        var low: Double?
    }

    struct Moment: Equatable {
        var time: String
        var slot: Slot
    }

    var temperatureUnit: String
    var windUnit: String
    var precipitationUnit: String
    var snowUnit: String
    var current: Slot
    var currentTime: String
    var hours: [Moment]
    var days: [Moment]

    static func decode(_ data: Data) -> Self? {
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data),
              let current = payload.current, let hourly = payload.hourly, let daily = payload.daily else { return nil }
        return Self(
            temperatureUnit: payload.currentUnits?.temperature ?? "°C",
            windUnit: payload.currentUnits?.wind ?? payload.hourlyUnits?.wind ?? "km/h",
            precipitationUnit: payload.currentUnits?.precipitation ?? "mm",
            snowUnit: payload.hourlyUnits?.snowfall ?? "cm",
            current: current.slot,
            currentTime: current.time,
            hours: hourly.moments,
            days: daily.moments
        )
    }
}

extension WeatherSnapshot {
    static func make(report: WeatherReport, query: WeatherQuery, placeLine: String, showsGeonames: Bool, unnamedHere: Bool) -> Self {
        var notes: [String] = []
        if unnamedHere { notes.append("地名：没有解析到当前位置的地名") }
        let dayIndex = query.when == .tomorrow ? 1 : 0
        let day = report.days.indices.contains(dayIndex) ? report.days[dayIndex] : nil
        if query.when == .tomorrow, day == nil { notes.append("明天：免费数据源没有返回这一天") }

        let hourIndex = hourIndex(report: report, query: query, day: day)
        let hour = hourIndex.flatMap { report.hours.indices.contains($0) ? report.hours[$0] : nil }
        if case .hoursAhead = query.when, hour == nil { notes.append("该小时：免费数据源没有返回这一时刻") }

        let headline = headline(report: report, query: query, day: day, hour: hour, notes: &notes)
        let detail = detailLine(report: report, query: query, day: day, hour: hour, notes: &notes)
        let hourlyStart = hourIndex ?? 0
        let hourly = report.hours.dropFirst(hourlyStart).prefix(8).enumerated().map { offset, moment in
            WeatherColumn(
                id: "h\(hourlyStart + offset)",
                label: String(moment.time.dropFirst(11).prefix(5)),
                value: columnValue(moment.slot, report: report, focus: query.focus),
                detail: WeatherText.condition(moment.slot.code) ?? ""
            )
        }
        let daily = report.days.prefix(7).enumerated().map { offset, moment in
            WeatherColumn(
                id: "d\(offset)",
                label: WeatherText.weekday(moment.time),
                value: columnValue(moment.slot, report: report, focus: query.focus == .low ? .low : query.focus),
                detail: WeatherText.condition(moment.slot.code) ?? ""
            )
        }
        let hourlyTitle = switch query.when {
        case .tomorrow: "明天"
        case .hoursAhead: "随后"
        case .now, .today: "今天"
        }
        let answer = [placeLine, headline, detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "，")
        return Self(
            placeLine: placeLine, headline: headline, detail: detail,
            hourlyTitle: hourlyTitle, hourly: Array(hourly), dailyTitle: "本周", daily: Array(daily),
            notes: notes, answerText: answer, showsGeonames: showsGeonames
        )
    }

    private static func hourIndex(report: WeatherReport, query: WeatherQuery, day: WeatherReport.Moment?) -> Int? {
        let currentKey = String(report.currentTime.prefix(13))
        let current = report.hours.firstIndex { $0.time.hasPrefix(currentKey) }
        switch query.when {
        case .hoursAhead(let count):
            guard let current else { return nil }
            return current + count
        case .tomorrow:
            guard let day else { return nil }
            return report.hours.firstIndex { $0.time.hasPrefix(day.time + "T08") }
                ?? report.hours.firstIndex { $0.time.hasPrefix(day.time) }
        case .now, .today:
            return current
        }
    }

    private static func headline(
        report: WeatherReport, query: WeatherQuery, day: WeatherReport.Moment?, hour: WeatherReport.Moment?, notes: inout [String]
    ) -> String {
        switch query.focus {
        case .overview, .temperature:
            if query.when == .tomorrow {
                return dayText("明天", day?.slot, report: report, notes: &notes)
            }
            if case .hoursAhead(let count) = query.when {
                guard let hour else { return "\(count)小时后" }
                return "\(count)小时后 " + reading(hour.slot, report: report, notes: &notes, temperatureGap: true)
            }
            return reading(query.focus == .temperature ? hour?.slot ?? report.current : report.current, report: report, notes: &notes, temperatureGap: true)
        case .feelsLike:
            let slot = hour?.slot ?? report.current
            guard let value = slot.apparent else {
                notes.append("体感温度：免费数据源没有这一项")
                return "体感"
            }
            return "体感 " + WeatherText.quantity(value, unit: report.temperatureUnit)
        case .high:
            guard let value = day?.slot.temperature else {
                notes.append("最高气温：免费数据源没有这一项")
                return "最高气温"
            }
            return "最高 " + WeatherText.quantity(value, unit: report.temperatureUnit)
        case .low:
            guard let value = day?.slot.low else {
                notes.append("最低气温：免费数据源没有这一项")
                return "最低气温"
            }
            return "最低 " + WeatherText.quantity(value, unit: report.temperatureUnit)
        case .humidity:
            let slot = hour?.slot ?? report.current
            guard let value = slot.humidity else {
                notes.append("湿度：免费数据源没有这一项")
                return "湿度"
            }
            return "湿度 " + WeatherText.quantity(value, unit: "%")
        case .wind:
            let slot = hour?.slot ?? report.current
            guard let value = slot.wind else {
                notes.append("风速：免费数据源没有这一项")
                return "风速"
            }
            if slot.direction == nil { notes.append("风向：免费数据源没有这一项") }
            let direction = slot.direction.map { WeatherText.compass($0) + "风 " } ?? ""
            return direction + WeatherText.quantity(value, unit: report.windUnit)
        case .precipitation:
            let slot = (query.when == .tomorrow ? day?.slot : nil) ?? hour?.slot ?? report.current
            guard let value = slot.precipitation else {
                notes.append("降水：免费数据源没有这一项")
                return "降水"
            }
            return "降水 " + WeatherText.quantity(value, unit: report.precipitationUnit)
        case .snow:
            let slot = (query.when == .tomorrow ? day?.slot : nil) ?? hour?.slot ?? report.current
            guard let value = slot.snowfall else {
                notes.append("降雪：免费数据源没有这一项")
                return "降雪"
            }
            return "降雪 " + WeatherText.quantity(value, unit: report.snowUnit)
        }
    }

    private static func reading(_ slot: WeatherReport.Slot, report: WeatherReport, notes: inout [String], temperatureGap: Bool) -> String {
        let condition = WeatherText.condition(slot.code)
        if slot.code == nil { notes.append("天气状况：免费数据源没有这一项") }
        guard let temperature = slot.temperature else {
            if temperatureGap { notes.append("气温：免费数据源没有这一项") }
            return condition ?? "天气"
        }
        let value = WeatherText.quantity(temperature, unit: report.temperatureUnit)
        return [value, condition].compactMap { $0 }.joined(separator: " ")
    }

    private static func dayText(_ prefix: String, _ slot: WeatherReport.Slot?, report: WeatherReport, notes: inout [String]) -> String {
        guard let slot else { return prefix }
        let condition = WeatherText.condition(slot.code)
        if slot.code == nil { notes.append("天气状况：免费数据源没有这一项") }
        return ([prefix, condition].compactMap { $0 }).joined(separator: " ")
    }

    private static func detailLine(
        report: WeatherReport, query: WeatherQuery, day: WeatherReport.Moment?, hour: WeatherReport.Moment?, notes: inout [String]
    ) -> String? {
        switch query.focus {
        case .overview, .temperature, .feelsLike:
            var parts: [String] = []
            if let high = day?.slot.temperature {
                parts.append("最高 " + WeatherText.quantity(high, unit: report.temperatureUnit))
            } else if query.focus == .overview {
                notes.append("最高气温：免费数据源没有这一项")
            }
            if let low = day?.slot.low {
                parts.append("最低 " + WeatherText.quantity(low, unit: report.temperatureUnit))
            } else if query.focus == .overview {
                notes.append("最低气温：免费数据源没有这一项")
            }
            let feels = (hour?.slot.apparent ?? report.current.apparent)
            if query.focus == .overview, query.when != .tomorrow, let feels {
                parts.append("体感 " + WeatherText.quantity(feels, unit: report.temperatureUnit))
            }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        case .precipitation:
            let probability = (query.when == .tomorrow ? day?.slot.probability : nil) ?? hour?.slot.probability ?? report.current.probability
            guard let probability else { return nil }
            return "概率 " + WeatherText.quantity(probability, unit: "%")
        case .high, .low, .humidity, .wind, .snow:
            return nil
        }
    }

    private static func columnValue(_ slot: WeatherReport.Slot, report: WeatherReport, focus: WeatherQuery.Focus) -> String {
        switch focus {
        case .humidity:
            return slot.humidity.map { WeatherText.quantity($0, unit: "%") } ?? "无"
        case .wind:
            return slot.wind.map { WeatherText.quantity($0, unit: report.windUnit) } ?? "无"
        case .precipitation:
            return slot.precipitation.map { WeatherText.quantity($0, unit: report.precipitationUnit) } ?? "无"
        case .snow:
            return slot.snowfall.map { WeatherText.quantity($0, unit: report.snowUnit) } ?? "无"
        case .feelsLike:
            return slot.apparent.map { WeatherText.quantity($0, unit: report.temperatureUnit) } ?? "无"
        case .low:
            return slot.low.map { WeatherText.quantity($0, unit: report.temperatureUnit) } ?? "无"
        case .overview, .temperature, .high:
            return slot.temperature.map { WeatherText.quantity($0, unit: report.temperatureUnit) } ?? "无"
        }
    }
}

enum WeatherText {
    static func quantity(_ value: Double, unit: String) -> String {
        let number = format(value)
        if unit.isEmpty { return number }
        if unit.hasPrefix("°") || unit == "%" { return number + unit }
        return number + " " + unit
    }

    static func format(_ value: Double) -> String {
        let tenths = Int((value * 10).rounded())
        let sign = tenths < 0 ? "-" : ""
        let absolute = abs(tenths)
        if absolute.isMultiple(of: 10) { return sign + String(absolute / 10) }
        return "\(sign)\(absolute / 10).\(absolute % 10)"
    }

    static func condition(_ code: Int?) -> String? {
        switch code {
        case 0: "晴"
        case 1: "大部晴朗"
        case 2: "局部多云"
        case 3: "阴"
        case 45: "雾"
        case 48: "雾凇"
        case 51: "小毛毛雨"
        case 53: "中毛毛雨"
        case 55: "大毛毛雨"
        case 56: "小冻毛毛雨"
        case 57: "大冻毛毛雨"
        case 61: "小雨"
        case 63: "中雨"
        case 65: "大雨"
        case 66: "小冻雨"
        case 67: "大冻雨"
        case 71: "小雪"
        case 73: "中雪"
        case 75: "大雪"
        case 77: "雪粒"
        case 80: "小阵雨"
        case 81: "中阵雨"
        case 82: "强阵雨"
        case 85: "小阵雪"
        case 86: "大阵雪"
        case 95: "雷暴"
        case 96: "雷暴伴小冰雹"
        case 97: "强雷暴"
        case 99: "雷暴伴大冰雹"
        case nil: nil
        default: "未知天气"
        }
    }

    static func compass(_ degrees: Double) -> String {
        let names = ["北", "东北", "东", "东南", "南", "西南", "西", "西北"]
        let circle = (degrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        return names[Int((circle / 45).rounded()) % 8]
    }

    static func weekday(_ date: String) -> String {
        let parts = date.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return date }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        guard let resolved = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return date }
        let weekday = calendar.component(.weekday, from: resolved)
        return ["", "周日", "周一", "周二", "周三", "周四", "周五", "周六"][weekday]
    }
}

final class WeatherService {
    private let load: @MainActor (URL) async throws -> WeatherHTTP
    private let locate: @MainActor () async -> Result<WeatherFix, WeatherLocationFailure>

    init(
        load: @escaping @MainActor (URL) async throws -> WeatherHTTP = WeatherService.live,
        locate: @escaping @MainActor () async -> Result<WeatherFix, WeatherLocationFailure> = { await DeviceWeatherLocator().locate() }
    ) {
        self.load = load
        self.locate = locate
    }

    func forecast(for query: WeatherQuery, preference: String, locale: Locale) async -> WeatherOutcome {
        let temperature = WeatherQuery.temperatureUnit(preference: preference, locale: locale, units: query.units)
        let wind = WeatherQuery.windUnit(locale: locale, units: query.units)
        let located: (WeatherFix, String, Bool, Bool)
        switch query.place {
        case .here:
            switch await locate() {
            case .failure(let failure):
                RuntimeLog.record("weather.location", .failed, component: failure.rawValue)
                return .locationFailed(failure)
            case .success(let fix):
                located = (fix, fix.name ?? "当前位置", false, fix.name == nil)
            }
        case .named(let name):
            let lookup = WeatherQuery.geocodeName(for: name)
            switch await geocode(lookup) {
            case .unavailable:
                RuntimeLog.record("weather.geocode", .failed, component: "weather",
                                  tags: ["placeKind": "named", "reason": "unavailable"])
                return .unavailable
            case .missing:
                RuntimeLog.record("weather.geocode", .failed, component: "weather",
                                  tags: ["placeKind": "named", "reason": "notFound"])
                return .placeNotFound(lookup)
            case .place(let place):
                let line = [place.name, place.country].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                located = (WeatherFix(latitude: place.latitude, longitude: place.longitude, name: place.name), line, true, false)
            }
        }
        guard let report = await forecastReport(fix: located.0, temperature: temperature, wind: wind) else {
            let placeKind: StaticString = query.place == .here ? "here" : "named"
            RuntimeLog.record("weather.forecast", .failed, component: "weather",
                              tags: ["placeKind": placeKind, "reason": "unavailable"])
            return .unavailable
        }
        guard !Task.isCancelled else { return .unavailable }
        return .ready(WeatherSnapshot.make(
            report: report, query: query, placeLine: located.1, showsGeonames: located.2, unnamedHere: located.3
        ))
    }

    private func geocode(_ name: String) async -> Geocode {
        guard let url = Self.geocodeURL(name: name) else { return .unavailable }
        guard let body = try? await load(url), body.status == 200 else { return .unavailable }
        guard let payload = try? JSONDecoder().decode(GeocodePayload.self, from: body.data) else {
            RuntimeLog.record("weather.geocode.decode", .failed)
            return .unavailable
        }
        guard let place = payload.results?.first else { return .missing }
        return .place(place)
    }

    private func forecastReport(fix: WeatherFix, temperature: String, wind: String) async -> WeatherReport? {
        guard let url = Self.forecastURL(latitude: fix.latitude, longitude: fix.longitude, temperature: temperature, wind: wind),
              let body = try? await load(url), body.status == 200 else { return nil }
        let report = WeatherReport.decode(body.data)
        if report == nil { RuntimeLog.record("weather.forecast.decode", .failed) }
        return report
    }

    static func geocodeURL(name: String) -> URL? {
        var components = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")
        components?.queryItems = [
            URLQueryItem(name: "name", value: name),
            URLQueryItem(name: "count", value: "5"),
            URLQueryItem(name: "language", value: "zh"),
        ]
        return components?.url
    }

    static func forecastURL(latitude: Double, longitude: Double, temperature: String, wind: String) -> URL? {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")
        components?.queryItems = [
            URLQueryItem(name: "latitude", value: coordinate(latitude)),
            URLQueryItem(name: "longitude", value: coordinate(longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,relative_humidity_2m,apparent_temperature,weather_code,wind_speed_10m,wind_direction_10m,precipitation"),
            URLQueryItem(name: "hourly", value: "temperature_2m,relative_humidity_2m,apparent_temperature,weather_code,wind_speed_10m,wind_direction_10m,precipitation,precipitation_probability,snowfall"),
            URLQueryItem(name: "daily", value: "weather_code,temperature_2m_max,temperature_2m_min,apparent_temperature_max,precipitation_sum,snowfall_sum,wind_speed_10m_max,precipitation_probability_max"),
            URLQueryItem(name: "timezone", value: "auto"),
            URLQueryItem(name: "forecast_days", value: "7"),
            URLQueryItem(name: "temperature_unit", value: temperature),
            URLQueryItem(name: "wind_speed_unit", value: wind),
        ]
        return components?.url
    }

    private static func coordinate(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 5
        formatter.usesGroupingSeparator = false
        return formatter.string(from: NSNumber(value: value)) ?? "0"
    }

    static func live(_ url: URL) async throws -> WeatherHTTP {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue("ANY/0.1 (com.lakphy.any)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await HTTPTransport.data(for: request, operation: "weather.http")
        return WeatherHTTP(status: (response as? HTTPURLResponse)?.statusCode ?? -1, data: data)
    }

    private enum Geocode {
        case place(GeocodePayload.Place)
        case missing
        case unavailable
    }
}

nonisolated final class DeviceWeatherLocator: NSObject, CLLocationManagerDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Result<WeatherFix, WeatherLocationFailure>, Never>?
    private var manager: CLLocationManager?
    private var timeout: DispatchWorkItem?
    private var finished = false

    func locate() async -> Result<WeatherFix, WeatherLocationFailure> {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                let manager = CLLocationManager()
                self.lock.lock()
                self.continuation = continuation
                self.manager = manager
                self.lock.unlock()
                manager.delegate = self
                manager.desiredAccuracy = kCLLocationAccuracyKilometer
                guard CLLocationManager.locationServicesEnabled() else {
                    self.complete(.failure(.servicesOff))
                    return
                }
                self.handle(manager.authorizationStatus, manager: manager)
            }
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        self.handle(manager.authorizationStatus, manager: manager)
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else {
            complete(.failure(.unavailable))
            return
        }
        let latitude = location.coordinate.latitude
        let longitude = location.coordinate.longitude
        Task { @MainActor in
            let place = CLLocation(latitude: latitude, longitude: longitude)
            let mark = try? await CLGeocoder().reverseGeocodeLocation(place).first
            self.complete(.success(WeatherFix(
                latitude: latitude,
                longitude: longitude,
                name: mark?.locality ?? mark?.name
            )))
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let denied = (error as? CLError)?.code == .denied
        complete(.failure(denied ? .denied : .unavailable))
    }

    private func handle(_ status: CLAuthorizationStatus, manager: CLLocationManager) {
        switch status {
        case .authorizedAlways, .authorizedWhenInUse:
            // The permission prompt can sit longer than a location fix. Start the
            // deadline only once Core Location is allowed to look up a position.
            armTimeout()
            manager.requestLocation()
        case .denied, .restricted:
            complete(.failure(.denied))
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        @unknown default:
            complete(.failure(.unavailable))
        }
    }

    private func armTimeout() {
        lock.lock()
        timeout?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.complete(.failure(.timeout))
        }
        timeout = work
        lock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: work)
    }

    private func complete(_ result: Result<WeatherFix, WeatherLocationFailure>) {
        lock.lock()
        let pending = timeout
        timeout = nil
        guard !finished, let continuation else {
            lock.unlock()
            pending?.cancel()
            return
        }
        finished = true
        self.continuation = nil
        let current = self.manager
        lock.unlock()
        pending?.cancel()
        DispatchQueue.main.async { current?.delegate = nil }
        continuation.resume(returning: result)
    }
}

private struct LooseDouble: Decodable {
    let value: Double?
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            value = nil
        } else if let number = try? container.decode(Double.self) {
            value = number
        } else if let number = try? container.decode(Int.self) {
            value = Double(number)
        } else {
            value = nil
        }
    }
}

private struct LooseInt: Decodable {
    let value: Int?
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            value = nil
        } else if let number = try? container.decode(Int.self) {
            value = number
        } else if let number = try? container.decode(Double.self) {
            value = Int(number.rounded())
        } else {
            value = nil
        }
    }
}

private struct Payload: Decodable {
    struct Units: Decodable {
        var temperature: String?
        var wind: String?
        var precipitation: String?
        var snowfall: String?
        enum CodingKeys: String, CodingKey {
            case temperature = "temperature_2m"
            case wind = "wind_speed_10m"
            case precipitation
            case snowfall
        }
    }

    struct Current: Decodable {
        let time: String
        let slot: WeatherReport.Slot
        enum CodingKeys: String, CodingKey {
            case time
            case temperature = "temperature_2m"
            case apparent = "apparent_temperature"
            case humidity = "relative_humidity_2m"
            case code = "weather_code"
            case wind = "wind_speed_10m"
            case direction = "wind_direction_10m"
            case precipitation
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            time = try container.decode(String.self, forKey: .time)
            slot = WeatherReport.Slot(
                temperature: container.looseDouble(.temperature),
                apparent: container.looseDouble(.apparent),
                humidity: container.looseDouble(.humidity),
                wind: container.looseDouble(.wind),
                direction: container.looseDouble(.direction),
                precipitation: container.looseDouble(.precipitation),
                probability: nil,
                snowfall: nil,
                code: container.looseInt(.code),
                low: nil
            )
        }
    }

    struct Series: Decodable {
        let moments: [WeatherReport.Moment]
        enum CodingKeys: String, CodingKey {
            case time
            case temperature = "temperature_2m"
            case apparent = "apparent_temperature"
            case apparentMax = "apparent_temperature_max"
            case humidity = "relative_humidity_2m"
            case code = "weather_code"
            case wind = "wind_speed_10m"
            case windMax = "wind_speed_10m_max"
            case direction = "wind_direction_10m"
            case precipitation
            case precipitationSum = "precipitation_sum"
            case probability = "precipitation_probability"
            case probabilityMax = "precipitation_probability_max"
            case snowfall
            case snowfallSum = "snowfall_sum"
            case high = "temperature_2m_max"
            case low = "temperature_2m_min"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let time = try container.decode([String].self, forKey: .time)
            let temperature = container.looseDoubles(.temperature) ?? container.looseDoubles(.high)
            let apparent = container.looseDoubles(.apparent) ?? container.looseDoubles(.apparentMax)
            let humidity = container.looseDoubles(.humidity)
            let wind = container.looseDoubles(.wind) ?? container.looseDoubles(.windMax)
            let direction = container.looseDoubles(.direction)
            let precipitation = container.looseDoubles(.precipitation) ?? container.looseDoubles(.precipitationSum)
            let probability = container.looseDoubles(.probability) ?? container.looseDoubles(.probabilityMax)
            let snowfall = container.looseDoubles(.snowfall) ?? container.looseDoubles(.snowfallSum)
            let code = container.looseInts(.code)
            let low = container.looseDoubles(.low)
            moments = time.indices.map { index in
                WeatherReport.Moment(time: time[index], slot: WeatherReport.Slot(
                    temperature: temperature?.at(index),
                    apparent: apparent?.at(index),
                    humidity: humidity?.at(index),
                    wind: wind?.at(index),
                    direction: direction?.at(index),
                    precipitation: precipitation?.at(index),
                    probability: probability?.at(index),
                    snowfall: snowfall?.at(index),
                    code: code?.at(index),
                    low: low?.at(index)
                ))
            }
        }
    }

    let currentUnits: Units?
    let hourlyUnits: Units?
    let current: Current?
    let hourly: Series?
    let daily: Series?
    enum CodingKeys: String, CodingKey {
        case currentUnits = "current_units"
        case hourlyUnits = "hourly_units"
        case current, hourly, daily
    }
}

private struct GeocodePayload: Decodable {
    struct Place: Decodable {
        let name: String
        let latitude: Double
        let longitude: Double
        let country: String?
    }

    let results: [Place]?
}

private extension KeyedDecodingContainer {
    func looseDouble(_ key: Key) -> Double? {
        try? decodeIfPresent(LooseDouble.self, forKey: key)?.value
    }

    func looseInt(_ key: Key) -> Int? {
        try? decodeIfPresent(LooseInt.self, forKey: key)?.value
    }

    func looseDoubles(_ key: Key) -> [Double?]? {
        (try? decodeIfPresent([LooseDouble].self, forKey: key))?.map(\.value)
    }

    func looseInts(_ key: Key) -> [Int?]? {
        (try? decodeIfPresent([LooseInt].self, forKey: key))?.map(\.value)
    }
}

private extension Array {
    func at<Value>(_ index: Index) -> Value? where Element == Value? {
        indices.contains(index) ? self[index] : nil
    }
}
