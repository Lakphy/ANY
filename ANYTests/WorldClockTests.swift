import SwiftUI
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
        let ext = try #require(BuiltinExtensions.all(services: services).first { $0.manifest.id == "world-clock" })
        registry.register(ext)
        registry.activateEnabled(host: host)
        let engine = SearchEngine(capabilities: services.capabilities, commands: services.commands,
                                  usage: UsageStore(defaults: services.defaults))
        for query in ["git", "san", "los", "the", "for", "can", "8", "5.5", "25:70"] {
            let items = await engine.sections(for: SearchQuery(raw: query)).flatMap(\.items)
            #expect(!items.contains { $0.card != nil }, "\(query) must not copy a clock on Return")
        }
        for query in ["北京", "New York", "NYC", "Asia/Kathmandu", "UTC+05:45"] {
            let item = try #require(await engine.sections(for: SearchQuery(raw: query)).first?.items.first)
            #expect(item.id.hasPrefix("world-clock/"))
            #expect(item.card != nil)
        }
    }

    @Test func localTimeGrammar() {
        for value in ["16:45", "16:45 PM", "PM 16:45", "4:45 pm", "下午 4:45", "１６：４５", "PM4:45"] {
            #expect(LocalClockTime.extract(value) == LocalClockTime(hour: 16, minute: 45, isStandalone: true))
        }
        #expect(LocalClockTime.extract("开会时间下午 4:45。") == LocalClockTime(hour: 16, minute: 45, isStandalone: false))
        #expect(LocalClockTime.extract("12:00 AM")?.hour == 0)
        #expect(LocalClockTime.extract("12:00 PM")?.hour == 12)
        for value in ["24:00", "16:99", "16:5", "16:45 AM", "UTC+08:30", "UTC + 05:30", "GMT 08:30", "+05:45", "10:15–12:30", "10:15-12:30", "17:45:59", "2026", "v3:20"] {
            #expect(LocalClockTime.extract(value) == nil)
        }
    }

    @Test func editAndConvertAcrossDates() async throws {
        let catalog = await WorldClockCatalog.shared.value
        let shanghai = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let date = try Date("2026-07-01T04:00:00Z", strategy: .iso8601)
        let time = try #require(LocalClockTime.extract("16:45"))
        let model = ClockConversion(time: time, catalog: catalog, day: date, sourceZone: shanghai)
        #expect(model.selectedOffset == 8 * 3600)
        #expect(model.regions[8 * 3600]?.prefix(3).map { $0 } == ["北京", "上海", "新加坡"])
        #expect(model.regions[-4 * 3600]?.contains("纽约") == true)
        #expect(model.offsets.contains(345 * 60) && model.offsets.contains(330 * 60))
        model.selectedOffset = 345 * 60
        #expect(model.destinationTime == "14:30")
        #expect(model.time(at: -12 * 3600) == "20:45")
        #expect(model.dayLabel(at: -12 * 3600) == "前一日")
        #expect(model.selectedOffset == 345 * 60)
        model.selectedOffset = -12 * 3600
        #expect(model.destinationTime == "20:45" && model.dayLabel == "前一日")
        model.input = "晚上 11:30"
        model.selectedOffset = 14 * 3600
        #expect(model.destinationTime == "05:30" && model.dayLabel == "次日")
        model.input = "33:20"
        #expect(model.copyText == nil)
        model.input = "1:15 PM"
        #expect(model.destinationTime == "19:15")
        let ny = try #require(TimeZone(identifier: "America/New_York"))
        let gap = try Date("2026-03-08T12:00:00Z", strategy: .iso8601)
        #expect(LocalClockTime.extract("02:30")?.instant(on: gap, in: ny) == nil)
    }

    @Test func explicitTimeRoutesToClockWithDecisionsEnabled() async throws {
        let services = makeIsolatedServices()
        let host = SpyExtensionHost()
        let registry = ExtensionRegistry(services: services)
        registry.register(WorldClockExtension())
        registry.register(TranslateExtension(storage: services.storage(for: "translate")))
        registry.register(WebSearchExtension(storage: services.storage(for: "web-search")))
        registry.activateEnabled(host: host)
        defer { registry.deactivateAll() }
        let decisions = CardDecisionService(defaults: services.defaults, secretStore: InMemorySecretStore(),
                                           client: SystemOneClient { _ in
            Issue.record("Explicit time and universal tools do not need a remote decision")
            throw URLError(.badServerResponse)
        })
        decisions.apiKey = "fixture"
        decisions.selectionEnabled = true
        decisions.searchEnabled = true
        let engine = SearchEngine(capabilities: services.capabilities, commands: services.commands,
                                  usage: UsageStore(defaults: services.defaults), decisions: decisions)
        let first = try #require(await engine.sections(for: SearchQuery(raw: "17:45")).first?.items.first)
        #expect(first.id == "world-clock/convert-time" && first.isInteractive)
        let matches = await services.capabilities.matchingSelectionTools(for: TextSelection(text: "17:45", bounds: nil))
        let tools = await decisions.selectionTools(for: "17:45", matches: matches)
        #expect(tools?.map(\.id) == ["world-clock/convert-time", "translate/translate", "web-search/engines"])
        guard case .detail(let detail) = first.expandedPage?() else {
            Issue.record("The time card should expand into an editable time comparison")
            return
        }
        #expect(detail.actions.map(\.title) == ["复制换算时间", "粘贴到当前应用"])
        let page = WorldClockDataSource(initialQuery: "")
        let item = try #require(await page.sections(for: SearchQuery(raw: "8:30")).first?.items.first)
        #expect(item.id == "convert-time" && page.detail(for: item) != nil)
    }

    @Test("An ambiguous zone opens the world clock at the selected result")
    func expandedClockSelection() async throws {
        let services = makeIsolatedServices()
        let registry = ExtensionRegistry(services: services)
        let host = SpyExtensionHost()
        registry.register(WorldClockExtension())
        registry.activateEnabled(host: host)
        defer { registry.deactivateAll() }
        let selection = TextSelection(text: "CST", bounds: nil)
        let matches = await services.capabilities.matchingSelectionTools(for: selection)
        let tool = try #require(matches.first { $0.id == "world-clock/time" })
        let session = tool.makeSession(SelectionContext(selection: selection, host: host))
        #expect(session.moveSelection(by: 1))
        guard case .list(let source) = session.expandedPage() else {
            Issue.record("Expected the world clock browser")
            return
        }
        session.end()
        #expect(source is WorldClockDataSource)
        #expect(source.initialQuery == "CST")
        let places = await source.sections(for: SearchQuery(raw: source.initialQuery)).flatMap(\.items)
        let chosen = try #require(places.first { $0.id == source.initialSelectionID })
        #expect(chosen.title == "北美中部标准时间")
    }

    @Test func draggingZoneScaleAndEditingTime() async throws {
        let time = try #require(LocalClockTime.extract("17:45"))
        let model = ClockConversion(time: time, catalog: await WorldClockCatalog.shared.value,
                                    sourceZone: try #require(TimeZone(identifier: "Asia/Shanghai")))
        let frame = NSRect(x: -1200, y: 0, width: SelectionPopupLayout.width, height: 200)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = PanelHostingView(rootView: ClockConversionCard(conversion: model).padding())
        panel.orderBack(nil)
        defer { panel.orderOut(nil); panel.contentView = nil }
        try await Task.sleep(for: .milliseconds(250))
        func descendant<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
            if let match = view as? T { return match }
            return view.subviews.lazy.compactMap { descendant(type, in: $0) }.first
        }
        let view = try #require(panel.contentView)
        let scroll = try #require(descendant(NSScrollView.self, in: view))
        let scroller = try #require(scroll.horizontalScroller)
        #expect(scroller.controlSize == .small)
        #expect(scroll.contentView.bounds.height >= 42)
        let center = scroll.convert(CGPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil)
        #expect(model.selectedOffset == 8 * 3600)
        for (type, delta) in [(NSEvent.EventType.leftMouseDown, 0), (.leftMouseDragged, -70), (.leftMouseDragged, -125), (.leftMouseUp, -125)] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: center.x + CGFloat(delta), y: center.y),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            panel.sendEvent(event)
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(model.selectedOffset > 8 * 3600)
        #expect(model.destinationTime != "17:45")
        let offset = model.selectedOffset
        let originalInstant = try #require(model.instant)
        let field = try #require(descendant(NSTextField.self, in: view))
        #expect(panel.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("4:45 PM", replacementRange: editor.selectedRange())
        try await Task.sleep(for: .milliseconds(50))
        #expect(model.input == "4:45 PM" && model.selectedOffset == offset)
        #expect(model.instant == originalInstant.addingTimeInterval(-3600))

        panel.setContentSize(NSSize(width: Theme.Metrics.panelWidth, height: LauncherLayout.listHeight))
        panel.contentView = PanelHostingView(rootView: ClockComparisonPage(conversion: model))
        try await Task.sleep(for: .milliseconds(250))
        #expect(model.input == "4:45 PM" && model.selectedOffset == offset)
        #expect(model.instant == originalInstant.addingTimeInterval(-3600))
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
        let ext = try #require(BuiltinExtensions.all(services: services).first { $0.manifest.id == "world-clock" })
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
