import SwiftUI

final class FlightExtension: ANYExtension {
    let manifest = ExtensionManifest(
        id: "flight",
        title: "航班",
        subtitle: "用航班号查看常备航线和正在广播的飞机",
        icon: .symbol("airplane")
    )
    private let service: FlightService

    init(service: FlightService = FlightService()) {
        self.service = service
    }

    func activate(context: ExtensionContext) {
        context.capabilities.register(command: CommandDescriptor(
            id: "open",
            title: manifest.title,
            subtitle: "BA1444，或 flight ba 1444",
            icon: manifest.icon,
            keywords: ["flight", "航班", "飞机"]
        ) { _ in
            .setQuery("航班 ")
        })
        context.capabilities.register(instantProvider: InstantAnswerProvider(id: "status", mode: .fast) { [self] query in
            guard let parsed = FlightQuery.parse(query.text) else { return [] }
            return [ResultItem(
                id: "status",
                title: "\(manifest.title) \(parsed.code)",
                subtitle: parsed.day.map { "查询 \($0.label)" } ?? "常备航线与实时广播",
                icon: manifest.icon,
                kind: .instant(score: 1000),
                actions: [.copy(parsed.code, title: "复制航班号")],
                card: AnyView(FlightCard(query: parsed, service: service).id(parsed)),
                isInteractive: true
            )]
        })
    }

    func makeSettingsView(context: SettingsContext) -> AnyView? {
        AnyView(Section {
            Text("输入 BA1444，或 flight ba 1444。带日期写成 AY068 tomorrow、AY068 on 19 oct 2027。")
        } footer: {
            Text("免费数据源是 adsb.lol 的呼号常备航线和正在广播的飞机，没有起飞时间、到达时间、延误，也不能按日期查询。航空公司代码来自 OpenFlights（ODbL）。代码对应多家呼号时不会猜测。")
        })
    }
}
