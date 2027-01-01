import SwiftUI

struct MacInformationView: View {
    let category: MacCategory
    @State private var cards: [MacInfoCard] = []
    @State private var error: String?
    @State private var updated: Date?
    @State private var loading = true
    @State private var revision = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                HStack {
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        Text(category.title).font(Theme.Typography.title)
                        if let updated {
                            Text("更新于 \(updated.formatted(date: .omitted, time: .standard))")
                                .font(Theme.Typography.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if loading {
                        ProgressView().controlSize(.small).accessibilityLabel("正在读取")
                    } else {
                        Button { revision += 1 } label: { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(.borderless).help("刷新当前分类").accessibilityLabel("刷新当前分类")
                    }
                }

                if let error {
                    Text(error).font(Theme.Typography.body).foregroundStyle(.secondary)
                }
                ForEach(Array(cards.enumerated()), id: \.offset) { _, card in
                    VStack(alignment: .leading, spacing: Theme.Space.m) {
                        Text(card.title).font(Theme.Typography.headline)
                        ViewThatFits(in: .horizontal) {
                            Grid(alignment: .leading, horizontalSpacing: Theme.Space.m, verticalSpacing: Theme.Space.s) {
                                ForEach(card.rows, id: \.label) { row in
                                    GridRow(alignment: .firstTextBaseline) { fields(row) }
                                        .accessibilityElement(children: .combine)
                                }
                            }
                            .frame(minWidth: 260)
                            VStack(alignment: .leading, spacing: Theme.Space.s) {
                                ForEach(card.rows, id: \.label) { row in
                                    VStack(alignment: .leading, spacing: Theme.Space.xxs) { fields(row) }
                                        .accessibilityElement(children: .combine)
                                }
                            }
                        }
                        .font(Theme.Typography.body)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Theme.Metrics.cardPadding)
                    .background(.fill.quaternary, in: Theme.itemShape(radius: Theme.Radius.card))
                }
            }
            .padding(Theme.Metrics.contentInset)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onChange(of: category == .network && Permissions.location.isGranted) { revision += 1 }
        .task(id: revision) {
            let span = RuntimeLog.Span()
            loading = true
            error = nil
            do {
                let result = try await MacInfoReport.load(category)
                try Task.checkCancellation()
                cards = result
                updated = Date()
                if cards.isEmpty {
                    error = "系统未报告此分类的详细信息。"
                    RuntimeLog.record("macInfo.load", .failed, component: category.rawValue, span: span, tags: ["reason": "empty"])
                } else {
                    RuntimeLog.record("macInfo.load", .ok, component: category.rawValue, span: span, metrics: ["cards": cards.count])
                }
            } catch {
                guard !Task.isCancelled else { return }
                RuntimeLog.record("macInfo.load", .failed, component: category.rawValue, span: span, error: error)
                self.error = "未能读取系统报告，请点击刷新重试。"
            }
            loading = false
        }
    }

    @ViewBuilder
    private func fields(_ row: MacInfoCard.Row) -> some View {
        Text(row.label).foregroundStyle(.secondary)
        Text(row.value).monospacedDigit().textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
