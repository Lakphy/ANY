import Foundation
import Testing
@testable import ANY

@MainActor
struct CurrencyTests {
    @Test func searchGrammarAndDeviceRegion() throws {
        let amount = try #require(CurrencyQuery.parse(" 123usd "))
        #expect(amount.amount == 123 && amount.source == "USD" && amount.target == nil)
        #expect(!amount.isUnitRate)
        let pair = try #require(CurrencyQuery.parse("USD / cny"))
        #expect(pair.isUnitRate && pair.amount == 1 && pair.target == "CNY")
        #expect(CurrencyQuery.parse("-.25 GBP/JPY")?.amount == Decimal(string: "-0.25"))
        for text in ["USD", "1+2", "safari", "ABC/DEF", "USD/foo", "12.5.4USD", "123 USD now", "42ZZZ", "https://USD/CNY"] {
            #expect(CurrencyQuery.parse(text) == nil)
        }
        #expect(CurrencyQuery.defaultTarget(preference: "", locale: Locale(identifier: "en_CN")) == "CNY")
        #expect(CurrencyQuery.defaultTarget(preference: "invalid", locale: Locale(identifier: "zh_US")) == "USD")
        #expect(CurrencyQuery.defaultTarget(preference: "EUR", locale: Locale(identifier: "ja_JP")) == "EUR")
        #expect(Set(CurrencyQuery.codes).count == CurrencyQuery.codes.count)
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
        for text in ["123USD", "USD/CNY"] {
            let first = await engine.sections(for: SearchQuery(raw: text)).first?.items.first
            #expect(first?.id == "currency/conversion" && first?.card != nil && first?.isInteractive == true)
        }
        #expect(await engine.sections(for: SearchQuery(raw: "12/3")).first?.items.first?.id == "calculator/result")
        registry.deactivateAll()
        #expect(await engine.sections(for: SearchQuery(raw: "123USD")).isEmpty)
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
}
