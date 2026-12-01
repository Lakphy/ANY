import SwiftUI

final class MacInformationExtension: ANYExtension {
    let manifest = ExtensionManifest(
        id: "mac-information", title: "Mac 信息",
        subtitle: "查看本机硬件、系统与连接状态", icon: .symbol("desktopcomputer")
    )

    /// Two- and three-letter hardware tokens stay on the category page. An exact match on the
    /// root command would outrank other launcher results.
    private static let broadRootKeywords: Set<String> = ["ip", "sd", "cpu", "gpu", "ram", "usb", "dns"]

    func activate(context: ExtensionContext) {
        let keywords = ["关于本机", "系统信息", "硬件", "system information"] + MacCategory.allCases.flatMap { category in
            [category.title] + category.keywords.filter { !Self.broadRootKeywords.contains($0.lowercased()) }
        }
        context.capabilities.register(command: CommandDescriptor(
            id: "open", title: manifest.title, subtitle: manifest.subtitle, icon: manifest.icon,
            keywords: keywords, excludedSearchTerms: Self.broadRootKeywords
        ) { _ in .push(.list(MacInformationSource())) })
    }
}

nonisolated enum MacCategory: String, CaseIterable, Sendable {
    case overview, chip, battery, displays, ports, network, storage, bluetooth, audio

    var title: String {
        switch self {
        case .overview: "整机概览"
        case .chip: "芯片与内存"
        case .battery: "电池与电源"
        case .displays: "显示器"
        case .ports: "接口与外设"
        case .network: "网络"
        case .bluetooth: "蓝牙"
        case .audio: "音频"
        case .storage: "存储"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "desktopcomputer"
        case .chip: "cpu"
        case .battery: "battery.100percent"
        case .displays: "display"
        case .ports: "cable.connector"
        case .network: "network"
        case .bluetooth: "dot.radiowaves.left.and.right"
        case .audio: "hifispeaker"
        case .storage: "internaldrive"
        }
    }

    var keywords: [String] {
        switch self {
        case .overview: ["机型", "macOS", "系统版本", "序列号", "overview"]
        case .chip: ["处理器", "核心", "缓存", "CPU", "GPU", "RAM", "Metal"]
        case .battery: ["battery", "充电", "循环", "容量", "健康", "功率"]
        case .displays: ["屏幕", "分辨率", "刷新率", "display"]
        case .ports: ["USB", "Thunderbolt", "雷雳", "雷电", "扩展坞", "读卡器", "SD"]
        case .network: ["Wi-Fi", "以太网", "IP", "DNS", "网关", "network"]
        case .bluetooth: ["Bluetooth", "耳机", "无线设备"]
        case .audio: ["audio", "扬声器", "麦克风", "声道", "采样率"]
        case .storage: ["磁盘", "卷", "SSD", "storage"]
        }
    }
}

final class MacInformationSource: ListDataSource {
    let title = "Mac 信息"
    let icon = ItemIcon.symbol("desktopcomputer")
    let showsDetail = true
    let searchPlaceholder = "搜索 Mac 信息分类…"
    private let matcher = FuzzyMatcher()

    func sections(for query: SearchQuery) async -> [ResultSection] {
        let items = MacCategory.allCases.map {
            ResultItem(id: $0.rawValue, title: $0.title, icon: .symbol($0.symbol), keywords: $0.keywords, actions: [])
        }
        let matches = query.isEmpty ? items : items.compactMap { item in
            matcher.score(query: query.text, item: item).map { (item, $0) }
        }.sorted { $0.1 > $1.1 }.map(\.0)
        return [ResultSection(id: "categories", items: matches)]
    }

    func detail(for item: ResultItem) -> AnyView? {
        MacCategory(rawValue: item.id).map { AnyView(MacInformationView(category: $0)) }
    }
}
