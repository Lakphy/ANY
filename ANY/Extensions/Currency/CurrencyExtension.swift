import SwiftUI

final class CurrencyExtension: ANYExtension {
    let manifest = ExtensionManifest(
        id: "currency",
        title: "汇率转换",
        subtitle: "在搜索框换算金额或查看货币对",
        icon: .symbol("arrow.left.arrow.right")
    )
    private let preference: Preference<String>
    private let service: ExchangeRateService

    init(storage: ExtensionStorage = ExtensionStorage(extensionID: "currency")) {
        preference = storage.preference("targetCurrency", default: "")
        service = ExchangeRateService(storage: storage)
    }

    func activate(context: ExtensionContext) {
        context.capabilities.register(command: CommandDescriptor(
            id: "open",
            title: manifest.title,
            subtitle: "输入 123USD 或 USD/CNY",
            icon: manifest.icon,
            keywords: ["currency", "exchange rate", "外汇"]
        ) { [preference] _ in
            let target = CurrencyQuery.defaultTarget(preference: preference.value)
            let source = target == "USD" ? "EUR" : "USD"
            return .setQuery("\(source)/\(target)")
        })
        context.capabilities.register(instantProvider: InstantAnswerProvider(id: "convert", mode: .fast) { [self] query in
            guard let parsed = CurrencyQuery.parse(query.text) else { return [] }
            let card = CurrencyCard(query: parsed, preference: preference, service: service)
            return [ResultItem(
                id: "conversion",
                title: manifest.title,
                icon: manifest.icon,
                kind: .instant(score: 1000),
                actions: [ItemAction("设置默认币种", systemImage: "gearshape") { context in
                    context.host.openSettings(extensionID: "currency")
                    return .keepOpen
                }],
                card: AnyView(card.id(parsed)),
                isInteractive: true
            )]
        })
    }

    func makeSettingsView(context: SettingsContext) -> AnyView? {
        AnyView(Section {
            Picker("默认目标币种", selection: Bindable(preference).value) {
                Text("跟随设备地区（\(CurrencyQuery.defaultTarget(preference: ""))）").tag("")
                CurrencyOptions()
            }
        } footer: {
            Text("输入 123USD 换算为默认币种，或输入 USD/CNY 查看汇率。也可以在结果卡片中切换本次换算的目标币种。")
        })
    }
}

struct CurrencyOptions: View {
    var body: some View {
        ForEach(CurrencyQuery.codes, id: \.self) { code in
            Text(verbatim: "\(code) · \(Locale.autoupdatingCurrent.localizedString(forCurrencyCode: code) ?? code)").tag(code)
        }
    }
}
