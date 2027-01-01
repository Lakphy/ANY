import SwiftUI

struct WeatherCard: View {
    let query: WeatherQuery
    let preference: Preference<String>
    let service: WeatherService
    var operationID: UUID? = RuntimeLog.operation
    @Environment(\.locale) private var locale
    private let request = CardRequest<RefreshKey, WeatherOutcome>()

    var body: some View {
        let key = RefreshKey(query: query, unit: preference.value, locale: locale, retry: request.retry)
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            CardHeader(symbol: "cloud.sun", title: "天气") {
                if case .ready(let snapshot) = request.value {
                    Text(snapshot.placeLine).lineLimit(1)
                }
            }
            switch request.value {
            case nil:
                loading("正在查询天气…")
            case .locationFailed(let failure):
                HStack {
                    Text(failure.message)
                    Button("重试") { request.retry += 1 }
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
            if granted, case .locationFailed = request.value { request.retry += 1 }
        }
        .onChange(of: key, initial: true) { _, key in
            let op = operationID
            request.load(for: key, operationID: op) { [service] in
                let span = RuntimeLog.Span(id: op)
                let outcome = await service.forecast(for: key.query, preference: key.unit, locale: key.locale)
                let placeKind: StaticString = key.query.place == .here ? "here" : "named"
                let (logOutcome, resultTag): (RuntimeLog.Outcome, StaticString) = switch outcome {
                case .ready: (.ok, "ready")
                case .locationFailed: (.failed, "locationFailed")
                case .placeNotFound: (.failed, "placeNotFound")
                case .unavailable: (Task.isCancelled ? .cancelled : .failed, Task.isCancelled ? "cancelled" : "unavailable")
                }
                RuntimeLog.record(
                    "card.load",
                    logOutcome,
                    component: "weather",
                    span: span,
                    metrics: ["cached": 0, "stale": 0, "retry": key.retry],
                    tags: ["placeKind": placeKind, "result": resultTag]
                )
                return outcome
            }
        }
        .id(ObjectIdentifier(request))
    }

    private struct RefreshKey: Equatable {
        let query: WeatherQuery
        let unit: String
        let locale: Locale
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
            Button(request.copied ? "已复制" : "复制结果") {
                Pasteboard.copy(snapshot.answerText)
                request.copied = true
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
            Button("重试") { request.retry += 1 }
        }
    }
}
