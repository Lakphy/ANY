import SwiftUI

final class WeatherExtension: ANYExtension {
    let manifest = ExtensionManifest(
        id: "weather",
        title: "天气",
        subtitle: "在搜索框查看城市或当前位置的预报",
        icon: .symbol("cloud.sun")
    )
    private let preference: Preference<String>
    private let service: WeatherService

    init(storage: ExtensionStorage = ExtensionStorage(extensionID: "weather"), service: WeatherService = WeatherService()) {
        preference = storage.preference("temperatureUnit", default: "")
        self.service = service
    }

    func activate(context: ExtensionContext) {
        context.capabilities.register(command: CommandDescriptor(
            id: "open",
            title: manifest.title,
            subtitle: "weather in London，或「北京天气」",
            icon: manifest.icon,
            keywords: ["weather", "forecast", "天气", "气温"]
        ) { _ in
            .setQuery("天气 ")
        })
        context.capabilities.register(instantProvider: InstantAnswerProvider(id: "forecast", mode: .fast) { [self] query in
            guard let parsed = WeatherQuery.parse(query.text) else { return [] }
            return [ResultItem(
                id: "forecast",
                title: manifest.title,
                subtitle: query.text,
                icon: manifest.icon,
                kind: .instant(score: 1000),
                actions: [ItemAction("设置温度单位", systemImage: "gearshape") { context in
                    context.host.openSettings(extensionID: "weather")
                    return .keepOpen
                }],
                card: AnyView(WeatherCard(query: parsed, preference: preference, service: service).id(parsed)),
                isInteractive: true
            )]
        })
    }

    func makeSettingsView(context: SettingsContext) -> AnyView? {
        AnyView(Section {
            Picker("温度单位", selection: Bindable(preference).value) {
                Text("跟随设备地区").tag("")
                Text("摄氏").tag("celsius")
                Text("华氏").tag("fahrenheit")
            }
        } footer: {
            Text("输入 weather in London、weather here、weather in 4 hours、humidity in paris，或「北京天气」。风力单位写在查询里，例如 wind in paris in km/h。「这里」需要定位权限。天气数据来自 Open-Meteo（CC BY 4.0），城市名来自 GeoNames。")
        })
    }
}
