import Foundation

nonisolated extension MacInfoReport {
    static func bluetooth(_ report: ProfileReport) -> [MacInfoCard] {
        var cards: [MacInfoCard] = []
        for item in report["SPBluetoothDataType"] ?? [] {
            let controller = item.record("controller_properties")
            let connected = item.children("device_connected")
            cards.append(MacInfoCard("蓝牙控制器", [
                ("状态", localized(controller.field("controller_state"), reporter: "SPBluetooth")),
                ("芯片", controller.field("controller_chipset")), ("总线", controller.field("controller_transport")),
                ("固件", controller.field("controller_firmwareVersion")), ("蓝牙地址", controller.field("controller_address")),
                ("已连接设备", String(connected.reduce(0) { $0 + $1.count }))
            ]))
            for entry in connected {
                for name in entry.keys.sorted() {
                    let device = entry.record(name)
                    cards.append(MacInfoCard(name, [
                        ("类型", localized(device.field("device_minorType"), reporter: "SPBluetooth")),
                        ("地址", device.field("device_address")), ("固件", device.field("device_firmwareVersion")),
                        ("信号强度", device.field("device_rssi").map { "\($0) dBm" }),
                        ("电量", device.field("device_batteryLevelMain")), ("左耳电量", device.field("device_batteryLevelLeft")),
                        ("右耳电量", device.field("device_batteryLevelRight")), ("充电盒电量", device.field("device_batteryLevelCase"))
                    ]))
                }
            }
        }
        return cards
    }

    static func audio(_ report: ProfileReport) -> [MacInfoCard] {
        (report["SPAudioDataType"] ?? []).flatMap { group in
            group.children().map { device in
                func value(_ key: String) -> String? { localized(device.field(key), reporter: "SPAudio") }
                return MacInfoCard(device.field("_name") ?? "音频设备", [
                    ("连接方式", value("coreaudio_device_transport")),
                    ("默认输入", value("coreaudio_default_audio_input_device")),
                    ("默认输出", value("coreaudio_default_audio_output_device")),
                    ("输入声道", device.field("coreaudio_device_input")), ("输出声道", device.field("coreaudio_device_output")),
                    ("采样率", device.field("coreaudio_device_srate").map { "\($0) Hz" }),
                    ("输入源", value("coreaudio_input_source")), ("输出源", value("coreaudio_output_source")),
                    ("制造商", device.field("coreaudio_device_manufacturer"))
                ])
            }
        }
    }
}
