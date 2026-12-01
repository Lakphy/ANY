import Foundation
import Testing
@testable import ANY

struct MacInformationTests {
    @Test("macOS 27 pack BatteryData supplies capacity and temperature, and Amperage supplies current")
    func batteryUnits() {
        let profile: ProfileReport = ["SPPowerDataType": [[
            "_name": "spbattery_information",
            "sppower_battery_charge_info": ["sppower_battery_state_of_charge": 52]
        ]]]
        let packData: ProfileRecord = [
            "DesignCapacity": NSNumber(value: 6000),
            "AppleRawMaxCapacity": NSNumber(value: 5000),
            "Temperature": NSNumber(value: 3050)
        ]
        let pack: ProfileRecord = ["BatteryData": packData]
        let cards = MacInfoReport.battery(profile, registry: [
            "MaxCapacity": 100, "CurrentCapacity": 52, "TimeRemaining": NSNumber(value: 65535),
            "Amperage": NSNumber(value: UInt32.max - 499), "Voltage": NSNumber(value: 12100),
            "AppleSmartBatteryPack": pack
        ])
        let fields = Dictionary(uniqueKeysWithValues: cards.flatMap(\.rows).map { ($0.label, $0.value) })
        #expect(fields["电量"] == "52%")
        #expect(fields["设计容量"] == "6000 mAh")
        #expect(fields["满充容量"] == "5000 mAh")
        #expect(fields["温度"] == "30.5 °C")
        #expect(fields["剩余容量"] == nil)
        #expect(fields["预计剩余时间"] == nil)
        #expect(fields["瞬时电流"] == "-500 mA")
        #expect(fields["电压"] == "12.100 V")
    }

    @Test("A desktop without a battery can still report its power source")
    func noBattery() {
        let cards = MacInfoReport.battery(["SPPowerDataType": [[
            "_name": "sppower_ac_charger_information", "sppower_ac_charger_watts": "96"
        ]]], registry: [:])
        #expect(cards.flatMap(\.rows).contains { $0.value == "系统未检测到" })
        #expect(cards.flatMap(\.rows).contains { $0.value == "96 W" })
    }

    @Test("Displays retain their GPU association, including multiple screens on one GPU")
    func multipleDisplays() {
        let cards = MacInfoReport.displays(["SPDisplaysDataType": [
            ["_name": "GPU A", "spdisplays_ndrvs": [["_name": "Panel"], ["_name": "Monitor"]]],
            ["_name": "GPU B", "spdisplays_ndrvs": [["_name": "Projector"]]]
        ]])
        #expect(cards.map(\.title) == ["Panel", "Monitor", "Projector"])
        #expect(cards.compactMap { $0.rows.first { $0.label == "图形处理器" }?.value } == ["GPU A", "GPU A", "GPU B"])
    }

    @Test("USB hubs retain nested peripherals and do not imply a count of physical ports")
    func nestedUSB() {
        let cards = MacInfoReport.ports(["SPUSBHostDataType": [[
            "_name": "USB Bus", "_items": [["_name": "Hub", "_items": [["_name": "Keyboard"]]]]
        ]]])
        #expect(cards.map(\.title) == ["USB Bus", "Hub", "Keyboard"])
        #expect(cards.last?.rows.first { $0.label == "上级设备" }?.value == "Hub")
    }

    @Test("Category search finds hardware terms independently of the displayed category name")
    @MainActor func searchCategories() async {
        let source = MacInformationSource()
        for (term, expected) in [("DNS", "network"), ("循环", "battery"), ("Metal", "chip"), ("雷雳", "ports")] {
            let sections = await source.sections(for: SearchQuery(raw: term))
            #expect(sections.first?.items.first?.id == expected)
        }
    }

    @Test("Short hardware tokens stay on the category page and off the root command")
    @MainActor func rootCommandSkipsBroadKeywords() async {
        let services = makeIsolatedServices()
        let host = SpyExtensionHost()
        let ext = MacInformationExtension()
        ext.activate(context: ExtensionContext(extensionID: ext.manifest.id, services: services, host: host))
        let keywords = services.capabilities.command(qualifiedID: "mac-information/open")?.descriptor.keywords ?? []
        for term in ["IP", "SD", "CPU", "GPU", "RAM", "USB", "DNS"] {
            #expect(!keywords.contains(term))
        }
        #expect(keywords.contains("网络"))
        #expect(keywords.contains("网关"))

        let engine = SearchEngine(
            capabilities: services.capabilities,
            commands: services.commands,
            usage: UsageStore(defaults: services.defaults)
        )
        for term in ["IP", "SD", "CPU", "GPU", "RAM", "USB", "DNS"] {
            let sections = await engine.sections(for: SearchQuery(raw: term))
            #expect(!sections.flatMap(\.items).map(\.id).contains("mac-information/open"))
        }

        services.commands.setAlias("ip", for: "mac-information/open", default: nil)
        let aliasMatch = await engine.sections(for: SearchQuery(raw: "IP"))
        #expect(aliasMatch.flatMap(\.items).first?.id == "mac-information/open")
    }

    @Test("A Wi-Fi service without a readable interface still shows that link details are unavailable")
    func wifiLinkUnavailable() {
        let cards = MacInfoReport.network(["SPNetworkDataType": [[
            "_name": "Wi-Fi",
            "type": "AirPort",
            "interface": "no-such-interface"
        ]]])
        let rows = cards.first { $0.title == "Wi-Fi" }?.rows ?? []
        #expect(rows.contains { $0.label == "链路信息" && $0.value == "无法获取" })
    }
}
