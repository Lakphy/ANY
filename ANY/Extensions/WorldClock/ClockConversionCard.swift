import SwiftUI

struct ClockConversionCard: View {
    @Bindable var conversion: ClockConversion

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack(spacing: Theme.Space.s) {
                Label("本地时间", systemImage: "clock").font(Theme.Typography.callout)
                Text(WorldClockOffset.label(seconds: conversion.sourceOffset))
                    .font(Theme.Typography.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                TextField("本地时间", text: $conversion.input)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .font(Theme.Typography.body.monospacedDigit())
                    .multilineTextAlignment(.center)
                    .frame(width: 86)
                    .help("编辑用于换算的本地时间")
            }

            if let value = conversion.destinationTime {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                    Text(verbatim: value).font(Theme.Typography.display.monospacedDigit())
                    Text(conversion.dayLabel).font(Theme.Typography.callout).foregroundStyle(.secondary)
                    Spacer()
                    Text(WorldClockOffset.label(seconds: conversion.selectedOffset))
                        .font(Theme.Typography.bodyMedium.monospacedDigit())
                }
                OffsetScale(offsets: conversion.offsets, selected: $conversion.selectedOffset)
                let places = conversion.regions[conversion.selectedOffset] ?? []
                Label(places.isEmpty ? "固定时差" : places.joined(separator: " · "), systemImage: "globe")
                    .font(Theme.Typography.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("请输入当天有效的本地时间，例如 16:45。")
                    .font(Theme.Typography.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .preference(key: SelectionResultText.self, value: conversion.copyText)
    }
}

/// The native scroll view handles trackpads. A mouse drag moves the same centered selection.
private struct OffsetScale: View {
    let offsets: [Int]
    @Binding var selected: Int
    @State private var dragStart: Int?
    private let step: CGFloat = 62

    private func label(_ seconds: Int) -> String {
        let minutes = abs(seconds) / 60
        let sign = seconds < 0 ? "−" : "+"
        return minutes % 60 == 0 ? "\(sign)\(minutes / 60)" : String(format: "%@%d:%02d", sign, minutes / 60, minutes % 60)
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(offsets, id: \.self) { offset in
                        Button {
                            selected = offset
                        } label: {
                            VStack(spacing: Theme.Space.xs) {
                                HStack(alignment: .bottom, spacing: 0) {
                                    ForEach(-2...2, id: \.self) { tick in
                                        Rectangle()
                                            .fill(tick == 0 && offset == selected ? Color.primary : Color.secondary.opacity(0.45))
                                            .frame(width: 1, height: tick == 0 ? 14 : 6)
                                            .frame(maxWidth: .infinity)
                                    }
                                }
                                Text(verbatim: label(offset))
                                    .font(Theme.Typography.caption.monospacedDigit())
                                    .foregroundStyle(offset == selected ? .primary : .secondary)
                            }
                            .frame(width: step, height: 42)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .id(offset)
                    }
                }
                .scrollTargetLayout()
            }
            .safeAreaPadding(.horizontal, max(0, (geometry.size.width - step) / 2))
            .scrollPosition(id: Binding<Int?>(get: { selected }, set: { if let value = $0 { selected = value } }), anchor: .center)
            .scrollTargetBehavior(.viewAligned)
            .scrollIndicators(.hidden)
            .simultaneousGesture(DragGesture(minimumDistance: 4).onChanged { drag in
                guard let current = offsets.firstIndex(of: selected) else { return }
                let start = dragStart ?? current
                dragStart = start
                let index = start - Int((drag.translation.width / step).rounded())
                selected = offsets[min(max(0, index), offsets.count - 1)]
            }.onEnded { _ in dragStart = nil })
            .overlay(alignment: .top) {
                Capsule().fill(.primary).frame(width: 8, height: 2).allowsHitTesting(false)
            }
        }
        .frame(height: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("目标时区")
        .accessibilityValue(WorldClockOffset.label(seconds: selected))
        .accessibilityAdjustableAction { direction in
            guard let current = offsets.firstIndex(of: selected) else { return }
            let next = current + (direction == .increment ? 1 : -1)
            if offsets.indices.contains(next) { selected = offsets[next] }
        }
        .help("左右拖动或滚动切换时区")
    }
}
