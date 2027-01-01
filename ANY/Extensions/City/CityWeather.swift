import Foundation

nonisolated struct CityWeatherHTTP: Equatable, Sendable {
    var status: Int
    var data: Data
}

/// Current conditions from Open-Meteo's forecast endpoint. The weather extension is not on main,
/// so this is a small read of temperature and weather code only.
nonisolated struct CityWeather: Equatable, Sendable {
    var temperature: Double
    var code: Int
    var condition: String
    var temperatureText: String
    var symbol: String

    static let attribution = URL(string: "https://open-meteo.com/")!

    static func decode(_ data: Data) -> Self? {
        guard let payload = try? JSONDecoder().decode(OpenMeteoCurrent.self, from: data) else { return nil }
        return make(temperature: payload.current.temperature, code: payload.current.code)
    }

    static func make(temperature: Double, code: Int) -> Self {
        Self(
            temperature: temperature, code: code, condition: condition(code),
            temperatureText: temperatureText(temperature), symbol: symbol(for: code)
        )
    }

    static func temperatureText(_ value: Double) -> String {
        let tenths = Int((value * 10).rounded())
        let sign = tenths < 0 ? "-" : ""
        let absolute = abs(tenths)
        let number = absolute.isMultiple(of: 10) ? "\(absolute / 10)" : "\(absolute / 10).\(absolute % 10)"
        return sign + number + "°C"
    }

    static func condition(_ code: Int) -> String {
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
        default: "未知天气"
        }
    }

    static func symbol(for code: Int) -> String {
        switch code {
        case 0, 1: "sun.max"
        case 2: "cloud.sun"
        case 3: "cloud"
        case 45, 48: "cloud.fog"
        case 51...67, 80...82: "cloud.rain"
        case 71...77, 85, 86: "cloud.snow"
        case 95...99: "cloud.bolt.rain"
        default: "cloud"
        }
    }
}

final class CityWeatherService {
    private let load: @MainActor (URL) async throws -> CityWeatherHTTP
    private var cache: [String: CityWeather] = [:]

    init(load: @escaping @MainActor (URL) async throws -> CityWeatherHTTP = CityWeatherService.live) {
        self.load = load
    }

    func cached(id: String) -> CityWeather? {
        let hit = cache[id]
        RuntimeLog.record("cache.access", component: "city.weather", metrics: [hit != nil ? "hit" : "miss": 1])
        return hit
    }

    func current(id: String, latitude: Double, longitude: Double) async -> CityWeather? {
        guard let url = Self.currentURL(latitude: latitude, longitude: longitude) else { return nil }
        let body: CityWeatherHTTP
        do {
            body = try await load(url)
        } catch {
            RuntimeLog.record("city.weather.fetch", .failed, component: "city", error: error)
            return nil
        }
        guard body.status == 200 else {
            RuntimeLog.record("city.weather.fetch", .failed, component: "city", code: body.status)
            return nil
        }
        guard let reading = CityWeather.decode(body.data) else {
            RuntimeLog.record("city.weather.decode", .failed, component: "city")
            return nil
        }
        cache[id] = reading
        return reading
    }

    static func currentURL(latitude: Double, longitude: Double) -> URL? {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")
        components?.queryItems = [
            URLQueryItem(name: "latitude", value: coordinate(latitude)),
            URLQueryItem(name: "longitude", value: coordinate(longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,weather_code"),
            URLQueryItem(name: "timezone", value: "auto"),
        ]
        return components?.url
    }

    static func coordinate(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 5
        formatter.usesGroupingSeparator = false
        return formatter.string(from: NSNumber(value: value)) ?? "0"
    }

    private static func live(_ url: URL) async throws -> CityWeatherHTTP {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        request.setValue("ANY/0.1", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await HTTPTransport.data(for: request, operation: "city.weather.http")
        return CityWeatherHTTP(status: (response as? HTTPURLResponse)?.statusCode ?? -1, data: data)
    }
}

nonisolated private struct OpenMeteoCurrent: Decodable {
    nonisolated struct Current: Decodable {
        var temperature: Double
        var code: Int

        nonisolated enum CodingKeys: String, CodingKey {
            case temperature = "temperature_2m"
            case code = "weather_code"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if let value = try? container.decode(Double.self, forKey: .temperature) {
                temperature = value
            } else if let value = try? container.decode(Int.self, forKey: .temperature) {
                temperature = Double(value)
            } else {
                throw DecodingError.dataCorruptedError(forKey: .temperature, in: container, debugDescription: "temperature")
            }
            if let value = try? container.decode(Int.self, forKey: .code) {
                code = value
            } else if let value = try? container.decode(Double.self, forKey: .code) {
                code = Int(value.rounded())
            } else {
                throw DecodingError.dataCorruptedError(forKey: .code, in: container, debugDescription: "weather code")
            }
        }
    }

    var current: Current
}
