import Foundation
import Testing
@testable import ANY

@MainActor
struct FlightTests {
    private let route = """
    {"callsign":"BAW117","number":"117","airline_code":"BAW","airport_codes":"EGLL-KJFK","_airport_codes_iata":"LHR-JFK","_airports":[{"name":"London Heathrow Airport","icao":"EGLL","iata":"LHR","location":"London"},{"name":"John F Kennedy International Airport","icao":"KJFK","iata":"JFK","location":"New York"}]}
    """
    private let airborne = """
    {"ac":[{"hex":"400abc","flight":"BAW117 ","r":"G-TEST","t":"B77W","alt_baro":35000,"gs":480.5,"lat":51.2,"lon":-30.1}],"msg":"No error","now":1,"total":1,"ctime":1,"ptime":0}
    """
    private let onGround = """
    {"ac":[{"hex":"400abc","flight":"BAW117","alt_baro":"ground","gs":2.2}],"msg":"No error","now":1,"total":1,"ctime":1,"ptime":0}
    """

    @Test func queriesMatchTheRaycastForms() {
        let calendar = gregorian()
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1))!
        let bare = FlightQuery.parse("BA1444", now: now, calendar: calendar)
        #expect(bare?.airline == "BA" && bare?.number == "1444" && bare?.day == nil)
        #expect(bare?.callsigns(icao: "BAW") == ["BAW1444"])
        let spaced = FlightQuery.parse("flight ba 1444", now: now, calendar: calendar)
        #expect(spaced?.code == "BA1444")
        let short = FlightQuery.parse("flight 6e5", now: now, calendar: calendar)
        #expect(short?.airline == "6E" && short?.number == "5")
        #expect(short?.callsigns(icao: "IGO") == ["IGO5"])
        let tomorrow = FlightQuery.parse("AY068 tomorrow", now: now, calendar: calendar)
        #expect(tomorrow?.code == "AY068")
        #expect(tomorrow?.day == FlightDay(year: 2026, month: 12, day: 2))
        #expect(tomorrow?.callsigns(icao: "FIN") == ["FIN68", "FIN068"])
        let dated = FlightQuery.parse("AY068 on 19 oct 2027", now: now, calendar: calendar)
        #expect(dated?.day == FlightDay(year: 2027, month: 10, day: 19))
        let rolled = FlightQuery.parse("AY068 on 19 oct", now: now, calendar: calendar)
        #expect(rolled?.day == FlightDay(year: 2027, month: 10, day: 19))
        let ahead = FlightQuery.parse("AY068 on 15 dec", now: now, calendar: calendar)
        #expect(ahead?.day == FlightDay(year: 2026, month: 12, day: 15))
        #expect(FlightQuery.parse("航班 BA1444", now: now, calendar: calendar)?.code == "BA1444")
        for text in ["a380", "b777", "mp3", "ps5", "BA 1444", "g3100", "safari", "AY068 on 31 feb 2027"] {
            #expect(FlightQuery.parse(text, now: now, calendar: calendar) == nil)
        }
        #expect(FlightQuery.parse("flight g3 100", now: now, calendar: calendar)?.airline == "G3")
    }

    @Test func airlineCodesDoNotGuessCollisions() {
        #expect(AirlineCodes.airline(for: "BA")?.icao == "BAW")
        #expect(AirlineCodes.airline(for: "BA")?.name == "British Airways")
        #expect(AirlineCodes.airline(for: "6E")?.icao == "IGO")
        #expect(AirlineCodes.airline(for: "AY")?.icao == "FIN")
        #expect(AirlineCodes.airline(for: "SQ")?.icao == "SIA")
        #expect(AirlineCodes.airline(for: "LH")?.icao == "DLH")
        #expect(AirlineCodes.airline(for: "TV")?.icao == "TBA")
        #expect(AirlineCodes.airline(for: "GS")?.icao == "GCR")
        #expect(AirlineCodes.airline(for: "JD")?.icao == "CBJ")
        #expect(AirlineCodes.airline(for: "8L")?.icao == "LKE")
        #expect(AirlineCodes.airline(for: "AQ")?.icao == "JYH")
        #expect(AirlineCodes.airline(for: "EU")?.icao == "UEA")
        #expect(AirlineCodes.airline(for: "GJ")?.icao == "CDC")
        #expect(AirlineCodes.airline(for: "DR")?.icao == "RLH")
        #expect(AirlineCodes.airline(for: "9C")?.icao == "CQH")
        #expect(AirlineCodes.airline(for: "KN")?.icao == "CUA")
        #expect(AirlineCodes.airline(for: "G5")?.icao == "HXA")
        #expect(AirlineCodes.airline(for: "G3") == nil)
        #expect(AirlineCodes.isAmbiguous("G3"))
        #expect(AirlineCodes.isAmbiguous("VY"))
    }

    @Test func routeAndLiveFixtureNamesTheFieldsTheSourceLacks() async throws {
        let routeBody = route
        let airborneBody = airborne
        let service = FlightService { url in
            if url.path.contains("/routes/") { return FlightHTTP(status: 200, data: Data(routeBody.utf8)) }
            return FlightHTTP(status: 200, data: Data(airborneBody.utf8))
        }
        let snapshot = await service.lookup(try #require(FlightQuery.parse("BA1444")))
        #expect(snapshot.callsign == "BAW1444")
        #expect(snapshot.airlineName == "British Airways")
        #expect(snapshot.stateTitle == "London LHR → New York JFK")
        #expect(snapshot.routeNote == "这是该呼号的常备航线，免费数据源不能确认实际飞哪一段")
        #expect(snapshot.liveLine == "飞行中 · 35000 ft · B77W · G-TEST · 地速 480.5 kn")
        #expect(snapshot.mapURL != nil)
        #expect(snapshot.missingLines == FlightSnapshot.fieldGaps)
        #expect(snapshot.answerText.contains("起飞时间：免费数据源没有"))
        #expect(snapshot.answerText.contains("到达时间：免费数据源没有"))
        #expect(snapshot.answerText.contains("延误：免费数据源没有"))
        #expect(snapshot.answerText.contains("按日期的航班状态：免费数据源没有"))

        let calendar = gregorian()
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1))!
        let dated = await service.lookup(try #require(FlightQuery.parse("BA1444 on 19 oct 2027", now: now, calendar: calendar)))
        #expect(dated.missingLines.contains("不能按 2027年10月19日 查询，下面不是这一天的状态"))
    }

    @Test func missesRetriesAndAmbiguousCodesDoNotInventASchedule() async throws {
        let routeBody = route
        var paths: [String] = []
        let service = FlightService { url in
            paths.append(url.path)
            if url.path.hasSuffix("/FIN068.json") { return FlightHTTP(status: 200, data: Data(routeBody.utf8)) }
            return FlightHTTP(status: 404, data: Data())
        }
        let padded = await service.lookup(try #require(FlightQuery.parse("AY068")))
        #expect(paths.contains("/routes/FI/FIN68.json"))
        #expect(paths.contains("/routes/FI/FIN068.json"))
        #expect(padded.stateTitle == "London LHR → New York JFK")
        #expect(padded.liveLine == "当前没有这班呼号的广播")

        paths.removeAll()
        let missing = await service.lookup(try #require(FlightQuery.parse("BA1444")))
        #expect(missing.stateTitle == "没有找到这趟航班")
        #expect(missing.missingLines.contains("延误：免费数据源没有"))
        #expect(missing.canRetry)

        paths.removeAll()
        let ambiguous = await service.lookup(try #require(FlightQuery.parse("flight g3 100")))
        #expect(ambiguous.stateTitle.contains("多家呼号"))
        #expect(paths.isEmpty)
        #expect(!ambiguous.canRetry)
        #expect(ambiguous.missingLines.contains("起飞时间：免费数据源没有"))

        let offline = FlightService { _ in throw URLError(.notConnectedToInternet) }
        let failed = await offline.lookup(try #require(FlightQuery.parse("BA1444")))
        #expect(failed.stateTitle == "暂时无法查询这趟航班")
    }

    @Test func groundAircraftIsNotDescribedAsAirborne() async throws {
        let onGroundBody = onGround
        let service = FlightService { url in
            if url.path.contains("/routes/") { return FlightHTTP(status: 404, data: Data()) }
            return FlightHTTP(status: 200, data: Data(onGroundBody.utf8))
        }
        let snapshot = await service.lookup(try #require(FlightQuery.parse("BA1444")))
        #expect(snapshot.liveLine?.contains("地面") == true)
        #expect(snapshot.liveLine?.contains("飞行中") != true)
        #expect(snapshot.routeNote == "常备航线：免费数据源没有这班呼号的航线")
        #expect(snapshot.mapURL == nil)
    }

    @Test func rootSearchShowsAFlightCardAndIgnoresLookalikeTokens() async {
        let services = makeIsolatedServices()
        let host = SpyExtensionHost()
        let registry = ExtensionRegistry(services: services)
        registry.register(FlightExtension())
        registry.register(CalculatorExtension(storage: services.storage(for: "calculator")))
        registry.activateEnabled(host: host)
        let engine = SearchEngine(capabilities: services.capabilities, commands: services.commands,
                                  usage: UsageStore(defaults: services.defaults))
        let card = await engine.sections(for: SearchQuery(raw: "BA1444")).first?.items.first
        #expect(card?.id == "flight/status" && card?.card != nil && card?.isInteractive == true)
        #expect(await engine.sections(for: SearchQuery(raw: "flight 6e5")).first?.items.first?.id == "flight/status")
        for text in ["a380", "mp3", "ps5", "2 + 3"] {
            let id = await engine.sections(for: SearchQuery(raw: text)).first?.items.first?.id
            #expect(id != "flight/status")
        }
        #expect(await engine.sections(for: SearchQuery(raw: "2 + 3")).first?.items.first?.id == "calculator/result")
        registry.setEnabled(false, for: "flight")
        #expect(await engine.sections(for: SearchQuery(raw: "BA1444")).isEmpty)
    }

    private func gregorian() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }
}
