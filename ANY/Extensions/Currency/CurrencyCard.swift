import SwiftUI

struct CurrencyCard: View {
    let query: CurrencyQuery
    let preference: Preference<String>
    let service: ExchangeRateService
    @Environment(\.locale) private var locale
    @Environment(\.appearsActive) private var appearsActive
    @State private var override: String?
    @State private var result: Result?
    @State private var trend: TrendDisplay?
    @State private var retry = 0
    @State private var handledRetry = 0

    private struct Result {
        let target: String
        let quote: ExchangeQuote?
    }

    private struct TrendDisplay: Equatable {
        let target: String
        let source: RateSource
        let trend: RateTrend
    }

    private var resolution: CurrencyQuery.Resolution {
        if let override { return .code(override) }
        return CurrencyQuery.resolve(explicit: query.target, preference: preference.value, locale: locale)
    }

    private var target: String? {
        if case .code(let code) = resolution { return code }
        return nil
    }

    var body: some View {
        let current = target.flatMap { currency in result.flatMap { $0.target == currency ? $0 : nil } }
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(verbatim: "\(query.amount.formatted(.number.locale(locale))) \(query.source)")
                    .font(Theme.Typography.body.monospacedDigit())
                    .foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                    if let target, let quote = current?.quote {
                        let amount = query.amount * quote.rate
                        if amount.isNaN {
                            Text("金额超出可计算范围")
                        } else {
                            let value = formatted(amount, currency: target)
                            Text(verbatim: value)
                                .font(Theme.Typography.display.monospacedDigit())
                                .lineLimit(1)
                                .minimumScaleFactor(0.5)
                                .textSelection(.enabled)
                                .preference(key: SelectionResultText.self, value: "\(value) \(target)")
                        }
                    } else if let target, current == nil {
                        ProgressView().controlSize(.small)
                        Text("正在获取汇率…").foregroundStyle(.secondary)
                            .accessibilityLabel("正在获取 \(target) 汇率")
                    }
                    targetMenu
                    Spacer(minLength: 0)
                }
            }

            if case .unsupportedDevice(let code) = resolution {
                Text(CurrencyQuery.unsupportedMessage(for: code))
                    .font(Theme.Typography.body)
                    .foregroundStyle(.secondary)
            } else if let target, let quote = current?.quote {
                if let table = quote.table {
                    if !query.isUnitRate {
                        Text(verbatim: "1 \(query.source) ≈ \(rateText(quote.rate)) \(target)")
                            .font(Theme.Typography.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    trendContent(target: target, source: table.source)
                    Divider()
                    quoteDetails(quote, table: table)
                } else {
                    Text("相同币种，汇率为 1").font(Theme.Typography.caption).foregroundStyle(.secondary)
                }
            } else if current != nil {
                HStack {
                    Text("暂时无法获取此货币对的汇率")
                    Button("重试") {
                        result = nil
                        retry += 1
                    }
                }
            }
        }
        .task(id: RefreshKey(target: target ?? "", active: appearsActive, retry: retry)) {
            guard let currency = target else { return }
            if let cached = service.cachedQuote(from: query.source, to: currency) {
                result = Result(target: currency, quote: cached)
            }
            repeat {
                let manualRetry = retry != handledRetry
                handledRetry = retry
                let quote = await service.quote(from: query.source, to: currency, retry: manualRetry)
                guard !Task.isCancelled else { return }
                result = Result(target: currency, quote: quote)
                if appearsActive, query.includesTrend(to: currency), let quote, let table = quote.table {
                    if trend?.target != currency || trend?.source != table.source { trend = nil }
                    let series = await service.trend(
                        from: query.source,
                        to: currency,
                        source: table.source,
                        headlinePublished: table.published,
                        headlineRate: quote.rate,
                        retry: manualRetry
                    )
                    guard !Task.isCancelled else { return }
                    trend = TrendDisplay(target: currency, source: table.source, trend: series)
                } else if trend != nil, !query.includesTrend(to: currency) {
                    trend = nil
                }
                guard appearsActive, query.source != currency else { return }
                try? await Task.sleep(for: .seconds(service.pollInterval()))
            } while !Task.isCancelled
        }
    }

    /// Show just the currency code beside the amount; the menu lists the full currency names.
    private var targetMenu: some View {
        Menu {
            Picker("目标币种", selection: Binding(get: { target ?? "" }, set: { override = $0 })) {
                CurrencyOptions()
            }
            .pickerStyle(.inline)
        } label: {
            Text(target ?? "选择币种")
                .font(Theme.Typography.lead)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("目标币种，\(target ?? "未选择")")
        .help("更改目标币种")
    }

    private func quoteDetails(_ quote: ExchangeQuote, table: RateTable) -> some View {
        let source = HStack(spacing: Theme.Space.xs) {
            Text(quote.sourceLabel)
            Link(table.source.rawValue, destination: table.source.website)
        }
        let published = Text(table.published, format: .dateTime.year().month().day().hour().minute())
        return VStack(alignment: .leading, spacing: Theme.Space.xs) {
            if quote.isStale { Text("历史缓存") }
            ViewThatFits(in: .horizontal) {
                HStack {
                    source.fixedSize()
                    Spacer(minLength: Theme.Space.s)
                    published.fixedSize()
                }
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    source
                    published
                }
            }
        }
        .font(Theme.Typography.caption)
        .foregroundStyle(.secondary)
    }

    private struct RefreshKey: Equatable {
        let target: String
        let active: Bool
        let retry: Int
    }

    /// Drawn between the rate and its attribution. A source with no history gets a sentence.
    @ViewBuilder
    private func trendContent(target: String, source: RateSource) -> some View {
        if query.includesTrend(to: target) {
            if let trend, trend.target == target, trend.source == source {
                switch trend.trend {
                case .series(let points):
                    if points.count >= 2 {
                        CurrencyTrendChart(pair: "\(query.source)/\(target)", points: points)
                    } else {
                        trendNote("近期历史不足以绘制走势")
                    }
                case .noHistory:
                    trendNote("该来源没有历史汇率")
                case .notEnoughHistory:
                    trendNote("近期历史不足以绘制走势")
                case .unavailable:
                    trendNote("暂时无法获取近期走势")
                }
            } else {
                HStack(spacing: Theme.Space.s) {
                    ProgressView().controlSize(.small)
                    Text("正在获取近期走势…")
                }
                .font(Theme.Typography.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func trendNote(_ text: String) -> some View {
        Text(text)
            .font(Theme.Typography.caption)
            .foregroundStyle(.secondary)
    }

    private func rateText(_ rate: Decimal) -> String {
        rate.formatted(.number.precision(.significantDigits(1...8)))
    }

    private func formatted(_ amount: Decimal, currency: String) -> String {
        if query.isUnitRate { return rateText(amount) }
        let format = NumberFormatter()
        format.locale = locale
        format.numberStyle = .currency
        format.currencyCode = currency
        let digits = format.maximumFractionDigits
        var value = amount
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, digits, .bankers)
        if amount != 0, rounded == 0 { return rateText(amount) }
        return rounded.formatted(.number.precision(.fractionLength(digits)).locale(locale))
    }
}
