import SwiftUI

/// Searchable grid page for visual items (icons, emojis, color swatches, images).
struct GridPageView: View {
    let model: LauncherViewModel
    let source: any GridDataSource

    @Namespace private var selection

    private var gridColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: Theme.Space.s), count: max(source.columns, 1))
    }

    var body: some View {
        if !model.current.hasLoaded && model.items.isEmpty && !model.query.isEmpty {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.current.hasLoaded && model.items.isEmpty {
            emptyState
        } else {
            grid
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if model.query.isEmpty {
            ContentUnavailableView(source.emptyText, systemImage: "square.grid.2x2")
        } else {
            ContentUnavailableView.search(text: model.query)
        }
    }

    private var grid: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Theme.Space.m) {
                    ForEach(model.current.sections) { section in
                        VStack(alignment: .leading, spacing: Theme.Space.s) {
                            if let title = section.title {
                                Text(title)
                                    .font(Theme.Typography.captionSemibold)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, Theme.Space.xs)
                            }
                            LazyVGrid(columns: gridColumns, spacing: Theme.Space.s) {
                                ForEach(section.items) { item in
                                    tile(for: item)
                                }
                            }
                        }
                    }
                }
            }
            .contentMargins(.horizontal, Theme.Metrics.contentInset, for: .scrollContent)
            .contentMargins(.vertical, Theme.Space.m, for: .scrollContent)
            .scrollIndicators(.hidden)
            .scrollEdgeEffectStyle(.soft, for: .vertical)
            .onChange(of: model.scrollRequest) {
                guard let id = model.current.selectedID else { return }
                withAnimation(Motion.selection) { proxy.scrollTo(id) }
            }
        }
    }

    private func tile(for item: ResultItem) -> some View {
        let isSelected = item.id == model.current.selectedID
        let shape = Theme.itemShape(radius: Theme.Radius.card)
        return Button {
            model.select(item.id)
            model.performPrimary()
        } label: {
            Group {
                if let card = item.card {
                    card
                } else {
                    VStack(spacing: Theme.Space.xs) {
                        ItemIconView(icon: item.icon, size: 32)
                        Text(item.title)
                            .font(Theme.Typography.caption)
                            .lineLimit(1)
                    }
                    .padding(Theme.Space.s)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .aspectRatio(source.aspectRatio, contentMode: .fit)
            .background {
                shape.fill(.fill.quaternary)
                if isSelected {
                    shape
                        .fill(.fill.secondary)
                        .matchedGeometryEffect(id: "grid-selection", in: selection)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .id(item.id)
        .onGeometryChange(for: CGRect?.self, of: { isSelected ? $0.frame(in: .global) : nil }) { frame in
            if let frame { model.selectedRowFrame = frame }
        }
        .onContinuousHover { phase in
            if case .active = phase { model.hoverSelect(item.id) }
        }
        .contextMenu {
            ForEach(Array(item.actions.enumerated()), id: \.offset) { index, action in
                Button {
                    model.select(item.id)
                    model.performAction(at: index)
                } label: {
                    if let systemImage = action.systemImage {
                        Label(action.title, systemImage: systemImage)
                    } else {
                        Text(action.title)
                    }
                }
            }
        }
    }
}
