import SwiftUI

struct CityOverviewCard: View {
    let overview: CityOverview
    let weather: CityWeatherService
    @State private var reading: CityWeather?
    @State private var failed = false
    @State private var attempt = 0
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            TimelineView(.periodic(from: .now, by: 1)) { tick in
                contents(at: tick.date)
            }
            HStack(spacing: Theme.Space.s) {
                if overview.latitude != nil {
                    Link("Open-Meteo", destination: CityWeather.attribution)
                    Text("CC BY 4.0")
                }
                Spacer(minLength: Theme.Space.s)
                Button(copied ? "已复制" : "复制") {
                    Pasteboard.copy(overview.summary(at: .now, weather: reading))
                    copied = true
                }
                .buttonStyle(.borderless)
            }
            .font(Theme.Typography.caption)
            .foregroundStyle(.secondary)
        }
        .task(id: attempt) { await load() }
    }

    private func contents(at date: Date) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            CardHeader(symbol: "building.2", title: "城市") {
                Text(overview.offsetLabel(at: date))
                    .monospacedDigit()
            }
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.l) {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text(overview.name)
                        .font(Theme.Typography.title)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    if !overview.identityLine.isEmpty {
                        Text(overview.identityLine)
                            .font(Theme.Typography.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    if !overview.detailLine.isEmpty {
                        Text(overview.detailLine)
                            .font(Theme.Typography.callout)
                            .lineLimit(2)
                    }
                    if let ambiguity = overview.ambiguity {
                        Text(ambiguity)
                            .font(Theme.Typography.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: Theme.Space.xs) {
                    Text(date.formatted(Date.FormatStyle(timeZone: overview.zone).hour().minute().second()))
                        .font(Theme.Typography.display.monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text(date.formatted(Date.FormatStyle(timeZone: overview.zone).year().month().day().weekday()))
                        .font(Theme.Typography.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    weatherLabel
                }
                .layoutPriority(1)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder
    private var weatherLabel: some View {
        if let reading {
            HStack(spacing: Theme.Space.xs) {
                Image(systemName: reading.symbol)
                    .accessibilityHidden(true)
                Text("\(reading.condition) \(reading.temperatureText)")
                    .monospacedDigit()
            }
            .font(Theme.Typography.headline)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
        } else if failed {
            HStack(spacing: Theme.Space.xs) {
                Text("天气暂不可用")
                Button("重试") { attempt += 1 }
                    .buttonStyle(.borderless)
            }
            .font(Theme.Typography.callout)
            .foregroundStyle(.secondary)
        } else {
            HStack(spacing: Theme.Space.xs) {
                ProgressView().controlSize(.small)
                Text("天气")
            }
            .font(Theme.Typography.callout)
            .foregroundStyle(.secondary)
        }
    }

    private func load() async {
        failed = false
        guard let latitude = overview.latitude, let longitude = overview.longitude else {
            reading = nil
            failed = true
            return
        }
        let next = await weather.current(id: overview.geonamesID, latitude: latitude, longitude: longitude)
        guard !Task.isCancelled else { return }
        reading = next
        failed = next == nil
    }
}
