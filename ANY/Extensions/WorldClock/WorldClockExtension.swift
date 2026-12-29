import SwiftUI

final class WorldClockExtension: ANYExtension {
    let manifest = ExtensionManifest(
        id: "world-clock", title: "世界时钟", subtitle: "换算本地时间，或按城市、时区查看当地时间",
        icon: .symbol("globe")
    )

    func activate(context: ExtensionContext) {
        let catalog = WorldClockCatalog.shared
        context.capabilities.register(command: CommandDescriptor(
            id: "open", title: manifest.title, subtitle: manifest.subtitle, icon: manifest.icon,
            keywords: ["world clock", "timezone", "时区", "世界时间"],
            defaultAlias: "tz", argument: CommandArgument(placeholder: "时间、城市或时区"),
            actionTitle: "浏览世界时钟"
        ) { invocation in
            .push(.list(WorldClockDataSource(initialQuery: invocation.argument ?? "")))
        })

        let capabilities = context.services.capabilities
        context.capabilities.registerCardProvider(id: "convert-time", manifest: manifest, selectionScore: 1.1) { query in
            guard let time = LocalClockTime.extract(query.text) else { return [] }
            return [Self.conversionItem(time, catalog: await catalog.value)]
        }
        context.capabilities.registerCardProvider(id: "time", manifest: manifest) { query in
            let value = await catalog.value
            // When the city overview is active it owns bare city names. Offsets, abbreviations,
            // IANA ids, and the tz page keep this clock. Disabling that extension restores these cards.
            let cityOverviewIsActive = capabilities.instantProviders.contains { $0.qualifiedID == CityExtension.overviewProviderID }
            if cityOverviewIsActive, value.cityMatches(named: query.text) != nil { return [] }
            let places = value.matches(query.text, browsing: false)
            return places.enumerated().map { index, place in
                let openClock: @MainActor () -> LauncherPage = {
                    .list(WorldClockDataSource(initialQuery: query.text, initialSelectionID: place.id))
                }
                return ResultItem(
                    id: place.id, title: place.name, decisionTitle: "\(place.name) · \(place.detail)",
                    subtitle: place.detail, icon: self.manifest.icon,
                    kind: .instant(score: SearchEngine.strongInstantScore + 10 - Double(index)),
                    actions: [
                        place.copyTime,
                        ItemAction("在世界时钟中查看", systemImage: "globe") { _ in
                            .push(openClock())
                        },
                    ],
                    card: AnyView(WorldClockCard(place: place)), allowsTextSelection: true,
                    expandedPage: openClock
                )
            }
        }
    }

    static func conversionItem(_ time: LocalClockTime, catalog: WorldClockCatalog) -> ResultItem {
        let conversion = ClockConversion(time: time, catalog: catalog)
        let copy = ItemAction("复制换算时间", systemImage: "doc.on.doc") { context in
            guard let text = conversion.copyText else { return .keepOpen }
            return await ItemAction.copy(text).handler(context)
        }
        var item = ResultItem(
            id: "convert-time", title: "世界时钟", decisionTitle: "将本地时间 \(time.label) 换算为全球时区",
            subtitle: time.label, icon: .symbol("globe"), kind: .instant(score: time.isStandalone ? 1500 : 110),
            actions: [copy],
            card: AnyView(ClockConversionCard(conversion: conversion)), isInteractive: true,
            selectionOutput: { conversion.copyText },
            expandedPage: {
                let paste = ItemAction("粘贴到当前应用", systemImage: "doc.on.clipboard") { context in
                    guard let text = conversion.copyText else { return .keepOpen }
                    return await ItemAction.paste(text).handler(context)
                }
                return .detail(DetailPage(title: "世界时钟", icon: .symbol("globe"), actions: [copy, paste],
                                          wrapsInScrollView: false) {
                    ClockComparisonPage(conversion: conversion)
                })
            }
        )
        item.isDirectAnswer = time.isStandalone
        return item
    }
}

private struct WorldClockCard: View {
    let place: ClockPlace

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tick in
            let date = tick.date
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                CardHeader(symbol: "globe", title: "世界时钟") {
                    Text(WorldClockOffset.label(seconds: place.zone.secondsFromGMT(for: date)))
                        .monospacedDigit()
                }
                HStack(spacing: Theme.Space.l) {
                    ClockDial(date: date, zone: place.zone)
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        Text(place.name).font(Theme.Typography.title)
                        Text(place.detail).font(Theme.Typography.callout).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: Theme.Space.xs) {
                        Text(date.formatted(place.dateStyle.hour().minute().second()))
                            .font(Theme.Typography.display.monospacedDigit())
                        Text(date.formatted(place.dateStyle.year().month().day().weekday()))
                            .font(Theme.Typography.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(2)
                .minimumScaleFactor(0.75)
            }
            .textSelection(.enabled)
        }
    }
}

/// Both hands use the destination's civil time, including non-whole-hour offsets.
private struct ClockDial: View {
    let date: Date
    let zone: TimeZone

    var body: some View {
        Canvas { context, size in
            let radius = min(size.width, size.height) / 2
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.fill(Path(ellipseIn: CGRect(x: -radius, y: -radius, width: 2 * radius, height: 2 * radius)),
                         with: .color(.primary.opacity(0.08)))
            func stroke(turns: Double, from: CGFloat, to: CGFloat, width: CGFloat) {
                var rotated = context
                rotated.rotate(by: .degrees(turns * 360))
                var line = Path()
                line.move(to: CGPoint(x: 0, y: -from * radius))
                line.addLine(to: CGPoint(x: 0, y: -to * radius))
                rotated.stroke(line, with: .foreground, style: StrokeStyle(lineWidth: width, lineCap: .round))
            }
            for tick in 0..<12 {
                stroke(turns: Double(tick) / 12, from: tick.isMultiple(of: 3) ? 0.75 : 0.85, to: 0.88, width: 1)
            }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            let time = calendar.dateComponents([.hour, .minute], from: date)
            let minutes = Double(time.minute ?? 0)
            stroke(turns: (Double(time.hour ?? 0) + minutes / 60) / 12, from: -0.06, to: 0.47, width: 2.5)
            stroke(turns: minutes / 60, from: -0.06, to: 0.68, width: 1.5)
        }
        .frame(width: Theme.IconSize.hero, height: Theme.IconSize.hero)
        .accessibilityHidden(true)
    }
}

private extension ClockPlace {
    var dateStyle: Date.FormatStyle { Date.FormatStyle(timeZone: zone) }

    var copyTime: ItemAction {
        ItemAction("复制当地时间", systemImage: "doc.on.doc") { context in
            let now = Date.now
            let stamp = now.formatted(dateStyle.year().month().day().hour().minute().second())
            let text = "\(name) · \(stamp) (\(WorldClockOffset.label(seconds: zone.secondsFromGMT(for: now))))"
            return await ItemAction.copy(text).handler(context)
        }
    }
}

final class WorldClockDataSource: ListDataSource {
    let title = "世界时钟"
    let icon = ItemIcon.symbol("globe")
    let searchPlaceholder = "输入时间、城市或时区，如 16:45、北京、UTC+8…"
    let showsDetail = true
    let initialQuery: String
    let initialSelectionID: String?
    private var browseCities = false

    init(initialQuery: String, initialSelectionID: String? = nil) {
        self.initialQuery = initialQuery
        self.initialSelectionID = initialSelectionID
    }

    func sections(for query: SearchQuery) async -> [ResultSection] {
        let catalog = await WorldClockCatalog.shared.value
        if let time = LocalClockTime.extract(query.text) {
            return [ResultSection(id: "conversion", title: nil, items: [WorldClockExtension.conversionItem(time, catalog: catalog)])]
        }
        let places = query.isEmpty && browseCities ? catalog.cities : catalog.matches(query.text, browsing: true)
        guard !places.isEmpty else { return [] }
        let items = places.map { place in
            ResultItem(id: place.id, title: place.name, subtitle: place.detail, icon: icon,
                       actions: [place.copyTime], card: AnyView(WorldClockCard(place: place)))
        }
        return [ResultSection(id: "clocks", title: nil, items: items)]
    }

    func toolbar(query: String, reload: @escaping () -> Void) -> AnyView? {
        guard query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return AnyView(
            Picker("浏览范围", selection: Binding(get: { self.browseCities }, set: { value in
                self.browseCities = value
                reload()
            })) {
                Text("全球时区").tag(false)
                Text("全球城市").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        )
    }

    func detail(for item: ResultItem) -> AnyView? {
        item.card.map { AnyView($0.padding(Theme.Metrics.cardPadding)) }
    }
}
