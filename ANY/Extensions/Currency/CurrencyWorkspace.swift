import SwiftUI

/// Full-size conversion. Both panels use the same editor, including a partially typed amount.
struct CurrencyWorkspace: View {
    let editor: CurrencyEditor
    let service: ExchangeRateService
    let favorites: Preference<[String]>
    @State private var adding = false
    @State private var comparisonQuote: ExchangeQuote?

    static func page(editor: CurrencyEditor, service: ExchangeRateService, storage: ExtensionStorage) -> LauncherPage {
        let favorites = storage.preference("comparisonCurrencies", default: ["USD", "CNY", "EUR", "JPY", "GBP"])
        let actions = [
            ItemAction("复制结果", systemImage: "doc.on.doc") { context in
                guard let text = editor.resultText else {
                    context.host.showToast("暂无换算结果", style: .info)
                    return .keepOpen
                }
                return await ItemAction.copy(text).handler(context)
            },
            ItemAction("粘贴到当前应用", systemImage: "doc.on.clipboard") { context in
                guard let text = editor.resultText else {
                    context.host.showToast("暂无换算结果", style: .info)
                    return .keepOpen
                }
                return await ItemAction.paste(text).handler(context)
            },
            ItemAction("设置默认币种", systemImage: "gearshape") { context in
                context.host.openSettings(extensionID: "currency")
                return .keepOpen
            },
        ]
        return .detail(DetailPage(title: "汇率转换", icon: .symbol("arrow.left.arrow.right"), actions: actions,
                                  wrapsInScrollView: false) {
            CurrencyWorkspace(editor: editor, service: service, favorites: favorites)
        })
    }

    var body: some View {
        GeometryReader { geometry in
            if geometry.size.width >= 620 {
                HStack(spacing: 0) {
                    ScrollView { conversion.padding(Theme.Metrics.contentInset) }
                    Divider()
                    ScrollView { comparisons.padding(Theme.Metrics.contentInset) }
                        .frame(width: max(252, geometry.size.width * 0.38))
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.Space.l) {
                        conversion
                        Divider()
                        comparisons
                    }
                    .padding(Theme.Metrics.contentInset)
                }
            }
        }
        .font(Theme.Typography.body)
        .task(id: editor.pair) {
            comparisonQuote = nil
            // An identity conversion deliberately has no table. Only the comparison
            // list needs a quote, and one USD-based table serves every favorite.
            guard let pair = editor.pair, pair.source == pair.target else { return }
            let other = pair.source == "USD" ? "EUR" : "USD"
            comparisonQuote = service.cachedQuote(from: pair.source, to: other)
            let quote = await service.quote(from: pair.source, to: other)
            guard !Task.isCancelled else { return }
            comparisonQuote = quote
        }
    }

    private var conversion: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            CurrencyCard(editor: editor, service: service, expanded: true)
            Divider()
            HistoricalConversion(editor: editor, service: service)
        }
    }

    private var comparisons: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack {
                Text("常用币种").font(Theme.Typography.bodyMedium)
                Spacer()
                Button("添加币种", systemImage: "plus") { adding.toggle() }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
            }
            if adding {
                CurrencyChooser(selected: nil, onSelect: { code in
                    if !favorites.value.contains(code) { favorites.value.append(code) }
                    adding = false
                }, onCancel: { adding = false })
            }
            if favorites.value.isEmpty {
                Text("添加币种后，可在这里同时查看换算结果。").foregroundStyle(.secondary)
            }
            LazyVStack(spacing: Theme.Space.xs) {
                ForEach(favorites.value, id: \.self) { code in
                    comparison(code)
                }
            }
            if let quote = comparisonQuote, let table = quote.table {
                Text("\(quote.isStale ? "历史缓存 · " : "")\(table.source.rawValue) · \(table.published.formatted())")
                    .font(Theme.Typography.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func comparison(_ code: String) -> some View {
        HStack(spacing: Theme.Space.m) {
            Button {
                if editor.inputSide == .source { editor.setTarget(code) } else { editor.setSource(code) }
            } label: {
                HStack(spacing: Theme.Space.s) {
                    VStack(alignment: .leading, spacing: Theme.Space.xxs) {
                        Text(code).font(Theme.Typography.bodyMedium)
                        Text(editor.locale.localizedString(forCurrencyCode: code) ?? code)
                            .font(Theme.Typography.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Text(editor.comparison(to: code, table: editor.quote?.table ?? comparisonQuote?.table) ?? "—")
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6).layoutPriority(1)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("换算为 \(code)")
            Button("移除 \(code)", systemImage: "minus.circle") {
                favorites.value.removeAll { $0 == code }
            }
            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
        }
        .frame(minHeight: Theme.Metrics.rowHeight)
    }
}

extension CurrencyEditor {
    /// All comparisons use the unrounded input and the same snapshot as the main quote.
    func comparison(to code: String, table: RateTable?) -> String? {
        guard let amount, let base = inputSide == .source ? source : target else { return nil }
        guard let rate = base == code ? Decimal(1) : table?.rate(from: base, to: code) else { return nil }
        let converted = amount * rate
        return converted.isNaN ? nil : formatted(converted, currency: code)
    }
}

private struct HistoricalConversion: View {
    let editor: CurrencyEditor
    let service: ExchangeRateService
    @State private var day = Date.now
    @State private var requestedDay: Date?
    @State private var observation: RateObservation?
    @State private var unavailable = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack {
                Text("历史汇率").font(Theme.Typography.bodyMedium)
                Spacer()
                DatePicker("日期（UTC）", selection: $day, in: ...Date.now, displayedComponents: .date)
                    .datePickerStyle(.field)
                    .environment(\.timeZone, TimeZone.gmt)
                    .fixedSize()
                Button("查询") {
                    unavailable = false
                    observation = nil
                    requestedDay = day
                }
                .disabled(requestedDay != nil)
            }
            if requestedDay != nil {
                ProgressView().controlSize(.small)
            } else if let observation, let pair = editor.pair {
                let output = editor.inputSide == .source ? pair.target : pair.source
                if let rate = observation.table.rate(from: pair.source, to: pair.target) {
                    HStack {
                        Text("1 \(pair.source) ≈ \(editor.rateText(rate)) \(pair.target)").foregroundStyle(.secondary)
                        Spacer()
                        if let result = editor.comparison(to: output, table: observation.table) {
                            Text("\(result) \(output)").monospacedDigit().textSelection(.enabled)
                        }
                    }
                } else {
                    Text("该日没有此货币对的汇率").foregroundStyle(.secondary)
                }
                Text("ExchangeRate.fun · 采集于 \(observation.collectedAt.formatted(date: .abbreviated, time: .shortened))（本地时间）")
                    .font(Theme.Typography.caption).foregroundStyle(.secondary)
            } else if unavailable {
                Text("未能取得该日的存档，请换一个日期或重试。").foregroundStyle(.secondary)
            } else {
                Text("按所选日期的最后一份小时存档换算。").font(Theme.Typography.caption).foregroundStyle(.secondary)
            }
        }
        .onChange(of: day) {
            requestedDay = nil
            observation = nil
            unavailable = false
        }
        .task(id: requestedDay) {
            guard let date = requestedDay else { return }
            let result = try? await service.archivedObservation(on: date)
            guard !Task.isCancelled, requestedDay == date else { return }
            observation = result
            unavailable = result == nil
            requestedDay = nil
        }
    }
}
