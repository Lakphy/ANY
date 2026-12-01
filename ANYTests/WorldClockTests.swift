import Foundation
import Testing
@testable import ANY

@MainActor
struct WorldClockTests {
    @Test("Civil offsets include half-hour and quarter-hour zones and reject malformed input")
    func offsets() {
        for (query, minutes) in [("8", 480), ("GMT", 0), ("+08", 480), ("UTC −03:30", -210),
                                 ("+0545", 345), ("GMT+5.75", 345), ("-12", -720), ("+14:00", 840)] {
            #expect(WorldClockOffset.minutes(in: query) == minutes)
        }
        for query in ["", "UTC+", "2+3", "+12:60", "-12:01", "14:01", "1234", "UTC+8foo"] {
            #expect(WorldClockOffset.minutes(in: query) == nil)
        }
    }

    @Test("City names, city codes and IANA identifiers resolve offline from the application bundle")
    func catalogSearch() async throws {
        let catalog = await WorldClockCatalog.shared.value
        for (query, zone) in [(" 北京 ", "Asia/Shanghai"), ("San Francisco", "America/Los_Angeles"),
                              ("舊金山", "America/Los_Angeles"), ("nyc", "America/New_York"),
                              ("asia/kathmandu", "Asia/Kathmandu"), ("US/Pacific", "US/Pacific")] {
            #expect(catalog.matches(query, browsing: false).first?.zone.identifier == zone)
        }
        let cst = catalog.matches("cst", browsing: false)
        #expect(cst.map { $0.zone.secondsFromGMT() } == [28800, -21600, -18000])
        #expect(Set(cst.map(\.id)).count == cst.count)

        let all = catalog.matches("", browsing: true)
        #expect(Set(all.map(\.zone.identifier)).isSuperset(of: TimeZone.knownTimeZoneIdentifiers))
        #expect(catalog.matches("Kuala Lum", browsing: true).contains { $0.zone.identifier == "Asia/Kuala_Lumpur" })
        #expect(catalog.matches("2 + 3", browsing: false).isEmpty)
    }

    @Test("Short aliases and bare offsets do not pin a global clock card")
    func globalSearchDoesNotHijack() async throws {
        let catalog = await WorldClockCatalog.shared.value
        for query in ["git", "san", "los", "the", "for", "can", "8", "5.5", "8:30"] {
            #expect(catalog.matches(query, browsing: false).isEmpty, "\(query) must not be an instant clock")
        }
        // The clock page can still resolve those codes and unprefixed offsets.
        #expect(catalog.matches("san", browsing: true).contains { $0.zone.identifier == "America/Los_Angeles" })
        #expect(catalog.matches("git", browsing: true).contains { $0.zone.identifier == "Africa/Dar_es_Salaam" })
        #expect(catalog.matches("8", browsing: true).contains { $0.id.hasPrefix("offset/") })
        // A real three-letter city name is not an IATA alias.
        #expect(catalog.matches("Fes", browsing: false).first?.zone.identifier == "Africa/Casablanca")

        for (query, zone) in [("北京", "Asia/Shanghai"), ("New York", "America/New_York"),
                              ("NYC", "America/New_York"), ("Asia/Kathmandu", "Asia/Kathmandu")] {
            #expect(catalog.matches(query, browsing: false).first?.zone.identifier == zone)
        }
        let offset = try #require(catalog.matches("UTC+05:45", browsing: false).first)
        #expect(offset.zone.secondsFromGMT() == 5 * 3600 + 45 * 60)

        let services = makeIsolatedServices()
        let host = SpyExtensionHost()
        let registry = ExtensionRegistry(services: services)
        let ext = try #require(BuiltinExtensions.all.first { $0.manifest.id == "world-clock" })
        registry.register(ext)
        registry.activateEnabled(host: host)
        let engine = SearchEngine(capabilities: services.capabilities, commands: services.commands,
                                  usage: UsageStore(defaults: services.defaults))
        for query in ["git", "san", "los", "the", "for", "can", "8", "5.5", "8:30"] {
            let items = await engine.sections(for: SearchQuery(raw: query)).flatMap(\.items)
            #expect(!items.contains { $0.card != nil }, "\(query) must not copy a clock on Return")
        }
        for query in ["北京", "New York", "NYC", "Asia/Kathmandu", "UTC+05:45"] {
            let item = try #require(await engine.sections(for: SearchQuery(raw: query)).first?.items.first)
            #expect(item.id.hasPrefix("world-clock/"))
            #expect(item.card != nil)
        }
    }

    @Test("金斯敦 reaches Kingston, Jamaica and 奥克兰 reaches Auckland")
    func ambiguousChineseCapitals() async throws {
        let catalog = await WorldClockCatalog.shared.value
        #expect(catalog.matches("金斯敦", browsing: false).contains { $0.zone.identifier == "America/Jamaica" })
        #expect(catalog.matches("奥克兰", browsing: false).contains { $0.zone.identifier == "Pacific/Auckland" })
    }

    @Test("A city follows daylight saving transitions while numeric and abbreviated offsets stay fixed")
    func daylightSaving() async throws {
        let catalog = await WorldClockCatalog.shared.value
        let winter = try Date("2026-01-15T12:00:00Z", strategy: .iso8601)
        let summer = try Date("2026-07-15T12:00:00Z", strategy: .iso8601)
        let ny = try #require(catalog.matches("New York", browsing: false).first)
        #expect(ny.zone.secondsFromGMT(for: winter) == -5 * 3600)
        #expect(ny.zone.secondsFromGMT(for: summer) == -4 * 3600)
        for query in ["EST", "UTC-5"] {
            let fixed = try #require(catalog.matches(query, browsing: false).first)
            #expect(fixed.zone.secondsFromGMT(for: summer) == -5 * 3600)
        }
        let zoneID = "zone/America/New_York"
        #expect(catalog.matches("-5", browsing: true, at: winter).contains { $0.id == zoneID })
        #expect(!catalog.matches("-5", browsing: true, at: summer).contains { $0.id == zoneID })
    }

    @Test("The launcher presents clock cards and the tz command opens a searchable detail pane")
    func launcherIntegration() async throws {
        let services = makeIsolatedServices()
        let host = SpyExtensionHost()
        let registry = ExtensionRegistry(services: services)
        let ext = try #require(BuiltinExtensions.all.first { $0.manifest.id == "world-clock" })
        registry.register(ext)
        registry.activateEnabled(host: host)
        let engine = SearchEngine(capabilities: services.capabilities, commands: services.commands,
                                  usage: UsageStore(defaults: services.defaults))
        for query in ["东京", "UTC+05:45", "PST", "Europe/Paris"] {
            let item = try #require(await engine.sections(for: SearchQuery(raw: query)).first?.items.first)
            #expect(item.id.hasPrefix("world-clock/"))
            #expect(item.card != nil)
        }

        let command = try #require(await engine.sections(for: SearchQuery(raw: "tz Berlin")).first?.items.first)
        let action = try #require(command.actions.first)
        let outcome = await action.handler(ActionContext(query: "tz Berlin", host: host))
        guard case .push(.list(let source)) = outcome else {
            Issue.record("Expected a searchable list page")
            return
        }
        #expect(source.initialQuery == "Berlin")
        let selected = try #require(await source.sections(for: SearchQuery(raw: source.initialQuery)).first?.items.first)
        #expect(source.showsDetail && source.detail(for: selected) != nil)
        registry.setEnabled(false, for: "world-clock")
        #expect(await engine.sections(for: SearchQuery(raw: "东京")).isEmpty)
    }
}
