import SwiftUI

struct FlightCard: View {
    let query: FlightQuery
    let service: FlightService
    @State private var snapshot: FlightSnapshot?
    @State private var retry = 0

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            CardHeader(symbol: "airplane", title: "航班") {
                Text(query.code).monospaced()
            }
            if let snapshot {
                content(snapshot)
            } else {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("正在查询航班…")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: RefreshKey(query: query, retry: retry)) {
            snapshot = nil
            let next = await service.lookup(query)
            guard !Task.isCancelled else { return }
            snapshot = next
        }
    }

    private struct RefreshKey: Equatable {
        let query: FlightQuery
        let retry: Int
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
                Button("重试") { retry += 1 }
                    .buttonStyle(.borderless)
            }
        }
        .font(Theme.Typography.caption)
        .foregroundStyle(.secondary)
    }
}
