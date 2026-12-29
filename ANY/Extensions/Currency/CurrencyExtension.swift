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
            switch CurrencyQuery.resolve(explicit: nil, preference: preference.value) {
            case .code(let target):
                let source = target == "USD" ? "EUR" : "USD"
                return .setQuery("\(source)/\(target)")
            case .unsupportedDevice:
                return .setQuery("USD/EUR")
            }
        })
        context.capabilities.registerCardProvider(id: "convert", manifest: manifest) { [self] query in
            guard let parsed = await CurrencyQuery.recognize(query.text) else { return [] }
            let card = CurrencyCard(query: parsed, preference: preference, service: service)
            return [ResultItem(
                id: "conversion",
                title: manifest.title,
                decisionTitle: "汇率转换 · \(parsed.amount) \(parsed.source) → \(parsed.target ?? "默认币种")",
                icon: manifest.icon,
                kind: .instant(score: 1000),
                actions: [ItemAction("设置默认币种", systemImage: "gearshape") { context in
                    context.host.openSettings(extensionID: "currency")
                    return .keepOpen
                }],
                card: AnyView(card.id(parsed)),
                isInteractive: true
            )]
        }
    }

    func makeSettingsView(context: SettingsContext) -> AnyView? {
        AnyView(Section {
            Picker("默认目标币种", selection: Bindable(preference).value) {
                Text(CurrencyQuery.followDeviceLabel()).tag("")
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
