import Foundation
import Testing
@testable import ANY

struct MacInformationTests {
    @Test("Battery capacity units, signed discharge current and unavailable time remain distinct")
    func batteryUnits() {
        let profile: ProfileReport = ["SPPowerDataType": [[
            "_name": "spbattery_information",
            "sppower_battery_charge_info": ["sppower_battery_state_of_charge": 52]
        ]]]
        let cards = MacInfoReport.battery(profile, registry: [
            "MaxCapacity": 100, "CurrentCapacity": 52, "TimeRemaining": 65535,
            "InstantAmperage": NSNumber(value: UInt32.max - 499), "Voltage": 12100,
            "BatteryData": ["DesignCapacity": 6000, "AppleRawMaxCapacity": 5000]
        ])
        let fields = Dictionary(uniqueKeysWithValues: cards.flatMap(\.rows).map { ($0.label, $0.value) })
        #expect(fields["电量"] == "52%")
        #expect(fields["满充容量"] == "5000 mAh")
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
}
