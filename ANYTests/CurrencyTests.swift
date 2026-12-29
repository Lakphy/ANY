import Carbon.HIToolbox
import Foundation
import SwiftUI
import Testing
@testable import ANY

@MainActor
struct CurrencyTests {
    @Test("⌘O while editing a popup amount transfers the actual field and result to the launcher")
    func expandWhileTyping() async throws {
        let services = makeIsolatedServices()
        let storage = services.storage(for: "currency")
        storage.set("CNY", forKey: "targetCurrency")
        let table = RateTable(source: .hourly, published: .now, rates: ["USD": 1, "CNY": 7, "JPY": 140])
        storage.set(table, forKey: RateSource.hourly.rawValue)
        storage.set([RateObservation(collectedAt: .now, table: table)], forKey: "hourlyHistory")
        let host = SpyExtensionHost()
        let registry = ExtensionRegistry(services: services)
        registry.register(CurrencyExtension(storage: storage))
        registry.activateEnabled(host: host)
        let popup = SelectionPopupController()
        popup.host = host
        let selection = TextSelection(text: "13,200日元（含税）", bounds: nil)
        let model = LauncherViewModel(root: SearchEngine(capabilities: services.capabilities, commands: services.commands,
                                                       usage: UsageStore(defaults: services.defaults)),
                                      usage: UsageStore(defaults: services.defaults))
        let launcher = LauncherWindowController(model: model, registry: registry,
                                                settings: AppSettings(defaults: services.defaults), onCaptureText: {})
        defer {
            popup.close(animated: false)
            launcher.hide(animated: false)
            registry.deactivateAll()
        }
        popup.show(selection, near: .zero, toolID: nil, matches: {
            await services.capabilities.matchingSelectionTools(for: selection)
        }, decide: { _ in nil })
        func fields(_ view: NSView) -> [NSTextField] {
            if let field = view as? NSTextField, field.isEditable { return [field] }
            return view.subviews.flatMap(fields)
        }
        let panel = try #require(NSApp.windows.first { $0 is SelectionPopupPanel && $0.isVisible })
        let view = try #require(panel.contentView as? NSHostingView<SelectionPopupView>)
        let deadline = ContinuousClock.now + .seconds(3)
        while view.rootView.model.session?.copyableText == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect((panel.firstResponder as? NSTextView)?.isEditable != true)
        let source = try #require(fields(view).first { $0.stringValue.contains("13") })
        #expect(panel.makeFirstResponder(source))
        let editor = try #require(source.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("800 × 3", replacementRange: editor.selectedRange())
        try await Task.sleep(for: .milliseconds(60))
        #expect(view.rootView.model.session?.copyableText?.hasPrefix("120") == true)
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
            context: nil, characters: "o", charactersIgnoringModifiers: "o", isARepeat: false, keyCode: UInt16(kVK_ANSI_O)))
        NSApp.sendEvent(key)
        #expect(!popup.isVisible && host.openedPages.count == 1)
        let page = try #require(host.openedPages.first)
        launcher.open(page)
        try await Task.sleep(for: .milliseconds(250))
        let window = try #require(NSApp.windows.first { $0 is LauncherPanel && $0.isVisible })
        let values = fields(try #require(window.contentView)).map(\.stringValue)
        #expect(values.contains("800 × 3"))
        #expect(values.contains { $0.hasPrefix("120") })
        #expect(storage.value(String.self, forKey: "targetCurrency") == "CNY")
    }

    @Test func selectedDayLoadsOnlyLatestArchiveAndHonorsInputDirection() async throws {
        let storage = makeIsolatedServices().storage(for: "currency")
        var paths: [String] = []
        let service = ExchangeRateService(storage: storage, historyFetch: { url in
            paths.append(url.lastPathComponent)
            return try Self.archiveBody(for: url)
        })
        let date = UTCClock.date(year: 2026, month: 12, day: 1, hour: 0)
        let past = try #require(try await service.archivedObservation(on: date))
        #expect(paths == ["index.json", "10.json"])
        #expect(service.cachedQuote(from: "USD", to: "CNY") == nil)
        let editor = CurrencyEditor(query: try #require(CurrencyQuery.parse("120 USD/CNY")),
                                    preference: storage.preference("targetCurrency", default: ""),
                                    locale: Locale(identifier: "en_US"))
        #expect(editor.comparison(to: "EUR", table: past.table) == "96.00")
        editor.edit("72.50", on: .target)
        #expect(editor.comparison(to: "EUR", table: past.table) == "8.00")
        #expect(editor.comparison(to: "JPY", table: past.table) == nil)
    }

    @Test func editableConversionKeepsExactInputsAndRejectsLateQuotes() throws {
        let storage = makeIsolatedServices().storage(for: "currency")
        let preference = storage.preference("targetCurrency", default: "CNY")
        let query = try #require(CurrencyQuery.parse("13,200日元（含税）"))
        let editor = CurrencyEditor(query: query, preference: preference, locale: Locale(identifier: "en_US"))
        let yen = try #require(editor.pair)
        let quote = ExchangeQuote(rate: Decimal(string: "0.05")!, table: nil)
        editor.update(quote: quote, for: yen)
        #expect(editor.resultText == "660.00 CNY")
        #expect(editor.text(for: .source) == "13,200")
        editor.edit("13,200 × 3", on: .source)
        #expect(editor.sourceAmount == 39600 && editor.resultText == "1,980.00 CNY")
        editor.edit("9.25", on: .target)
        #expect(editor.targetAmount == Decimal(string: "9.25") && editor.resultText == "185 JPY")
        editor.setSource("GBP")
        #expect(editor.sourceAmount == nil && editor.resultText == nil)
        editor.update(quote: quote, for: yen)
        #expect(editor.quote == nil)
        let pound = try #require(editor.pair)
        editor.update(quote: ExchangeQuote(rate: 10, table: nil), for: pound)
        #expect(editor.sourceAmount == Decimal(string: "0.925"))
        #expect(editor.text(for: .target) == "9.25")
        editor.swap()
        #expect(editor.source == "CNY" && editor.target == "GBP")
        #expect(editor.inputSide == .source && editor.sourceAmount == Decimal(string: "9.25"))
        editor.setTarget("EUR")
        #expect(editor.target == "EUR" && preference.value == "CNY")
        editor.edit("13200 × ", on: .source)
        #expect(editor.amount == nil && editor.resultText == nil)
        #expect(editor.text(for: .source) == "13200 × ")
        editor.reset()
        #expect(editor.pair == yen && editor.sourceAmount == 13200 && !editor.hasChanges)
        #expect(editor.quote == nil)
    }

    @Test func editableUnitRateSwapsAndPreservesAmountsAcrossRounding() throws {
        let preference = makeIsolatedServices().storage(for: "currency").preference("targetCurrency", default: "")
        let query = try #require(CurrencyQuery.parse("USD/JPY"))
        let editor = CurrencyEditor(query: query, preference: preference, locale: Locale(identifier: "en_US"))
        editor.swap()
        #expect(editor.isUnitRate && editor.source == "JPY" && editor.target == "USD")
        #expect(editor.sourceAmount == 1)
        editor.edit("1", on: .source)
        let pair = try #require(editor.pair)
        editor.update(quote: ExchangeQuote(rate: Decimal(string: "0.006")!, table: nil), for: pair)
        #expect(!editor.isUnitRate && editor.resultText == "0.01 USD")
        editor.swap()
        #expect(editor.targetAmount == 1)
        editor.swap()
        #expect(editor.sourceAmount == 1)
        editor.edit("", on: .target)
        #expect(editor.resultText == nil && editor.sourceAmount == nil)
        editor.reset()
        #expect(editor.isUnitRate && editor.sourceAmount == 1)
    }

    @Test func currencyEditorValidatesLocalizedExpressionsAndSearchesCodes() {
        func amount(_ expression: String, _ region: String = "en_US") -> Decimal? {
            CurrencyEditor.evaluate(expression, currency: "EUR", locale: Locale(identifier: region))
        }
        #expect(amount("1.234,50 × 2", "de_DE") == 2469)
        #expect(amount("−1 200,150", "fr_FR") == Decimal(string: "-1200.15"))
        #expect(amount("１２３４ × (２ + ３)") == 6170)
        #expect(amount("١٢٬٣٤٥٫٦٧ ÷ ٢", "ar_SA") == Decimal(string: "6172.835"))
        #expect(amount("9007199254740993.21") == Decimal(string: "9007199254740993.21"))
        #expect(amount("0.1 + 0.2") == Decimal(string: "0.3"))
        for invalid in ["", "1×", "1,2,3 + 1", "1/0", "3kg", "2\n+4", String(repeating: "9", count: 300)] {
            #expect(amount(invalid) == nil)
        }
        let locale = Locale(identifier: "zh_CN")
        #expect(CurrencyChooser.matches("eur", locale: locale).contains("EUR"))
        #expect(CurrencyChooser.matches("日币", locale: locale).contains("JPY"))
        #expect(CurrencyChooser.matches("€", locale: locale).contains("EUR"))
        #expect(CurrencyChooser.matches("卢布", locale: locale).contains("RUB"))
    }

    @Test func searchGrammarAndDeviceRegion() throws {
        let amount = try #require(CurrencyQuery.parse(" 123usd "))
        #expect(amount.amount == 123 && amount.source == "USD" && amount.target == nil)
        #expect(!amount.isUnitRate)
        let pair = try #require(CurrencyQuery.parse("USD / cny"))
        #expect(pair.isUnitRate && pair.amount == 1 && pair.target == "CNY")
        #expect(pair.includesTrend(to: "CNY"))
        #expect(!pair.includesTrend(to: "USD"))
        #expect(!amount.includesTrend(to: "CNY"))
        #expect(CurrencyQuery.parse("123USD/JPY")?.includesTrend(to: "JPY") == false)
        #expect(CurrencyQuery.parse("USD/USD")?.includesTrend(to: "USD") == false)
        #expect(CurrencyQuery.parse("-.25 GBP/JPY")?.amount == Decimal(string: "-0.25"))
        for text in ["USD", "1+2", "safari", "ABC/DEF", "USD/foo", "12.5.4USD", "123 USD now", "42ZZZ", "https://USD/CNY"] {
            #expect(CurrencyQuery.parse(text) == nil)
        }
        #expect(CurrencyQuery.defaultTarget(preference: "", locale: Locale(identifier: "en_CN")) == "CNY")
        #expect(CurrencyQuery.defaultTarget(preference: "invalid", locale: Locale(identifier: "zh_US")) == "USD")
        #expect(CurrencyQuery.defaultTarget(preference: "EUR", locale: Locale(identifier: "ja_JP")) == "EUR")
        #expect(Set(CurrencyQuery.codes).count == CurrencyQuery.codes.count)
    }

    @Test func wonAmountsAndGrouping() throws {
        for text in ["₩30,000", "￦３０，０００", "KRW 30,000", "30,000원", "30,000 韩元", "30,000₩"] {
            let parsed = try #require(CurrencyQuery.parse(text))
            #expect(parsed.source == "KRW" && parsed.amount == 30000)
            #expect(!parsed.isUnitRate && parsed.target == nil)
        }
        #expect(CurrencyQuery.parse("-₩30,000.50/CNY") == CurrencyQuery.parse("-30000.50 KRW/CNY"))
        #expect(CurrencyQuery.parse("₩-30,000")?.amount == -30000)
        for text in ["₩", "₩30,00", "₩30,,000", "30,000", "₩30,000USD", "₩30,000 shipping", "₩30,000/", "-₩-30,000"] {
            #expect(CurrencyQuery.parse(text) == nil)
        }
    }

    @Test func yenPricesAndTaxLabels() throws {
        let yen = try #require(CurrencyQuery.parse("13200JPY"))
        for text in ["13,200日元", "13,200日元（含税）", "13,200JPY（含税）", "13,200 日圆 (含税)", "13,200日圓（含稅）",
                     "１３，２００円（税込）", "13,200円(税込み)", "JPY 13,200（含税）"] {
            #expect(CurrencyQuery.parse(text) == yen)
        }
        #expect(CurrencyQuery.parse("13,200日元（含税）/CNY") == CurrencyQuery.parse("13200JPY/CNY"))
        for text in ["13,20日元（含税）", "13,200（含税）", "13,200日元（含税）（含税）", "13,200日元（含运费）",
                     "13,200日元（含税）起", "售价13,200日元（含税）", "USD13,200日元", "日元（含税）/CNY"] {
            #expect(CurrencyQuery.parse(text) == nil)
        }
    }

    @Test func localizedNamesAndPriceLabels() throws {
        let locale = Locale(identifier: "zh_CN")
        let cases = [
            ("13,200人民币", "CNY"), ("13,200元", "CNY"), ("13,200人民幣（離岸）", "CNH"),
            ("13,200美元", "USD"), ("13,200美金", "USD"), ("13,200欧元", "EUR"), ("13,200港币", "HKD"),
            ("13,200英镑", "GBP"), ("13,200泰铢", "THB"), ("13,200卢比", "INR"), ("13,200新台币", "TWD"),
            ("13,200日币", "JPY"), ("13,200원(부가세 포함)", "KRW"), ("13,200米ドル（税込）", "USD"),
            ("13,200 dollars", "USD"), ("13,200 yen", "JPY"), ("13,200 euros", "EUR"),
            ("13,200 USD (tax included)", "USD"), ("13,200EUR (incl. VAT)", "EUR"),
            ("13 200,00 euros TTC", "EUR"), ("13.200,00 € inkl. MwSt.", "EUR"),
            ("13.200,00 dólares estadounidenses (IVA incluido)", "USD"), ("13.200,00 € IVA inclusa", "EUR"),
            ("13 200 рублей (с НДС)", "RUB"), ("13 200 British pounds", "GBP"), ("13,200 Mexican pesos", "MXN"),
            ("13,200 บาท", "THB"), ("13,200 रुपये", "INR"), ("13,200 Vietnamese dong", "VND"),
            ("١٣٬٢٠٠ دولار (شامل الضريبة)", "USD"),
        ]
        for (text, source) in cases {
            let price = try #require(CurrencyQuery.parse(text, locale: locale), "\(text)")
            #expect(price.source == source && price.amount == 13200 && price.target == nil && !price.isUnitRate, "\(text)")
        }
        #expect(CurrencyQuery.parse("美元/人民币") == CurrencyQuery.parse("USD/CNY"))
        #expect(CurrencyQuery.parse("usd/rub") == CurrencyQuery.parse("USD/RUB"))
        #expect(CurrencyQuery.parse("100try/eur") == CurrencyQuery.parse("100TRY/EUR"))
        #expect(CurrencyQuery.parse("13,20 euros (incl. VAT)/日元") == CurrencyQuery.parse("13.20 EUR/JPY"))
    }

    @Test func everyQuotedCodeAndItsLocalizedNames() {
        for id in ["zh_CN", "zh_TW", "en_US", "ja_JP", "ko_KR"] {
            let locale = Locale(identifier: id)
            for code in CurrencyQuery.codes {
                let expected = CurrencyQuery(amount: 1200, source: code, target: nil, isUnitRate: false)
                #expect(CurrencyQuery.parse("1,200\(code)", locale: locale) == expected)
                if let name = locale.localizedString(forCurrencyCode: code) {
                    #expect(CurrencyQuery.parse("1200 \(name)", locale: locale) == expected, "\(id) \(name) → \(code)")
                }
            }
        }
    }

    @Test func internationalPriceFormats() throws {
        let cases = [
            ("US$13,200.00", "USD", "13200"), ("１３，２００．５０　ＵＳＤ", "USD", "13200.50"),
            ("13.200,00 EUR", "EUR", "13200"), ("13 200 EUR", "EUR", "13200"), ("13,20 EUR", "EUR", "13.20"),
            ("0,125 EUR", "EUR", "0.125"), ("1 234,50 €", "EUR", "1234.50"), ("1 234,50 Kč", "CZK", "1234.50"),
            ("CHF 1’234.50", "CHF", "1234.50"), ("CHF 1'234.–", "CHF", "1234"), ("€ 1.234,-", "EUR", "1234"),
            ("R$ 1.234,56", "BRL", "1234.56"), ("₹1,23,45,678.90", "INR", "12345678.90"),
            ("₹१२,३४,५६७/-", "INR", "1234567"), ("١٢٬٣٤٥٫٦٧ ر.س.‏", "SAR", "12345.67"),
            ("؜−۱۲۳٬۴۵۶ ریال", "IRR", "-123456"), ("−HK$1,200.50", "HKD", "-1200.50"),
            ("(NZ$234.50)", "NZD", "-234.50"), ("₽-1 234,50", "RUB", "-1234.50"),
            ("Rp. 15.000", "IDR", "15000"), ("10.000 ₫", "VND", "10000"), ("S/ 45.90", "PEN", "45.90"),
        ]
        for (text, source, amount) in cases {
            let price = try #require(CurrencyQuery.parse(text, locale: Locale(identifier: "zh_CN")), "\(text)")
            #expect(price.source == source && price.amount == decimal(amount), "\(text)")
        }
    }

    @Test func systemFormattedPricesRoundTrip() {
        for id in ["zh_CN", "zh_TW", "ja_JP", "ko_KR", "fr_FR", "de_DE", "de_CH", "es_PE", "pt_BR",
                   "en_IN", "sv_SE", "pl_PL", "en_ZA", "fa_IR", "ar_EG", "ar_SA", "id_ID", "vi_VN", "ne_NP"] {
            let locale = Locale(identifier: id)
            guard let code = locale.currency?.identifier else {
                Issue.record("Missing currency for \(id)")
                continue
            }
            for value: Decimal in [12345678, -1234] {
                let text = value.formatted(.currency(code: code).locale(locale))
                let expected = CurrencyQuery(amount: value, source: code, target: nil, isUnitRate: false)
                #expect(CurrencyQuery.parse(text, locale: locale) == expected, "\(id) \(text)")
            }
        }
    }

    @Test func regionalSymbolAndSeparatorDisambiguation() {
        for (text, id, expected) in [
            ("$100", "zh_CN", "USD"), ("$100", "en_CA", "CAD"), ("US$100", "en_AU", "USD"),
            ("$100 CAD", "en_US", "CAD"), ("NT$100", "en_US", "TWD"), ("HK$100", "zh_CN", "HKD"),
            ("¥100", "ja_JP", "JPY"), ("￥100", "zh_CN", "CNY"), ("CN¥100", "ja_JP", "CNY"),
            ("JP¥100", "zh_CN", "JPY"), ("¥100円", "zh_CN", "JPY"), ("¥100人民币", "ja_JP", "CNY"),
            ("¥100（税込）", "zh_CN", "JPY"), ("100 kr", "sv_SE", "SEK"), ("100 kr", "nb_NO", "NOK"),
        ] {
            #expect(CurrencyQuery.parse(text, locale: Locale(identifier: id))?.source == expected, "\(id) \(text)")
        }
        #expect(CurrencyQuery.parse("100 kr", locale: Locale(identifier: "en_US")) == nil)
        #expect(CurrencyQuery.parse("1.234 EUR", locale: Locale(identifier: "de_DE"))?.amount == 1234)
        #expect(CurrencyQuery.parse("1.234 EUR", locale: Locale(identifier: "en_US"))?.amount == decimal("1.234"))
    }

    @Test func rejectsNonPricesAndMalformedPrices() {
        for text in [
            "售价 13,200日元", "今なら500円お得", "¥1,200 起", "USD 20 shipping", "I paid $12", "($12) per person",
            "1+2", "$1 + $2", "12/3", "$10–$30", "$5$", "€10€", "￥12 USD", "USD 3 EUR", "$23 or €20",
            "USD/CNY/-", "USD1.23.-", "$10.-/-", "10 € (VAT 20%)", "100元（含税）（含税）", "100元（含运费）",
            "123,45,678 INR", "1 234'567 CHF", "12,345,67,890 INR", "1..23USD", "12,34.56 USD",
            "USD. 99", "1٬234.56 SAR", "1٢3 USD", "USD１２③", "--$4", "(-$2)", "EUR 1\n200",
            "1 cup", "2 pounds", "10 kgs", "12 ft", "100 km", "try 2", "php 8.4", "BA1444", "RM1234",
            "100%", "2026-12-31", "100", "1,234", "$", "美元", "123 BTC", "https://shop.example/$100",
        ] {
            #expect(CurrencyQuery.parse(text, locale: Locale(identifier: "zh_CN")) == nil, "\(text)")
        }
        #expect(CurrencyQuery.parse(String(repeating: "9", count: 39) + " USD") == nil)
    }

    @Test func rootSearchReturnsCurrencyCard() async {
        let services = makeIsolatedServices()
        let host = SpyExtensionHost()
        let registry = ExtensionRegistry(services: services)
        let module = CurrencyExtension(storage: services.storage(for: "currency"))
        registry.register(module)
        registry.register(CalculatorExtension(storage: services.storage(for: "calculator")))
        registry.activateEnabled(host: host)
        let engine = SearchEngine(capabilities: services.capabilities, commands: services.commands,
                                  usage: UsageStore(defaults: services.defaults))
        for text in ["123USD", "USD/CNY", "₩30,000", "13,200日元", "13,200日元（含税）", "12 345,67 €", "₹1,23,456.78"] {
            let first = await engine.sections(for: SearchQuery(raw: text)).first?.items.first
            #expect(first?.id == "currency/conversion" && first?.card != nil && first?.isInteractive == true)
        }
        #expect(await engine.sections(for: SearchQuery(raw: "12/3")).first?.items.first?.id == "calculator/result")
        registry.deactivateAll()
        #expect(await engine.sections(for: SearchQuery(raw: "123USD")).isEmpty)
    }

    @Test(arguments: [
        ("100USD", "700.00 CNY"), ("₩30,000", "150.00 CNY"),
        ("13,200日元", "660.00 CNY"), ("13,200日元（含税）", "660.00 CNY"),
    ])
    func selectedAmountRendersAndPublishesItsConversion(text: String, expected: String) async throws {
        let services = makeIsolatedServices()
        let storage = services.storage(for: "currency")
        storage.set("CNY", forKey: "targetCurrency")
        storage.set(RateTable(source: .hourly, published: .now, rates: ["USD": 1, "CNY": 7, "KRW": 1400, "JPY": 140]),
                    forKey: RateSource.hourly.rawValue)
        let host = SpyExtensionHost()
        CurrencyExtension(storage: storage).activate(context: ExtensionContext(
            extensionID: "currency", services: services, host: host
        ))
        let selection = TextSelection(text: text, bounds: nil)
        let match = try #require(await services.capabilities.matchingSelectionTools(for: selection).first)
        if text == "₩30,000" { #expect(match.decisionTitle?.contains("30000 KRW") == true) }
        let session = match.makeSession(SelectionContext(selection: selection, host: host))

        // Render at popup width without taking keyboard focus or using the system pasteboard.
        let frame = NSRect(x: -10000, y: -10000, width: SelectionPopupLayout.width, height: 240)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.contentView = NSHostingView(rootView: session.content.environment(\.locale, Locale(identifier: "en_US")))
        panel.orderBack(nil)
        defer {
            panel.orderOut(nil)
            panel.contentView = nil
        }
        let deadline = ContinuousClock.now + .seconds(3)
        while session.copyableText == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(session.copyableText == expected)
        #expect(session.actions.prefix(2).map(\.title) == ["复制结果", "粘贴到当前应用"])
    }

    @Test func providerPayloadsAndCrossRates() throws {
        let hourly = try RateSource.hourly.decode(Data(#"{"base":"USD","timestamp":50000,"rates":{"USD":1,"CNY":7.25,"EUR":0.8,"JPY":0}}"#.utf8))
        #expect(hourly.rate(from: "EUR", to: "CNY") == Decimal(string: "9.0625"))
        #expect(hourly.rate(from: "USD", to: "JPY") == nil)
        #expect(hourly.rate(from: "AUD", to: "CNY") == nil)
        let daily = try RateSource.daily.decode(Data(#"{"result":"success","base_code":"USD","time_last_update_unix":40000,"rates":{"USD":1,"CNY":7}}"#.utf8))
        #expect(daily.published == Date(timeIntervalSince1970: 40000))
        #expect(throws: (any Error).self) {
            try RateSource.daily.decode(Data(#"{"result":"error","base_code":"USD","rates":{"USD":1}}"#.utf8))
        }
    }

    @Test func sharedDownloadAndPersistentCache() async {
        let storage = makeIsolatedServices().storage(for: "currency")
        let stamp = Date.now
        var requests: [RateSource] = []
        let service = ExchangeRateService(storage: storage, now: { stamp }) { source in
            requests.append(source)
            await Task.yield()
            return RateTable(source: source, published: stamp, rates: ["USD": 1, "CNY": 7, "EUR": 0.8])
        }
        #expect(await service.quote(from: "USD", to: "USD")?.rate == 1)
        #expect(requests.isEmpty)
        async let first = service.quote(from: "USD", to: "CNY")
        async let second = service.quote(from: "EUR", to: "CNY")
        #expect(await first?.rate == 7)
        #expect(await second?.rate == 8.75)
        #expect(requests == [.hourly])
        let reopened = ExchangeRateService(storage: storage, now: { stamp }) { _ in
            Issue.record("Fresh persisted tables should serve a new search")
            throw URLError(.notConnectedToInternet)
        }
        #expect(await reopened.quote(from: "USD", to: "CNY")?.rate == 7)
    }

    @Test func fallbackFreshnessAndRecovery() async {
        let storage = makeIsolatedServices().storage(for: "currency")
        var clock = Date.now
        var available: RateSource? = .daily
        var requests: [RateSource] = []
        let service = ExchangeRateService(storage: storage, now: { clock }) { source in
            requests.append(source)
            guard source == available else { throw URLError(.notConnectedToInternet) }
            return RateTable(source: source, published: clock, rates: ["USD": 1, "CNY": 7])
        }
        #expect(await service.quote(from: "USD", to: "CNY")?.table?.source == .daily)
        #expect(requests == [.hourly, .daily])
        _ = await service.quote(from: "USD", to: "CNY")
        #expect(requests.count == 2)
        available = .hourly
        #expect(await service.quote(from: "USD", to: "CNY", retry: true)?.table?.source == .hourly)
        available = nil
        clock.addTimeInterval(86401)
        #expect(await service.quote(from: "USD", to: "CNY")?.isStale == true)
        clock.addTimeInterval(7 * 86400)
        #expect(await service.quote(from: "USD", to: "CNY") == nil)
    }

    @Test func challengePageFallsBackToDailyReference() async throws {
        let html = Data("<!DOCTYPE html><title>Just a moment...</title>".utf8)
        #expect(throws: RateLoadFailure.blocked) {
            try RateSource.hourly.interpret(status: 403, headers: [
                "Content-Type": "text/html; charset=UTF-8",
                "cf-mitigated": "challenge",
            ], data: html)
        }
        #expect(throws: RateLoadFailure.blocked) {
            try RateSource.hourly.interpret(status: 200, headers: [:], data: Data("nope".utf8))
        }
        #expect(throws: RateLoadFailure.unavailable) {
            try RateSource.daily.interpret(
                status: 200,
                headers: ["Content-Type": "application/json"],
                data: Data(#"{"result":"error","base_code":"USD","rates":{"USD":1}}"#.utf8)
            )
        }

        let storage = makeIsolatedServices().storage(for: "currency")
        let stamp = Date.now
        let service = ExchangeRateService(storage: storage, now: { stamp }) { source in
            if source == .hourly { throw RateLoadFailure.blocked }
            return RateTable(source: .daily, published: stamp, rates: ["USD": 1, "CNY": 7])
        }
        let quote = await service.quote(from: "USD", to: "CNY")
        #expect(quote?.table?.source == .daily)
        #expect(quote?.hourlyBlocked == true)
        #expect(quote?.isStale == false)
        #expect(quote?.sourceLabel == "小时源被拦截，当前为每日参考价")
    }

    @Test func hourlyFailureBacksOff() async {
        let storage = makeIsolatedServices().storage(for: "currency")
        var clock = Date.now
        var requests: [RateSource] = []
        let service = ExchangeRateService(storage: storage, now: { clock }) { source in
            requests.append(source)
            if source == .hourly { throw URLError(.notConnectedToInternet) }
            return RateTable(source: source, published: clock, rates: ["USD": 1, "CNY": 7])
        }
        let first = await service.quote(from: "USD", to: "CNY")
        #expect(first?.table?.source == .daily)
        #expect(first?.hourlyBlocked == false)
        #expect(first?.sourceLabel == "每日参考价")
        #expect(requests == [.hourly, .daily])
        #expect(service.pollInterval() == 120)

        clock.addTimeInterval(60)
        _ = await service.quote(from: "USD", to: "CNY")
        #expect(requests == [.hourly, .daily])

        clock.addTimeInterval(60)
        _ = await service.quote(from: "USD", to: "CNY")
        #expect(requests == [.hourly, .daily, .hourly])
        #expect(service.pollInterval() == 240)
    }

    @Test func unsupportedDeviceCurrencyIsNotTreatedAsUSD() {
        var components = Locale.Components(identifier: "en_US")
        components.currency = Locale.Currency("BGN")
        let locale = Locale(components: components)
        #expect(CurrencyQuery.defaultTarget(preference: "", locale: locale) == nil)
        #expect(CurrencyQuery.resolve(explicit: nil, preference: "", locale: locale) == .unsupportedDevice("BGN"))
        #expect(CurrencyQuery.unsupportedMessage(for: "BGN") == "设备地区货币 BGN 暂不支持，未换算为美元")
        #expect(CurrencyQuery.followDeviceLabel(locale: locale) == "跟随设备地区（BGN 暂不支持）")
        #expect(CurrencyQuery.resolve(explicit: "JPY", preference: "", locale: locale) == .code("JPY"))
        #expect(CurrencyQuery.resolve(explicit: nil, preference: "EUR", locale: locale) == .code("EUR"))
        #expect(CurrencyQuery.parse("123USD/JPY")?.target == "JPY")
    }

    @Test func seriesUsesCollectionTimeAndBreaksArchiveGaps() {
        let start = UTCClock.date(year: 2026, month: 12, day: 1, hour: 8)
        let early = hourlyObservation(at: start, published: 5_000, rates: ["CNY": decimal("7"), "EUR": decimal("0.8")])
        let next = hourlyObservation(at: start.addingTimeInterval(60 * 60), published: 5_000, rates: ["CNY": decimal("7.25"), "EUR": decimal("0.8")])
        let duplicate = hourlyObservation(at: start, published: 9_000, rates: ["CNY": decimal("9"), "EUR": decimal("0.8")])
        let missing = hourlyObservation(at: start.addingTimeInterval(2 * 60 * 60), published: 5_000, rates: ["EUR": decimal("0.8")])
        let later = hourlyObservation(at: start.addingTimeInterval(3 * 60 * 60), published: 5_000, rates: ["CNY": decimal("7.5"), "EUR": decimal("0.8"), "JPY": 0])
        let points = RateHistory.points(
            observations: [later, duplicate, early, missing, next],
            from: "EUR",
            to: "CNY"
        )

        #expect(points.map(\.collectedAt) == [start, start.addingTimeInterval(60 * 60), start.addingTimeInterval(3 * 60 * 60)])
        #expect(points.map(\.rate) == [decimal("8.75"), decimal("9.0625"), decimal("9.375")])
        #expect(points.map(\.segment) == [0, 0, 1])
        #expect(points.map(\.isolated) == [false, false, true])
        let apart = RateHistory.points(observations: [early, later], from: "EUR", to: "CNY")
        #expect(apart.map(\.segment) == [0, 1])
        #expect(apart.map(\.isolated) == [true, true])
        #expect(points.allSatisfy { $0.rateDouble.isFinite })

        let domain = RateHistory.yDomain(for: points)
        #expect(domain.lowerBound < domain.upperBound)
        #expect(domain.contains(points[0].rateDouble) && domain.contains(points[2].rateDouble))
        let flat = RateHistory.yDomain(for: [points[0], points[0]])
        #expect(flat.lowerBound < points[0].rateDouble && flat.upperBound > points[0].rateDouble)
        let times = RateHistory.xDomain(for: points)
        #expect(times.lowerBound < points[0].collectedAt && times.upperBound > points[2].collectedAt)
    }

    @Test func recentSlotsFollowTheArchiveIndex() {
        let now = UTCClock.date(year: 2026, month: 12, day: 1, hour: 10, minute: 30)
        let hours = [
            "2026-11-30": ["09", "10", "11", "23"],
            "2026-12-01": ["00", "08", "10", "11"],
        ]
        #expect(RateHistory.days(coveringLookbackFrom: now) == ["2026-11-30", "2026-12-01"])
        let slots = RateHistory.slots(now: now, hoursByDay: hours)
        #expect(slots.map(\.hourKey) == [
            "2026-11-30T10",
            "2026-11-30T11",
            "2026-11-30T23",
            "2026-12-01T00",
            "2026-12-01T08",
            "2026-12-01T10",
        ])
        #expect(slots.last?.path == "history/2026/12/01/10.json")
        #expect(HistorySlot.indexPath(day: "2026-12-01") == "history/2026/12/01/index.json")
    }

    @Test func snapshotUsesCollectedTime() throws {
        let dated = Data(#"{"collected_at":"2026-12-01T09:07:00Z","timestamp":1000,"base":"USD","rates":{"USD":1,"CNY":7.25,"EUR":0.8}}"#.utf8)
        let snapshot = try RateHistory.snapshot(from: dated)
        #expect(snapshot.collectedAt == UTCClock.date(year: 2026, month: 12, day: 1, hour: 9, minute: 7))
        #expect(snapshot.table.published == Date(timeIntervalSince1970: 1000))
        #expect(snapshot.table.rate(from: "EUR", to: "CNY") == Decimal(string: "9.0625"))

        let legacy = Data(#"{"timestamp":1000,"base":"USD","rates":{"USD":1,"CNY":7}}"#.utf8)
        #expect(try RateHistory.snapshot(from: legacy).collectedAt == Date(timeIntervalSince1970: 1000))
    }

    @Test func latestQuoteDoesNotDownloadHistory() async {
        let storage = makeIsolatedServices().storage(for: "currency")
        let stamp = Date.now
        var historyRequests = 0
        let service = ExchangeRateService(storage: storage, now: { stamp }) { source in
            RateTable(source: source, published: stamp, rates: ["USD": 1, "CNY": 7])
        } historyFetch: { _ in
            historyRequests += 1
            throw URLError(.notConnectedToInternet)
        }
        #expect(await service.quote(from: "USD", to: "CNY")?.rate == 7)
        #expect(await service.trend(from: "USD", to: "CNY", source: .daily) == .noHistory)
        #expect(historyRequests == 0)
    }

    @Test func hourlyArchiveBuildsTheChartSeries() async throws {
        let storage = makeIsolatedServices().storage(for: "currency")
        let now = UTCClock.date(year: 2026, month: 12, day: 1, hour: 10, minute: 30)
        var requests: [String] = []
        let service = ExchangeRateService(storage: storage, now: { now }, load: { _ in
            Issue.record("History should not use the latest-rate loader")
            throw URLError(.notConnectedToInternet)
        }, historyFetch: { url in
            requests.append(url.absoluteString)
            return try Self.archiveBody(for: url)
        })

        let trend = await service.trend(from: "USD", to: "CNY", source: .hourly)
        guard case .series(let points) = trend else {
            Issue.record("Expected a USD/CNY series, got \(trend)")
            return
        }
        #expect(points.map(\.rate) == [decimal("7"), decimal("7.25")])
        #expect(points.map(\.segment) == [0, 0])
        #expect(points.map(\.collectedAt) == [
            UTCClock.date(year: 2026, month: 12, day: 1, hour: 9, minute: 7),
            UTCClock.date(year: 2026, month: 12, day: 1, hour: 10, minute: 7),
        ])
        #expect(requests.map { URL(string: $0)?.path ?? $0 } == [
            "/haxqer/FreeExchangeRateStatic/main/history/index.json",
            "/haxqer/FreeExchangeRateStatic/main/history/2026/12/01/index.json",
            "/haxqer/FreeExchangeRateStatic/main/history/2026/12/01/09.json",
            "/haxqer/FreeExchangeRateStatic/main/history/2026/12/01/10.json",
        ])

        let cross = await service.trend(from: "EUR", to: "CNY", source: .hourly)
        guard case .series(let crossPoints) = cross else {
            Issue.record("Expected a cached EUR/CNY series")
            return
        }
        #expect(crossPoints.map(\.rate) == [decimal("8.75"), decimal("9.0625")])
        #expect(requests.count == 4)

        let reopened = ExchangeRateService(storage: storage, now: { now }, load: { _ in
            throw URLError(.notConnectedToInternet)
        }, historyFetch: { _ in
            Issue.record("A fresh archive cache should not download history again")
            throw URLError(.notConnectedToInternet)
        })
        let cached = await reopened.trend(from: "USD", to: "CNY", source: .hourly)
        guard case .series(let cachedPoints) = cached else {
            Issue.record("Expected the persisted series")
            return
        }
        #expect(cachedPoints.map(\.rate) == points.map(\.rate))
    }

    @Test func missingHistoryIsNotAnEmptySeries() async {
        let now = UTCClock.date(year: 2026, month: 12, day: 1, hour: 10, minute: 30)
        let storage = makeIsolatedServices().storage(for: "currency")
        let unreadable = ExchangeRateService(storage: storage, now: { now }, historyFetch: { url in
            if url.absoluteString.hasSuffix("history/index.json") {
                return Data(#"{"timezone":"UTC","days":[{"date":"2026-12-01","path":"2026/12/01/index.json"}]}"#.utf8)
            }
            if url.absoluteString.hasSuffix("index.json") {
                return Data(#"{"date":"2026-12-01","timezone":"UTC","hours":["09","10"]}"#.utf8)
            }
            throw URLError(.cannotParseResponse)
        })
        #expect(await unreadable.trend(from: "USD", to: "CNY", source: .hourly) == .unavailable)

        var clock = now
        var requests = 0
        let failing = ExchangeRateService(storage: makeIsolatedServices().storage(for: "currency"), now: { clock }, historyFetch: { _ in
            requests += 1
            throw URLError(.notConnectedToInternet)
        })
        #expect(await failing.trend(from: "USD", to: "CNY", source: .hourly) == .unavailable)
        #expect(requests == 1)
        clock.addTimeInterval(60)
        #expect(await failing.trend(from: "USD", to: "CNY", source: .hourly) == .unavailable)
        #expect(requests == 1)
        clock.addTimeInterval(60)
        #expect(await failing.trend(from: "USD", to: "CNY", source: .hourly) == .unavailable)
        #expect(requests == 2)

        let thin = ExchangeRateService(storage: makeIsolatedServices().storage(for: "currency"), now: { now }, historyFetch: { url in
            if url.absoluteString.hasSuffix("10.json") {
                return Data(#"{"collected_at":"2026-12-01T10:07:00Z","timestamp":1700000000,"base":"USD","rates":{"USD":1,"EUR":0.8}}"#.utf8)
            }
            return try Self.archiveBody(for: url, includeCNY: false)
        })
        #expect(await thin.trend(from: "USD", to: "CNY", source: .hourly) == .notEnoughHistory)
        #expect(await thin.trend(from: "USD", to: "CNY", source: .daily) == .noHistory)
    }

    @Test func lineRefreshesWhenTheHeadlineQuoteChanges() async throws {
        var clock = UTCClock.date(year: 2026, month: 12, day: 1, hour: 10, minute: 20)
        var include11 = false
        var requests = 0
        let hour10 = UTCClock.date(year: 2026, month: 12, day: 1, hour: 10)
        let hour11 = UTCClock.date(year: 2026, month: 12, day: 1, hour: 11)
        let service = ExchangeRateService(storage: makeIsolatedServices().storage(for: "currency"), now: { clock }, historyFetch: { url in
            requests += 1
            if url.absoluteString.hasSuffix("history/index.json") {
                return Data(#"{"timezone":"UTC","days":[{"date":"2026-12-01","path":"2026/12/01/index.json"}]}"#.utf8)
            }
            if url.absoluteString.hasSuffix("2026/12/01/index.json") {
                let hours = include11 ? "[\"09\",\"10\",\"11\"]" : "[\"09\",\"10\"]"
                return Data("{\"date\":\"2026-12-01\",\"timezone\":\"UTC\",\"hours\":\(hours)}".utf8)
            }
            if url.absoluteString.hasSuffix("09.json") {
                return Self.snapshotJSON(collected: "2026-12-01T09:07:00Z", cny: "7", timestamp: hour10.timeIntervalSince1970)
            }
            if url.absoluteString.hasSuffix("10.json") {
                return Self.snapshotJSON(collected: "2026-12-01T10:07:00Z", cny: "7.25", timestamp: hour10.timeIntervalSince1970)
            }
            if url.absoluteString.hasSuffix("11.json") {
                return Self.snapshotJSON(collected: "2026-12-01T11:02:00Z", cny: "7.5", timestamp: hour11.timeIntervalSince1970)
            }
            throw URLError(.badURL)
        })

        let matching = await service.trend(
            from: "USD", to: "CNY", source: .hourly, headlinePublished: hour10, headlineRate: decimal("7.25")
        )
        guard case .series(let first) = matching else {
            Issue.record("Expected the archived series")
            return
        }
        #expect(first.map(\.rate) == [decimal("7"), decimal("7.25")])
        #expect(requests == 4)

        clock = UTCClock.date(year: 2026, month: 12, day: 1, hour: 10, minute: 50)
        _ = await service.trend(from: "USD", to: "CNY", source: .hourly, headlinePublished: hour10, headlineRate: decimal("7.25"))
        #expect(requests == 4)

        clock = hour11
        let ahead = await service.trend(
            from: "USD", to: "CNY", source: .hourly, headlinePublished: hour11, headlineRate: decimal("7.5")
        )
        guard case .series(let extended) = ahead else {
            Issue.record("Expected the headline to extend the series")
            return
        }
        #expect(extended.map(\.rate) == [decimal("7"), decimal("7.25"), decimal("7.5")])
        #expect(extended.last?.collectedAt == hour11)
        #expect(requests == 6)

        clock.addTimeInterval(60)
        let held = await service.trend(
            from: "USD", to: "CNY", source: .hourly, headlinePublished: hour11, headlineRate: decimal("7.5")
        )
        guard case .series(let heldPoints) = held else {
            Issue.record("Expected the headline to stay on the line between archive reads")
            return
        }
        #expect(heldPoints.last?.rate == decimal("7.5"))
        #expect(requests == 8)

        clock.addTimeInterval(60)
        include11 = true
        let caughtUp = await service.trend(
            from: "USD", to: "CNY", source: .hourly, headlinePublished: hour11, headlineRate: decimal("7.5")
        )
        guard case .series(let archived) = caughtUp else {
            Issue.record("Expected the archive hour to replace the headline point")
            return
        }
        #expect(archived.last?.rate == decimal("7.5"))
        #expect(archived.last?.collectedAt == UTCClock.date(year: 2026, month: 12, day: 1, hour: 11, minute: 2))
        #expect(requests == 11)

        clock.addTimeInterval(60)
        _ = await service.trend(from: "USD", to: "CNY", source: .hourly, headlinePublished: hour11, headlineRate: decimal("7.5"))
        #expect(requests == 11)
    }

    private func hourlyObservation(at date: Date, published: TimeInterval, rates: [String: Decimal]) -> RateObservation {
        var rates = rates
        rates["USD"] = 1
        return RateObservation(
            collectedAt: date,
            table: RateTable(source: .hourly, published: Date(timeIntervalSince1970: published), rates: rates)
        )
    }

    private func decimal(_ text: String) -> Decimal {
        Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))!
    }

    private static func archiveBody(for url: URL, includeCNY: Bool = true) throws -> Data {
        if url.absoluteString.hasSuffix("history/index.json") {
            return Data(#"{"timezone":"UTC","days":[{"date":"2026-12-01","path":"2026/12/01/index.json","sha256":"abc"}]}"#.utf8)
        }
        if url.absoluteString.hasSuffix("2026/12/01/index.json") {
            return Data(#"{"date":"2026-12-01","timezone":"UTC","hours":["09","10"]}"#.utf8)
        }
        if url.absoluteString.hasSuffix("09.json") {
            return snapshotJSON(collected: "2026-12-01T09:07:00Z", cny: includeCNY ? "7" : nil)
        }
        if url.absoluteString.hasSuffix("10.json") {
            return snapshotJSON(collected: "2026-12-01T10:07:00Z", cny: includeCNY ? "7.25" : nil)
        }
        throw URLError(.badURL)
    }

    private static func snapshotJSON(collected: String, cny: String?, timestamp: TimeInterval = 1_700_000_000) -> Data {
        let cnyField = cny.map { "\"CNY\":\($0)," } ?? ""
        return Data("""
        {"collected_at":"\(collected)","timestamp":\(Int(timestamp)),"base":"USD","rates":{"USD":1,\(cnyField)"EUR":0.8}}
        """.utf8)
    }
}
