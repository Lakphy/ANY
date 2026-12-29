import SwiftUI

final class CurrencyExtension: ANYExtension {
    let manifest = ExtensionManifest(
        id: "currency",
        title: "汇率转换",
        subtitle: "在搜索框换算金额或查看货币对",
        icon: .symbol("arrow.left.arrow.right")
    )
    private let storage: ExtensionStorage
    private let preference: Preference<String>
    private let service: ExchangeRateService

    init(storage: ExtensionStorage = ExtensionStorage(extensionID: "currency")) {
        self.storage = storage
        preference = storage.preference("targetCurrency", default: "")
        service = ExchangeRateService(storage: storage)
    }

    func activate(context: ExtensionContext) {
        context.capabilities.register(command: CommandDescriptor(
            id: "open",
            title: manifest.title,
            subtitle: "编辑金额、切换币种和查看汇率走势",
            icon: manifest.icon,
            keywords: ["currency", "exchange rate", "外汇"]
        ) { [preference, storage, service] _ in
            let target = CurrencyQuery.defaultTarget(preference: preference.value) ?? "EUR"
            let query = CurrencyQuery(amount: 1, source: target == "USD" ? "EUR" : "USD", target: target, isUnitRate: true)
            let editor = CurrencyEditor(query: query, preference: preference)
            return .push(CurrencyWorkspace.page(editor: editor, service: service, storage: storage))
        })
        context.capabilities.registerCardProvider(id: "convert", manifest: manifest) { [self] query in
            guard let parsed = await CurrencyQuery.recognize(query.text) else { return [] }
            let editor = CurrencyEditor(query: parsed, preference: preference)
            let card = CurrencyCard(editor: editor, service: service)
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
                isInteractive: true,
                selectionOutput: { editor.resultText },
                expandedPage: { [service, storage] in
                    CurrencyWorkspace.page(editor: editor, service: service, storage: storage)
                }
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
            Text("输入 123USD 换算为默认币种，或输入 USD/CNY 查看汇率。在卡片中可编辑任一金额或输入算式，切换币种只对本次换算生效。")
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
