import SwiftUI

/// One conversion, owned by the result item. The popup and the expanded tool
/// share the exact input (including an incomplete expression) and its quote.
@Observable
final class CurrencyEditor {
    enum Side {
        case source, target
        var opposite: Side { self == .source ? .target : .source }
    }

    struct Pair: Equatable {
        let source: String
        let target: String
    }

    private let original: CurrencyQuery
    private let originalTarget: CurrencyQuery.Resolution
    private(set) var source: String
    private(set) var resolution: CurrencyQuery.Resolution
    private(set) var inputSide = Side.source
    private(set) var input: String?
    private(set) var amount: Decimal?
    private(set) var quote: ExchangeQuote?
    private(set) var isLoading = true
    private(set) var trend: RateTrend?
    var choosing: Side?
    var search = ""
    var locale: Locale

    init(query: CurrencyQuery, preference: Preference<String>, locale: Locale = .autoupdatingCurrent) {
        original = query
        originalTarget = CurrencyQuery.resolve(explicit: query.target, preference: preference.value, locale: locale)
        source = query.source
        resolution = originalTarget
        amount = query.amount
        self.locale = locale
    }

    var target: String? {
        if case .code(let code) = resolution { return code }
        return nil
    }

    var pair: Pair? { target.map { Pair(source: source, target: $0) } }
    var isUnitRate: Bool { original.isUnitRate && input == nil }
    var hasChanges: Bool { input != nil || source != original.source || resolution != originalTarget }
    var sourceAmount: Decimal? { inputSide == .source ? amount : converted }
    var targetAmount: Decimal? { inputSide == .target ? amount : converted }

    private var converted: Decimal? {
        guard let amount, let rate = quote?.rate, rate > 0 else { return nil }
        let result = inputSide == .source ? amount * rate : amount / rate
        return result.isNaN ? nil : result
    }

    var resultText: String? {
        guard let converted, let target else { return nil }
        let code = inputSide == .source ? target : source
        return "\(resultValue(converted, currency: code)) \(code)"
    }

    func text(for side: Side) -> String {
        if inputSide == side {
            return input ?? original.amount.formatted(.number.locale(locale).precision(.significantDigits(1...38)))
        }
        guard let converted, let target else { return "" }
        return resultValue(converted, currency: side == .source ? source : target)
    }

    func edit(_ text: String, on side: Side) {
        guard let code = side == .source ? source : target else { return }
        inputSide = side
        input = text
        amount = Self.evaluate(text, currency: code, locale: locale)
    }

    /// Validate each localized operand before handing arithmetic to the calculator.
    /// Ordinary amounts never take a round trip through Double.
    static func evaluate(_ text: String, currency: String, locale: Locale) -> Decimal? {
        guard !text.isEmpty, text.utf8.count <= 256, !text.contains(where: \.isNewline) else { return nil }
        var value = CurrencyMarkers.normalized(text).trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "−", with: "-")
        func number(_ operand: String) -> Decimal? {
            LocalizedPriceNumber.parse(operand.trimmingCharacters(in: .whitespaces), currency: currency,
                                       locale: locale, integerOnly: false, editing: true)
        }
        let negative = value.first == "-"
        if negative || value.first == "+" { value.removeFirst() }
        if let exact = number(value) { return negative ? -exact : exact }
        let operators = "+-*/×÷%()^"
        var expression = negative ? "-" : ""
        while !value.isEmpty {
            if let next = value.first, operators.contains(next) {
                expression.append(value.removeFirst())
            } else {
                let token = value.prefix { !operators.contains($0) }
                if token.contains(where: { !$0.isWhitespace }) {
                    guard let operand = number(String(token)) else { return nil }
                    expression += "\(operand)"
                }
                value.removeFirst(token.count)
            }
        }
        guard let result = try? ExpressionEvaluator.evaluate(expression), result.isFinite,
              let decimal = Decimal(string: String(format: "%.15g", result)), !decimal.isNaN else { return nil }
        return decimal
    }

    func setSource(_ code: String) { change(source: code, target: resolution) }
    func setTarget(_ code: String) { change(source: source, target: .code(code)) }

    func swap() {
        guard let target, target != source else { return }
        // Keep the exact entered amount with its currency, even when the displayed
        // conversion was rounded. A unit-rate query always compares one unit.
        if !isUnitRate { inputSide = inputSide.opposite }
        change(source: target, target: .code(source))
    }

    func reset() {
        inputSide = .source
        input = nil
        amount = original.amount
        change(source: original.source, target: originalTarget)
    }

    private func change(source: String, target: CurrencyQuery.Resolution) {
        choosing = nil
        search = ""
        guard source != self.source || target != resolution else { return }
        self.source = source
        resolution = target
        quote = nil
        isLoading = true
        trend = nil
    }

    func update(quote: ExchangeQuote?, for pair: Pair) {
        guard self.pair == pair else { return }
        if self.quote?.table?.source != quote?.table?.source { trend = nil }
        self.quote = quote
        isLoading = false
    }

    func update(trend: RateTrend, for pair: Pair, source: RateSource) {
        guard self.pair == pair, quote?.table?.source == source else { return }
        self.trend = trend
    }

    func rateText(_ rate: Decimal) -> String {
        rate.formatted(.number.locale(locale).precision(.significantDigits(1...8)))
    }

    private func resultValue(_ amount: Decimal, currency: String) -> String {
        isUnitRate ? rateText(amount) : formatted(amount, currency: currency)
    }

    func formatted(_ amount: Decimal, currency: String) -> String {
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

struct CurrencyCard: View {
    @Bindable var editor: CurrencyEditor
    let service: ExchangeRateService
    var expanded = false
    var operationID: UUID? = RuntimeLog.operation
    @Environment(\.locale) private var locale
    @Environment(\.appearsActive) private var appearsActive
    @State private var retry = 0
    @State private var handledRetry = 0

    var body: some View {
        let key = RefreshKey(pair: editor.pair, active: appearsActive, retry: retry,
                             showTrend: expanded || editor.isUnitRate)
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack(spacing: Theme.Space.m) {
                VStack(spacing: Theme.Space.xs) {
                    amountRow(.source)
                    amountRow(.target)
                }
                VStack(spacing: Theme.Space.s) {
                    Button("交换币种", systemImage: "arrow.up.arrow.down", action: editor.swap)
                        .disabled(editor.target == nil || editor.source == editor.target)
                        .help("交换币种")
                    if editor.hasChanges {
                        Button("恢复原始换算", systemImage: "arrow.counterclockwise", action: editor.reset)
                            .help("恢复原始金额和币种")
                    }
                }
                .buttonStyle(.plain)
                .labelStyle(.iconOnly)
                .font(Theme.Typography.bodyMedium)
                .foregroundStyle(.secondary)
            }

            if let side = editor.choosing {
                CurrencyChooser(selected: side == .source ? editor.source : editor.target, onSelect: { code in
                    if side == .source { editor.setSource(code) } else { editor.setTarget(code) }
                }, onCancel: {
                    editor.choosing = nil
                    editor.search = ""
                }, query: $editor.search)
                .id(side)
            } else {
                details(showTrend: key.showTrend)
            }
        }
        .onChange(of: locale, initial: true) { editor.locale = locale }
        .task(id: key) { await refresh(key) }
    }

    private func amountRow(_ side: CurrencyEditor.Side) -> some View {
        let source = side == .source
        let code = source ? editor.source : editor.target
        let label = source ? "来源币种" : "目标币种"
        return HStack(spacing: Theme.Space.s) {
            CurrencyAmountField(text: Binding(get: { editor.text(for: side) }, set: { editor.edit($0, on: side) }),
                                label: source ? "来源金额" : "目标金额", isResult: editor.inputSide != side)
                .disabled(code == nil)
            Button {
                editor.search = ""
                editor.choosing = editor.choosing == side ? nil : side
            } label: {
                HStack(spacing: Theme.Space.xs) {
                    Text(code ?? "选择币种").font(Theme.Typography.lead)
                    Image(systemName: editor.choosing == side ? "chevron.up" : "chevron.down")
                        .font(Theme.Typography.caption)
                }
                .frame(minWidth: 56)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(label)，\(code ?? "未选择")")
            .help("更改\(label)")
        }
    }

    @ViewBuilder
    private func details(showTrend: Bool) -> some View {
        if editor.amount == nil {
            Text("请输入金额或算式，例如 13200 × 3").font(Theme.Typography.callout).foregroundStyle(.secondary)
        } else if editor.quote != nil, editor.resultText == nil {
            Text("金额超出可计算范围").font(Theme.Typography.callout).foregroundStyle(.secondary)
        }
        if case .unsupportedDevice(let code) = editor.resolution {
            Text(CurrencyQuery.unsupportedMessage(for: code))
                .font(Theme.Typography.body)
                .foregroundStyle(.secondary)
        } else if let target = editor.target, let quote = editor.quote {
            if let table = quote.table {
                if !editor.isUnitRate {
                    Text(verbatim: "1 \(editor.source) ≈ \(editor.rateText(quote.rate)) \(target)")
                        .font(Theme.Typography.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if showTrend { trendContent(target: target) }
                Divider()
                quoteDetails(quote, table: table)
            } else {
                Text("相同币种，汇率为 1").font(Theme.Typography.caption).foregroundStyle(.secondary)
            }
        } else if editor.isLoading {
            HStack {
                ProgressView().controlSize(.small)
                Text("正在获取汇率…").foregroundStyle(.secondary)
            }
        } else {
            HStack {
                Text("暂时无法获取此货币对的汇率")
                Button("重试") { retry += 1 }
            }
        }
    }

    private struct RefreshKey: Equatable {
        let pair: CurrencyEditor.Pair?
        let active: Bool
        let retry: Int
        let showTrend: Bool
    }

    private func refresh(_ key: RefreshKey) async {
        guard let pair = key.pair else { return }
        await RuntimeLog.$operation.withValue(operationID) {
            let span = RuntimeLog.Span(id: operationID)
            var reportedLoad = false
            if let cached = service.cachedQuote(from: pair.source, to: pair.target) {
                editor.update(quote: cached, for: pair)
                if !cached.isStale || pair.source == pair.target {
                    RuntimeLog.record("card.load", .ok, component: "currency", span: span,
                                      metrics: ["cached": 1, "stale": 0, "retry": key.retry],
                                      tags: ["result": "ready"])
                    reportedLoad = true
                }
            }
            repeat {
                let manualRetry = key.retry != handledRetry
                handledRetry = key.retry
                let quote = await service.quote(from: pair.source, to: pair.target, retry: manualRetry)
                guard !Task.isCancelled else {
                    if !reportedLoad {
                        RuntimeLog.record("card.load", .cancelled, component: "currency", span: span,
                                          metrics: ["cached": 0, "stale": 0, "retry": key.retry],
                                          tags: ["result": "cancelled"])
                    }
                    return
                }
                editor.update(quote: quote, for: pair)
                if !reportedLoad {
                    let outcome: RuntimeLog.Outcome = quote != nil ? .ok : .failed
                    RuntimeLog.record("card.load", outcome, component: "currency", span: span,
                                      metrics: ["cached": 0, "stale": (quote?.isStale ?? false) ? 1 : 0, "retry": key.retry],
                                      tags: ["result": quote != nil ? "ready" : "failed"])
                    reportedLoad = true
                }
                if key.active, key.showTrend, let quote, let table = quote.table {
                    let series = await service.trend(
                        from: pair.source, to: pair.target, source: table.source,
                        headlinePublished: table.published, headlineRate: quote.rate, retry: manualRetry
                    )
                    guard !Task.isCancelled else { return }
                    editor.update(trend: series, for: pair, source: table.source)
                }
                guard key.active, pair.source != pair.target else { return }
                try? await Task.sleep(for: .seconds(service.pollInterval()))
            } while !Task.isCancelled
        }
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

    @ViewBuilder
    private func trendContent(target: String) -> some View {
        switch editor.trend {
        case .series(let points) where points.count >= 2:
            CurrencyTrendChart(pair: "\(editor.source)/\(target)", points: points)
        case .noHistory: trendNote("该来源没有历史汇率")
        case .series, .notEnoughHistory: trendNote("近期历史不足以绘制走势")
        case .unavailable: trendNote("暂时无法获取近期走势")
        case nil:
            HStack(spacing: Theme.Space.s) {
                ProgressView().controlSize(.small)
                trendNote("正在获取近期走势…")
            }
        }
    }

    private func trendNote(_ text: String) -> some View {
        Text(text)
            .font(Theme.Typography.caption)
            .foregroundStyle(.secondary)
    }
}

private struct CurrencyAmountField: View {
    @Binding var text: String
    let label: String
    let isResult: Bool
    @FocusState private var focused: Bool
    @State private var selection: SwiftUI.TextSelection?

    var body: some View {
        TextField(label, text: $text, selection: $selection, prompt: Text(isResult ? "—" : "输入金额"))
            .textFieldStyle(.plain)
            .font((isResult ? Theme.Typography.display : Theme.Typography.lead).monospacedDigit())
            .foregroundStyle(isResult ? .primary : .secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .focused($focused)
            .onChange(of: focused) {
                if focused { selection = SwiftUI.TextSelection(range: text.startIndex..<text.endIndex) }
            }
            .onSubmit { focused = false }
            .accessibilityLabel(label)
            .help("编辑\(label)，支持算式")
    }
}

/// An inline list keeps keyboard input in the nonactivating selection panel.
struct CurrencyChooser: View {
    let selected: String?
    let onSelect: (String) -> Void
    let onCancel: () -> Void
    var query: Binding<String>?
    @Environment(\.locale) private var locale
    @State private var localQuery = ""
    @FocusState private var focused: Bool

    static func matches(_ query: String, locale: Locale) -> [String] {
        let filter = query.trimmingCharacters(in: .whitespaces)
        guard !filter.isEmpty else { return CurrencyQuery.codes }
        let exact = CurrencyMarkers.code(for: filter, locale: locale, inPair: true)
        let matching = CurrencyQuery.codes.filter { code in
            code != exact && (code.localizedCaseInsensitiveContains(filter) ||
                locale.localizedString(forCurrencyCode: code)?.localizedCaseInsensitiveContains(filter) == true)
        }
        return exact.map { [$0] + matching } ?? matching
    }

    var body: some View {
        let text = query ?? $localQuery
        let codes = Self.matches(text.wrappedValue, locale: locale)
        VStack(spacing: Theme.Space.xs) {
            HStack {
                TextField("搜索币种、代码或符号", text: text)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit {
                        if !text.wrappedValue.trimmingCharacters(in: .whitespaces).isEmpty,
                           let first = codes.first { onSelect(first) }
                    }
                Button("取消", action: onCancel)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
            .font(Theme.Typography.body)
            if codes.isEmpty {
                Text("没有匹配的币种").font(Theme.Typography.callout).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(spacing: Theme.Space.xxs) {
                        ForEach(codes, id: \.self) { code in
                            Button {
                                onSelect(code)
                            } label: {
                                HStack(spacing: Theme.Space.s) {
                                    Text(code).font(Theme.Typography.bodyMedium).frame(width: 40, alignment: .leading)
                                    Text(locale.localizedString(forCurrencyCode: code) ?? code)
                                        .foregroundStyle(.secondary).lineLimit(1)
                                    Spacer()
                                    if code == selected { Image(systemName: "checkmark") }
                                }
                                .font(Theme.Typography.body)
                                .padding(.horizontal, Theme.Space.s)
                                .frame(height: Theme.IconSize.row)
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .id(text.wrappedValue)
                .frame(height: CGFloat(min(codes.count, 5)) * (Theme.IconSize.row + Theme.Space.xxs))
            }
        }
        .onAppear { focused = true }
    }
}
