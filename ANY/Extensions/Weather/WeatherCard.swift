import SwiftUI

struct WeatherCard: View {
    let query: WeatherQuery
    let preference: Preference<String>
    let service: WeatherService
    @Environment(\.locale) private var locale
    @State private var outcome: WeatherOutcome?
    @State private var copied = false
    @State private var retry = 0

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            CardHeader(symbol: "cloud.sun", title: "天气") {
                if case .ready(let snapshot) = outcome {
                    Text(snapshot.placeLine).lineLimit(1)
                }
            }
            switch outcome {
            case nil:
                loading("正在查询天气…")
            case .locationFailed(let failure):
                HStack {
                    Text(failure.message)
                    Button("重试") { retry += 1 }
                }
            case .placeNotFound(let name):
                Text("找不到地点「\(name)」")
            case .unavailable:
                unavailable
            case .ready(let snapshot):
                ready(snapshot)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: query.place == .here && Permissions.location.isGranted) { _, granted in
            if granted, case .locationFailed = outcome { retry += 1 }
        }
        .task(id: RefreshKey(query: query, unit: preference.value, retry: retry)) {
            copied = false
            outcome = nil
            let next = await service.forecast(for: query, preference: preference.value, locale: locale)
            guard !Task.isCancelled else { return }
            outcome = next
        }
    }

    private struct RefreshKey: Equatable {
        let query: WeatherQuery
        let unit: String
        let retry: Int
    }

    @ViewBuilder private func ready(_ snapshot: WeatherSnapshot) -> some View {
        Text(snapshot.headline)
            .font(Theme.Typography.display)
            .lineLimit(2)
            .minimumScaleFactor(0.6)
            .textSelection(.enabled)
        if let detail = snapshot.detail {
            Text(detail).font(Theme.Typography.callout).foregroundStyle(.secondary)
        }
        if !snapshot.hourly.isEmpty {
            section(snapshot.hourlyTitle, columns: snapshot.hourly)
        }
        if !snapshot.daily.isEmpty {
            section(snapshot.dailyTitle, columns: snapshot.daily)
        }
        if !snapshot.notes.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Space.xxs) {
                ForEach(snapshot.notes, id: \.self) { note in
                    Text(note)
                }
            }
            .font(Theme.Typography.caption)
            .foregroundStyle(.secondary)
        }
        HStack(spacing: Theme.Space.s) {
            Link("Open-Meteo", destination: WeatherSnapshot.openMeteo)
            if snapshot.showsGeonames {
                Link("GeoNames", destination: WeatherSnapshot.geonames)
            }
            Text("CC BY 4.0")
            Spacer(minLength: Theme.Space.s)
            Button(copied ? "已复制" : "复制结果") {
                Pasteboard.copy(snapshot.answerText)
                copied = true
            }
            .buttonStyle(.borderless)
        }
        .font(Theme.Typography.caption)
        .foregroundStyle(.secondary)
    }

    private func section(_ title: String, columns: [WeatherColumn]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(title).font(Theme.Typography.captionSemibold).foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: Theme.Space.xxs) {
                ForEach(columns) { column in
                    VStack(spacing: Theme.Space.xxs) {
                        Text(column.label)
                        Text(column.value).font(Theme.Typography.captionSemibold).foregroundStyle(.primary)
                        if !column.detail.isEmpty {
                            Text(column.detail).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .font(Theme.Typography.micro)
            .foregroundStyle(.secondary)
        }
    }

    private func loading(_ title: String) -> some View {
        HStack {
            ProgressView().controlSize(.small)
            Text(title)
        }
    }

    private var unavailable: some View {
        HStack {
            Text("暂时无法查询天气")
            Button("重试") { retry += 1 }
        }
    }
}
