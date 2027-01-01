import SwiftUI

struct FlightCard: View {
    let query: FlightQuery
    let service: FlightService
    var operationID: UUID? = RuntimeLog.operation
    private let request = CardRequest<Int, FlightSnapshot>()

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            CardHeader(symbol: "airplane", title: "航班") {
                Text(query.code).monospaced()
            }
            if let snapshot = request.value {
                content(snapshot)
            } else {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("正在查询航班…")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: request.retry, initial: true) { _, attempt in
            let op = operationID
            request.load(for: attempt, operationID: op) { [service, query] in
                let span = RuntimeLog.Span(id: op)
                let snapshot = await service.lookup(query)
                let logOutcome: RuntimeLog.Outcome = switch snapshot.loadStatus {
                case .ready: .ok
                case .cancelled: .cancelled
                case .notFound, .ambiguousAirline, .unknownAirline, .unavailable: .failed
                }
                RuntimeLog.record(
                    "card.load",
                    logOutcome,
                    component: "flight",
                    span: span,
                    metrics: ["cached": 0, "stale": 0, "retry": attempt],
                    tags: ["result": snapshot.loadStatus.logTag]
                )
                return snapshot
            }
        }
        .id(ObjectIdentifier(request))
    }

    @ViewBuilder private func content(_ snapshot: FlightSnapshot) -> some View {
        if let airline = snapshot.airlineName {
            Text(airline).font(Theme.Typography.callout).foregroundStyle(.secondary)
        }
        if let callsign = snapshot.callsign, callsign != snapshot.code {
            Text("呼号 \(callsign)").font(Theme.Typography.caption).foregroundStyle(.secondary)
        }
        Text(snapshot.stateTitle)
            .font(Theme.Typography.headline)
            .textSelection(.enabled)
        if let route = snapshot.routeLine, route != snapshot.stateTitle {
            Text(route).font(Theme.Typography.body)
        }
        if let note = snapshot.routeNote {
            Text(note).font(Theme.Typography.caption).foregroundStyle(.secondary)
        }
        if let live = snapshot.liveLine, live != snapshot.stateTitle {
            Text(live).font(Theme.Typography.body)
        }
        VStack(alignment: .leading, spacing: Theme.Space.xxs) {
            Text("免费数据源没有的字段").font(Theme.Typography.captionSemibold)
            ForEach(snapshot.missingLines, id: \.self) { line in
                Text(line)
            }
        }
        .font(Theme.Typography.caption)
        .foregroundStyle(.secondary)
        HStack(spacing: Theme.Space.s) {
            Link("adsb.lol", destination: FlightSnapshot.adsb)
            Link("OpenFlights", destination: FlightSnapshot.openFlights)
            if let map = snapshot.mapURL {
                Link("在地图中打开", destination: map)
            }
            Spacer(minLength: Theme.Space.s)
            Button("复制航班号") { Pasteboard.copy(snapshot.code) }
                .buttonStyle(.borderless)
            if snapshot.canRetry {
                Button("重试") { request.retry += 1 }
                    .buttonStyle(.borderless)
            }
        }
        .font(Theme.Typography.caption)
        .foregroundStyle(.secondary)
    }
}
