import CoreGraphics
import CoreWLAN
import Foundation
import SystemConfiguration

nonisolated extension MacInfoReport {
    static func displays(_ report: ProfileReport) -> [MacInfoCard] {
        (report["SPDisplaysDataType"] ?? []).flatMap { gpu in
            gpu.children("spdisplays_ndrvs").map { screen in
                func displayValue(_ key: String) -> String? {
                    localized(screen.field(key), reporter: "SPDisplays")
                }
                let id = screen.field("_spdisplays_displayID").flatMap { UInt32($0, radix: 16) }
                let size = id.flatMap { CGDisplayIsOnline($0) != 0 ? CGDisplayScreenSize($0) : nil }
                let dimensions = size.flatMap { size in
                    size.width > 0 && size.height > 0 ? String(format: "%.0f × %.0f mm", size.width, size.height) : nil
                }
                return MacInfoCard(screen.field("_name") ?? "显示器", [
                    ("面板类型", displayValue("spdisplays_display_type")),
                    ("像素分辨率", screen.field("_spdisplays_pixels") ?? displayValue("spdisplays_pixelresolution")),
                    ("当前显示模式", screen.field("_spdisplays_resolution") ?? screen.field("spdisplays_resolution")),
                    ("刷新率", screen.field("spdisplays_refresh-rate")),
                    ("屏幕尺寸", dimensions),
                    ("连接方式", displayValue("spdisplays_connection_type")),
                    ("主显示器", yesNo(screen.field("spdisplays_main"))),
                    ("在线", yesNo(screen.field("spdisplays_online"))),
                    ("镜像", displayValue("spdisplays_mirror")),
                    ("自动亮度", yesNo(screen.field("spdisplays_ambient_brightness"))),
                    ("图形处理器", gpu.field("sppci_model") ?? gpu.field("_name"))
                ])
            }
        }
    }

    static func ports(_ report: ProfileReport) -> [MacInfoCard] {
        var cards: [MacInfoCard] = []
        func thunderbolt(_ device: ProfileRecord, parent: String?) {
            let title = localized(device.field("_name"), reporter: "SPThunderbolt") ?? "雷雳设备"
            cards.append(MacInfoCard(title, [
                ("上级设备", parent), ("设备名称", device.field("device_name_key")),
                ("制造商", device.field("vendor_name_key")), ("设备修订版", device.field("device_revision_key"))
            ]))
            for key in device.keys.sorted() where key.hasPrefix("receptacle_") && key.hasSuffix("_tag") {
                let port = device.record(key)
                let number = port.field("receptacle_id_key") ?? ""
                cards.append(MacInfoCard("雷雳端口 \(number)", [
                    ("所属设备", title),
                    ("连接状态", localized(port.field("receptacle_status_key"), reporter: "SPThunderbolt")),
                    ("链路速率", port.field("current_speed_key")?.replacingOccurrences(of: "Up to ", with: "最高 "))
                ]))
            }
            for child in device.children() { thunderbolt(child, parent: title) }
        }
        func usb(_ device: ProfileRecord, parent: String?) {
            let title = device.field("_name") ?? "USB 设备"
            cards.append(MacInfoCard(title, [
                ("上级设备", parent), ("连接方式", localized(device.field("USBKeyHardwareType"), reporter: "SPUSBHost")),
                ("位置 ID", device.field("USBKeyLocationID")),
                ("驱动", device.field("Driver") ?? device.field("USBControllerKeyDriverClass")),
                ("供应商", device.field("USBDeviceKeyVendorName")),
                ("供应商 ID", device.field("USBDeviceKeyVendorID")), ("产品 ID", device.field("USBDeviceKeyProductID")),
                ("版本", device.field("USBDeviceKeyProductVersion")), ("链路速率", device.field("USBDeviceKeyLinkSpeed")),
                ("分配功率", device.field("USBDeviceKeyPowerAllocation")),
                ("下级设备数", String(device.children().count))
            ]))
            for child in device.children() { usb(child, parent: title) }
        }
        for bus in report["SPThunderboltDataType"] ?? [] { thunderbolt(bus, parent: nil) }
        for bus in report["SPUSBHostDataType"] ?? [] { usb(bus, parent: nil) }
        for reader in report["SPCardReaderDataType"] ?? [] {
            cards.append(MacInfoCard("读卡器", [
                ("设备名称", localized(reader.field("_name"), reporter: "SPCardReader")),
                ("设备 ID", reader.field("spcardreader_device-id")),
                ("链路宽度", localized(reader.field("spcardreader_link-width"), reporter: "SPCardReader")),
                ("链路速率", localized(reader.field("spcardreader_link-speed"), reporter: "SPCardReader"))
            ]))
        }
        return cards
    }

    static func network(_ report: ProfileReport) -> [MacInfoCard] {
        let store = SCDynamicStoreCreate(nil, "ANY Mac Information" as CFString, nil, nil)
        func global(_ entity: String) -> ProfileRecord {
            guard let store else { return [:] }
            let key = SCDynamicStoreKeyCreateNetworkGlobalEntity(nil, kSCDynamicStoreDomainState, entity as CFString)
            return SCDynamicStoreCopyValue(store, key) as? ProfileRecord ?? [:]
        }
        let v4 = global("IPv4")
        let v6 = global("IPv6")
        var cards = [MacInfoCard("默认路由", [
            ("IPv4 接口", v4.field("PrimaryInterface")), ("IPv4 网关", v4.field("Router")),
            ("IPv6 接口", v6.field("PrimaryInterface")), ("IPv6 网关", v6.field("Router")),
            ("DNS 服务器", global("DNS").field("ServerAddresses"))
        ])]
        let services = report["SPNetworkDataType"] ?? []
        // Put interfaces with assigned addresses ahead of inactive, configured services.
        func hasAddress(_ entry: ProfileRecord) -> Bool {
            entry.record("IPv4").field("Addresses") != nil || entry.record("IPv6").field("Addresses") != nil
        }
        for service in services.filter(hasAddress) + services.filter({ !hasAddress($0) }) {
            let ipv4 = service.record("IPv4")
            let ipv6 = service.record("IPv6")
            let ethernet = service.record("Ethernet")
            let type = service.field("type")
            let interfaceName = service.field("interface")
            var fields: [(String, String?)] = [
                ("接口", interfaceName), ("类型", type == "AirPort" ? "Wi-Fi" : type),
                ("IPv4 地址", ipv4.field("Addresses")), ("子网掩码", ipv4.field("SubnetMasks")),
                ("IPv4 配置", ipv4.field("ConfigMethod")), ("网关", ipv4.field("Router")),
                ("IPv6 地址", ipv6.field("Addresses")), ("IPv6 配置", ipv6.field("ConfigMethod")),
                ("DNS 服务器", service.record("DNS").field("ServerAddresses")),
                ("MAC 地址", ethernet.field("MAC Address")), ("介质", ethernet.field("MediaSubType"))
            ]
            if type == "AirPort" {
                fields += wifiLinkFields(interfaceName: interfaceName)
            }
            cards.append(MacInfoCard(service.field("_name") ?? "网络服务", fields))
        }
        return cards
    }

    /// Channel and RSSI need location permission. When CoreWLAN cannot read them, keep a row
    /// instead of omitting the whole link block.
    static func wifiLinkFields(interfaceName: String?) -> [(String, String?)] {
        let unavailable = "无法获取"
        guard let interfaceName,
              let wifi = CWWiFiClient.shared().interface(withName: interfaceName),
              let channel = wifi.wlanChannel() else {
            return [("链路信息", unavailable)]
        }
        let rssi = wifi.rssiValue()
        let noise = wifi.noiseMeasurement()
        let transmitRate = wifi.transmitRate()
        return [
            ("信道", String(channel.channelNumber)),
            ("信号强度", rssi < 0 ? "\(rssi) dBm" : unavailable),
            ("噪声", noise < 0 ? "\(noise) dBm" : unavailable),
            ("发送速率", transmitRate > 0 ? "\(transmitRate.formatted()) Mb/s" : unavailable)
        ]
    }

    static func storage(_ report: ProfileReport) -> [MacInfoCard] {
        (report["SPStorageDataType"] ?? []).map { volume in
            let drive = volume.record("physical_drive")
            return MacInfoCard(volume.field("_name") ?? "存储卷", [
                ("容量", bytes((volume["size_in_bytes"] as? NSNumber)?.int64Value)),
                ("可用空间", bytes((volume["free_space_in_bytes"] as? NSNumber)?.int64Value)),
                ("文件系统", volume.field("file_system")), ("挂载点", volume.field("mount_point")),
                ("设备号", volume.field("bsd_name")), ("可写入", yesNo(volume.field("writable"))),
                ("物理设备", drive.field("device_name")), ("总线协议", drive.field("protocol")),
                ("内置磁盘", yesNo(drive.field("is_internal_disk"))),
                ("S.M.A.R.T.", localized(drive.field("smart_status"), reporter: "SPStorage"))
            ])
        }
    }
}
