import Foundation

struct FlightHTTP: Equatable {
    var status: Int
    var data: Data
}

struct FlightSnapshot: Equatable {
    enum LoadStatus: Equatable {
        case ready
        case notFound
        case ambiguousAirline
        case unknownAirline
        case unavailable
        case cancelled

        var logTag: StaticString {
            switch self {
            case .ready: "ready"
            case .notFound: "notFound"
            case .ambiguousAirline: "ambiguousAirline"
            case .unknownAirline: "unknownAirline"
            case .unavailable: "unavailable"
            case .cancelled: "cancelled"
            }
        }
    }

    var code: String
    var callsign: String?
    var airlineName: String?
    var stateTitle: String
    var routeLine: String?
    var routeNote: String?
    var liveLine: String?
    var mapURL: URL?
    var missingLines: [String]
    var answerText: String
    var canRetry: Bool
    var loadStatus: LoadStatus = .ready

    static let adsb = URL(string: "https://www.adsb.lol/")!
    static let openFlights = URL(string: "https://openflights.org/data.html")!

    static let fieldGaps = [
        "起飞时间：免费数据源没有",
        "到达时间：免费数据源没有",
        "延误：免费数据源没有",
        "按日期的航班状态：免费数据源没有",
    ]
}

final class FlightService {
    private let load: @MainActor (URL) async throws -> FlightHTTP

    init(load: @escaping @MainActor (URL) async throws -> FlightHTTP = FlightService.live) {
        self.load = load
    }

    func lookup(_ query: FlightQuery) async -> FlightSnapshot {
        if AirlineCodes.isAmbiguous(query.airline) {
            RuntimeLog.record("flight.lookup", .failed, component: "flight", tags: ["reason": "ambiguousAirline"])
            return make(query, callsign: nil, airlineName: nil,
                        stateTitle: "\(query.airline) 对应多家呼号，免费数据源无法确定查哪一个",
                        canRetry: false, loadStatus: .ambiguousAirline)
        }
        guard let airline = AirlineCodes.airline(for: query.airline) else {
            RuntimeLog.record("flight.lookup", .failed, component: "flight", tags: ["reason": "unknownAirline"])
            return make(query, callsign: nil, airlineName: nil,
                        stateTitle: "不认识航空公司代码 \(query.airline)，无法向免费数据源查询",
                        canRetry: false, loadStatus: .unknownAirline)
        }
        let callsigns = query.callsigns(icao: airline.icao)
        let route = await first(callsigns) { await self.loadRoute($0) }
        let live = await first(callsigns) { await self.loadLive($0) }
        guard !Task.isCancelled else {
            return make(query, callsign: callsigns.first, airlineName: airline.name,
                        stateTitle: "暂时无法查询这趟航班", canRetry: true, loadStatus: .cancelled)
        }

        let callsign = live.callsign ?? route.callsign ?? callsigns.first
        var routeLine = route.value?.line
        var routeNote: String?
        var liveLine: String?
        var mapURL: URL?
        let foundSomething = route.value != nil || live.value != nil
        let failed = !foundSomething && (route.failed || live.failed)

        if let route = route.value {
            routeLine = route.line
            routeNote = "这是该呼号的常备航线，免费数据源不能确认实际飞哪一段"
        } else if route.failed, foundSomething {
            routeNote = "常备航线：暂时无法获取"
        } else if live.value != nil {
            routeNote = "常备航线：免费数据源没有这班呼号的航线"
        }

        if let aircraft = live.value {
            liveLine = aircraft.line
            mapURL = aircraft.mapURL
        } else if live.failed, foundSomething {
            liveLine = "实时位置：暂时无法获取"
        } else if route.value != nil {
            liveLine = "当前没有这班呼号的广播"
        }

        let stateTitle: String
        let loadStatus: FlightSnapshot.LoadStatus
        if failed {
            stateTitle = "暂时无法查询这趟航班"
            loadStatus = .unavailable
            RuntimeLog.record("flight.lookup", .failed, component: "flight", tags: ["reason": "unavailable"])
        } else if !foundSomething {
            stateTitle = "没有找到这趟航班"
            loadStatus = .notFound
            RuntimeLog.record("flight.lookup", .failed, component: "flight", tags: ["reason": "notFound"])
        } else {
            stateTitle = routeLine ?? liveLine ?? "已找到"
            loadStatus = .ready
        }

        return make(query, callsign: callsign, airlineName: airline.name, stateTitle: stateTitle,
                    routeLine: routeLine, routeNote: routeNote, liveLine: liveLine,
                    mapURL: mapURL, canRetry: true, loadStatus: loadStatus)
    }

    private func make(
        _ query: FlightQuery, callsign: String?, airlineName: String?, stateTitle: String,
        routeLine: String? = nil, routeNote: String? = nil, liveLine: String? = nil,
        mapURL: URL? = nil, canRetry: Bool, loadStatus: FlightSnapshot.LoadStatus = .ready
    ) -> FlightSnapshot {
        var gaps = FlightSnapshot.fieldGaps
        if let day = query.day {
            gaps.append("不能按 \(day.label) 查询，下面不是这一天的状态")
        }
        let answer = [query.code, callsign, airlineName, stateTitle, routeNote, liveLine]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
        let unique = answer + (routeLine == stateTitle ? [] : [routeLine].compactMap { $0 }) + gaps
        return FlightSnapshot(
            code: query.code, callsign: callsign, airlineName: airlineName, stateTitle: stateTitle,
            routeLine: routeLine, routeNote: routeNote, liveLine: liveLine, mapURL: mapURL,
            missingLines: gaps, answerText: unique.joined(separator: "\n"), canRetry: canRetry,
            loadStatus: loadStatus
        )
    }

    private struct Hit<Value> {
        var value: Value?
        var callsign: String?
        var failed = false
    }

    private func first<Value>(_ callsigns: [String], load: @MainActor (String) async -> Hit<Value>) async -> Hit<Value> {
        var last = Hit<Value>()
        for callsign in callsigns {
            let hit = await load(callsign)
            if hit.value != nil { return hit }
            last = hit
            if hit.failed { return hit }
        }
        return last
    }

    private func loadRoute(_ callsign: String) async -> Hit<Route> {
        guard let url = Self.routeURL(callsign) else { return Hit(failed: true) }
        guard let body = try? await load(url) else { return Hit(failed: true) }
        if body.status == 404 { return Hit() }
        guard body.status == 200 else { return Hit(failed: true) }
        guard let route = Route.decode(body.data) else {
            RuntimeLog.record("flight.route.decode", .failed)
            return Hit(failed: true)
        }
        return Hit(value: route, callsign: callsign)
    }

    private func loadLive(_ callsign: String) async -> Hit<Aircraft> {
        guard let url = Self.liveURL(callsign) else { return Hit(failed: true) }
        guard let body = try? await load(url) else { return Hit(failed: true) }
        if body.status == 404 { return Hit() }
        guard body.status == 200 else { return Hit(failed: true) }
        guard let payload = try? JSONDecoder().decode(LivePayload.self, from: body.data) else {
            RuntimeLog.record("flight.live.decode", .failed)
            return Hit(failed: true)
        }
        guard let aircraft = Aircraft.choose(payload.ac, callsign: callsign) else { return Hit() }
        return Hit(value: aircraft, callsign: callsign)
    }

    static func routeURL(_ callsign: String) -> URL? {
        guard callsign.count >= 2, callsign.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        let prefix = callsign.prefix(2)
        return URL(string: "https://vrs-standing-data.adsb.lol/routes/\(prefix)/\(callsign).json")
    }

    static func liveURL(_ callsign: String) -> URL? {
        guard callsign.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        return URL(string: "https://api.adsb.lol/v2/callsign/\(callsign)")
    }

    static func live(_ url: URL) async throws -> FlightHTTP {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue("ANY/0.1 (com.lakphy.any)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await HTTPTransport.data(for: request, operation: "flight.http")
        return FlightHTTP(status: (response as? HTTPURLResponse)?.statusCode ?? -1, data: data)
    }
}

private struct Route: Equatable {
    var line: String

    static func decode(_ data: Data) -> Self? {
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return nil }
        let stops: [String]
        if let airports = payload.airports, airports.count >= 2 {
            stops = airports.map { airport in
                let place = airport.location?.isEmpty == false ? airport.location! : (airport.name ?? airport.iata ?? "")
                let code = airport.iata ?? airport.icao ?? ""
                return [place, code].filter { !$0.isEmpty }.joined(separator: " ")
            }
        } else {
            let codes = (payload.iataCodes ?? payload.airportCodes ?? "").split(separator: "-").map(String.init)
            guard codes.count >= 2 else { return nil }
            stops = codes
        }
        guard stops.count >= 2 else { return nil }
        return Self(line: stops.joined(separator: " → "))
    }

    struct Payload: Decodable {
        struct Airport: Decodable {
            let name: String?
            let icao: String?
            let iata: String?
            let location: String?
        }

        let airportCodes: String?
        let iataCodes: String?
        let airports: [Airport]?
        enum CodingKeys: String, CodingKey {
            case airportCodes = "airport_codes"
            case iataCodes = "_airport_codes_iata"
            case airports = "_airports"
        }
    }
}

private struct LivePayload: Decodable {
    let ac: [AircraftPayload]
}

private struct AircraftPayload: Decodable {
    let flight: String?
    let registration: String?
    let typeCode: String?
    let altitude: BarometricAltitude?
    let speed: Double?
    let latitude: Double?
    let longitude: Double?
    enum CodingKeys: String, CodingKey {
        case flight
        case registration = "r"
        case typeCode = "t"
        case altitude = "alt_baro"
        case speed = "gs"
        case latitude = "lat"
        case longitude = "lon"
    }
}

private struct Aircraft: Equatable {
    var line: String
    var mapURL: URL?

    static func choose(_ aircraft: [AircraftPayload], callsign: String) -> Self? {
        let wanted = callsign.uppercased()
        let match = aircraft.first {
            $0.flight?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == wanted
        } ?? aircraft.first
        guard let match else { return nil }
        var parts: [String] = []
        switch match.altitude {
        case .ground:
            parts.append("地面")
        case .feet(let feet):
            parts.append("飞行中")
            parts.append("\(feet) ft")
        case nil:
            parts.append("正在广播")
        }
        if let typeCode = match.typeCode, !typeCode.isEmpty { parts.append(typeCode) }
        if let registration = match.registration, !registration.isEmpty { parts.append(registration) }
        if let speed = match.speed { parts.append("地速 \(plain(speed)) kn") }
        var map: URL?
        if let latitude = match.latitude, let longitude = match.longitude {
            var components = URLComponents(string: "https://maps.apple.com/")
            components?.queryItems = [
                URLQueryItem(name: "ll", value: "\(plain(latitude)),\(plain(longitude))"),
                URLQueryItem(name: "q", value: callsign),
            ]
            map = components?.url
        }
        return Self(line: parts.joined(separator: " · "), mapURL: map)
    }

    private static func plain(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 5
        formatter.usesGroupingSeparator = false
        return formatter.string(from: NSNumber(value: value)) ?? "0"
    }
}

private enum BarometricAltitude: Decodable, Equatable {
    case ground
    case feet(Int)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Int.self) {
            self = .feet(value)
        } else if let value = try? container.decode(Double.self) {
            self = .feet(Int(value.rounded()))
        } else if let text = try? container.decode(String.self), text == "ground" {
            self = .ground
        } else if let text = try? container.decode(String.self), let value = Int(text) {
            self = .feet(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "alt_baro")
        }
    }
}
