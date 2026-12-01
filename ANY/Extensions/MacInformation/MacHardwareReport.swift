import Foundation
import IOKit

nonisolated extension MacInfoReport {
    static func overview(_ report: ProfileReport) -> [MacInfoCard] {
        let hardware = report["SPHardwareDataType"]?.first ?? [:]
        let software = report["SPSoftwareDataType"]?.first ?? [:]
        let uptime = Int(ProcessInfo.processInfo.systemUptime) / 60
        return [
            MacInfoCard(hardware.field("machine_name") ?? "本机", [
                ("芯片", hardware.field("chip_type") ?? hardware.field("cpu_type")),
                ("内存", hardware.field("physical_memory")),
                ("机型标识符", hardware.field("machine_model")),
                ("型号", hardware.field("model_number")),
                ("序列号", hardware.field("serial_number"))
            ]),
            MacInfoCard("系统", [
                ("macOS", software.field("os_version")),
                ("内核", software.field("kernel_version")),
                ("启动卷", software.field("boot_volume")),
                ("运行时间", "\(uptime / 1440) 天 \(uptime / 60 % 24) 小时 \(uptime % 60) 分钟"),
                ("系统固件", hardware.field("boot_rom_version")),
                ("启动加载器", hardware.field("os_loader_version")),
                ("系统完整性保护", localized(software.field("system_integrity"), reporter: "SPOS"))
            ])
        ]
    }

    /// Reporter bundles translate Apple's value tokens (including new display and bus models).
    /// Device names supplied directly by the hardware pass through as supplied.
    static func localized(_ value: String?, reporter: String) -> String? {
        guard let value else { return nil }
        let bundle = Bundle(path: "/System/Library/SystemProfiler/\(reporter)Reporter.spreporter")
        return bundle?.localizedString(forKey: value, value: value, table: nil,
                                       localizations: [Locale.Language(identifier: "zh-Hans")]) ?? value
    }

    private static func sysNumber(_ name: String) -> Int? {
        var size = MemoryLayout<UInt64>.size
        var value: UInt64 = 0
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return Int(exactly: value)
    }

    private static func sysString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }

    static func chip(_ report: ProfileReport) -> [MacInfoCard] {
        let hardware = report["SPHardwareDataType"]?.first ?? [:]
        var cards = [MacInfoCard(hardware.field("chip_type") ?? hardware.field("cpu_type") ?? "CPU", [
            ("架构", sysNumber("hw.optional.arm64") == 1 ? "arm64" : sysString("hw.machine")),
            ("物理核心", sysNumber("hw.physicalcpu").map(String.init)),
            ("逻辑核心", sysNumber("hw.logicalcpu").map(String.init)),
            ("处理器速度", hardware.field("current_processor_speed")),
            ("缓存行", sysNumber("hw.cachelinesize").map { "\($0) B" })
        ])]
        for level in 0..<(sysNumber("hw.nperflevels") ?? 0) {
            let prefix = "hw.perflevel\(level)."
            let name = sysString(prefix + "name")
            let title = ["Efficiency": "能效核心", "Performance": "性能核心", "Super": "超级核心"][name ?? ""] ?? name
            func cache(_ key: String) -> String? {
                sysNumber(prefix + key).map { "\($0 / 1024) KiB" }
            }
            cards.append(MacInfoCard(title ?? "核心组 \(level + 1)", [
                ("核心数", sysNumber(prefix + "physicalcpu").map(String.init)),
                ("一级指令缓存", cache("l1icachesize")), ("一级数据缓存", cache("l1dcachesize")),
                ("二级缓存", cache("l2cachesize")),
                ("共享 L2 核心数", sysNumber(prefix + "cpusperl2").map(String.init))
            ]))
        }
        for gpu in report["SPDisplaysDataType"] ?? [] {
            cards.append(MacInfoCard("图形处理器", [
                ("型号", gpu.field("sppci_model") ?? gpu.field("_name")),
                ("GPU 核心", gpu.field("sppci_cores")),
                ("显存", gpu.field("spdisplays_vram") ?? gpu.field("spdisplays_vram_shared")),
                ("Metal 支持", localized(gpu.field("spdisplays_mtlgpufamilysupport") ?? gpu.field("spdisplays_metalfamily"), reporter: "SPDisplays"))
            ]))
        }
        for memory in report["SPMemoryDataType"] ?? [] {
            cards.append(MacInfoCard("内存", [
                ("总容量", memory.field("SPMemoryDataType") ?? hardware.field("physical_memory")),
                ("类型", memory.field("dimm_type")), ("制造商", memory.field("dimm_manufacturer"))
            ]))
            for slot in memory.children() {
                cards.append(MacInfoCard(slot.field("_name") ?? "内存插槽", [
                    ("容量", slot.field("dimm_size")), ("类型", slot.field("dimm_type")),
                    ("速率", slot.field("dimm_speed")), ("制造商", slot.field("dimm_manufacturer"))
                ]))
            }
        }
        return cards
    }

    static func smartBattery() -> ProfileRecord {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return [:] }
        defer { IOObjectRelease(service) }
        var record = registryProperties(service)
        // macOS 27 keeps temperature and milliamp-hour capacities on the pack, not the parent node.
        if let pack = descendant(service, named: "AppleSmartBatteryPack", depth: 4) {
            defer { IOObjectRelease(pack) }
            record["AppleSmartBatteryPack"] = registryProperties(pack)
        }
        return record
    }

    private static func registryProperties(_ entry: io_registry_entry_t) -> ProfileRecord {
        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(entry, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS
        else { return [:] }
        return properties?.takeRetainedValue() as? ProfileRecord ?? [:]
    }

    /// Caller owns the returned entry. Searches the service plane a few levels down.
    private static func descendant(_ root: io_registry_entry_t, named name: String, depth: Int) -> io_registry_entry_t? {
        guard depth > 0 else { return nil }
        var iterator: io_iterator_t = 0
        let status = kIOServicePlane.withCString { plane in
            IORegistryEntryGetChildIterator(root, plane, &iterator)
        }
        guard status == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        while true {
            let child = IOIteratorNext(iterator)
            if child == 0 { return nil }
            if entryName(child) == name {
                releaseRest(of: iterator)
                return child
            }
            if let nested = descendant(child, named: name, depth: depth - 1) {
                IOObjectRelease(child)
                releaseRest(of: iterator)
                return nested
            }
            IOObjectRelease(child)
        }
    }

    private static func releaseRest(of iterator: io_iterator_t) {
        while true {
            let extra = IOIteratorNext(iterator)
            if extra == 0 { return }
            IOObjectRelease(extra)
        }
    }

    private static func entryName(_ entry: io_registry_entry_t) -> String {
        var name = [CChar](repeating: 0, count: 128)
        guard IORegistryEntryGetName(entry, &name) == KERN_SUCCESS else { return "" }
        return String(cString: name)
    }

    static func battery(_ report: ProfileReport, registry: ProfileRecord) -> [MacInfoCard] {
        let records = report["SPPowerDataType"] ?? []
        let battery = records.first { $0.field("_name") == "spbattery_information" } ?? [:]
        let charge = battery.record("sppower_battery_charge_info")
        let health = battery.record("sppower_battery_health_info")
        let model = battery.record("sppower_battery_model_info")
        let charger = records.first { $0.field("_name") == "sppower_ac_charger_information" } ?? [:]
        let packData = registry.record("AppleSmartBatteryPack").record("BatteryData")
        let raw = registry.record("BatteryData")
        func capacity(_ key: String) -> String? {
            (packData.field(key) ?? raw.field(key) ?? registry.field(key)).map { "\($0) mAh" }
        }
        func reading(_ key: String) -> NSNumber? {
            (packData[key] as? NSNumber) ?? (raw[key] as? NSNumber) ?? (registry[key] as? NSNumber)
        }
        let remaining = registry["TimeRemaining"] as? NSNumber
        let charging = charge.field("sppower_battery_is_charging") ?? registry.field("IsCharging")
        let level = charge.field("sppower_battery_state_of_charge")
        let current = reading("InstantAmperage") ?? reading("Amperage")
        var cards = [MacInfoCard("电池状态", [
            ("电量", level.map { "\($0)%" }),
            ("电源", (registry["ExternalConnected"] as? Bool).map { $0 ? "外接电源" : "电池供电" }),
            ("充电中", yesNo(charging)), ("已充满", yesNo(charge.field("sppower_battery_fully_charged"))),
            (yesNo(charging) == "是" ? "预计充满" : "预计剩余时间", remaining.flatMap { (1..<65535).contains($0.intValue) ? "\($0) 分钟" : nil })
        ]), MacInfoCard("健康与容量", [
            ("健康状况", localized(health.field("sppower_battery_health"), reporter: "SPPower")),
            ("最大容量", health.field("sppower_battery_health_maximum_capacity")),
            ("循环次数", health.field("sppower_battery_cycle_count") ?? registry.field("CycleCount")),
            ("设计容量", capacity("DesignCapacity")), ("满充容量", capacity("AppleRawMaxCapacity")),
            ("剩余容量", capacity("AppleRawCurrentCapacity"))
        ]), MacInfoCard("电池读数", [
            ("电压", (registry["Voltage"] as? NSNumber).map { String(format: "%.3f V", $0.doubleValue / 1000) }),
            ("瞬时电流", current.map { "\($0.int32Value) mA" }),
            ("温度", reading("Temperature").map { String(format: "%.1f °C", $0.doubleValue / 100) }),
            ("设备名称", model.field("sppower_battery_device_name")),
            ("固件版本", model.field("sppower_battery_firmware_version")),
            ("硬件版本", model.field("sppower_battery_hardware_revision"))
        ])]
        if battery.isEmpty && registry.isEmpty && !records.isEmpty {
            cards.insert(MacInfoCard("电池状态", [("内置电池", "系统未检测到")]), at: 0)
        }
        let adapter = registry.record("AdapterDetails")
        cards.append(MacInfoCard("电源适配器", [
            ("已连接", yesNo(charger.field("sppower_battery_charger_connected"))),
            ("报告功率", (charger.field("sppower_ac_charger_watts") ?? adapter.field("Watts")).map { "\($0) W" }),
            ("输出电压", (adapter["AdapterVoltage"] as? NSNumber).map { String(format: "%.1f V", $0.doubleValue / 1000) }),
            ("输出电流", (adapter["Current"] as? NSNumber).map { String(format: "%.2f A", $0.doubleValue / 1000) }),
            ("名称", charger.field("sppower_ac_charger_name")), ("制造商", charger.field("sppower_ac_charger_manufacturer"))
        ]))
        return cards
    }
}
