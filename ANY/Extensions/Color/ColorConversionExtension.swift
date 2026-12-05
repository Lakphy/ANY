import SwiftUI

/// Root-search preview for a typed color. Screen sampling stays in `ColorPickerExtension`.
final class ColorConversionExtension: ANYExtension {
    let manifest = ExtensionManifest(
        id: "color-conversion",
        title: "色值转换",
        subtitle: "在搜索框预览并转换 HEX、RGB、HSL、HWB、Lab、LCH、OKLab、OKLCH",
        icon: .symbol("paintpalette")
    )

    func activate(context: ExtensionContext) {
        context.capabilities.registerQueryCommand(
            manifest: manifest, keywords: ["color conversion", "颜色转换"],
            placeholder: "输入 HEX、RGB 或其他色值…",
            examples: ["#FF6363", "rgb(255 128 0 / 40%)", "oklch(0.65 0.08 250)"],
            results: Self.items
        )
        context.capabilities.registerCardProvider(
            id: "convert",
            manifest: manifest,
            canHandle: { ColorConversion.canHandle($0) }, items: Self.items
        )
    }

    private static func items(for query: SearchQuery) -> [ResultItem] {
        guard let color = ColorConversion.parse(query.text) else { return [] }
        return [item(for: color)]
    }

    func makeSettingsView(context: SettingsContext) -> AnyView? {
        AnyView(Section {
            LabeledContent("示例", value: "#FF6363")
        } footer: {
            Text("在搜索框输入 #FF6363、rgb(255, 99, 99) 或 oklch(0.7 0.15 30) 即可预览，并复制为 HEX、RGB、HSL、HWB、Lab、LCH、OKLab 或 OKLCH。从屏幕取色仍使用「屏幕取色」。")
                .foregroundStyle(.secondary)
        })
    }

    private static func item(for color: ColorValue) -> ResultItem {
        let lines = color.lines
        let hex = lines.first { $0.format == .hex }?.text ?? color.string(as: .hex)
        var actions = lines.map { line in
            ItemAction.copy(line.text, title: "复制 \(line.format.title)", shortcut: nil)
        }
        actions.insert(.paste(hex), at: 1)
        return ResultItem(
            id: "preview",
            title: hex,
            subtitle: "色值转换",
            icon: manifestIcon,
            kind: .instant(score: 1000),
            actions: actions,
            card: AnyView(ColorConversionCard(color: color, lines: lines)),
            allowsTextSelection: true
        )
    }

    private static let manifestIcon = ItemIcon.symbol("paintpalette")
}

private struct ColorConversionCard: View {
    let color: ColorValue
    let lines: [ColorFormatLine]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            CardHeader(symbol: "paintpalette", title: "色值转换") {
                Text(color.format.title)
            }
            HStack(alignment: .center, spacing: Theme.Space.l) {
                ColorSwatch(red: color.red, green: color.green, blue: color.blue, alpha: color.alpha)
                VStack(alignment: .leading, spacing: Theme.Space.xxs) {
                    Text(verbatim: color.string(as: color.format))
                        .font(Theme.Typography.title.monospaced())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .textSelection(.enabled)
                    Text("预览")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                ForEach(lines) { line in
                    HStack(spacing: Theme.Space.s) {
                        Text(line.format.title)
                            .font(Theme.Typography.caption)
                            .foregroundStyle(.tertiary)
                            .frame(width: 52, alignment: .leading)
                        Text(verbatim: line.text)
                            .font(line.format == color.format ? Theme.Typography.bodyMedium.monospaced() : Theme.Typography.body.monospaced())
                            .foregroundStyle(line.format == color.format ? .primary : .secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }
}

/// The swatch is the one place a real color is drawn. The rest of the card stays on the gray theme.
/// A checkerboard shows through when the color has alpha.
private struct ColorSwatch: View {
    let red: Double
    let green: Double
    let blue: Double
    let alpha: Double

    private let side: CGFloat = 44

    var body: some View {
        let shape = Theme.itemShape(radius: Theme.Radius.tile(side))
        ZStack {
            shape.fill(.fill.quaternary)
            Canvas { context, size in
                let cell: CGFloat = 7
                let columns = Int((size.width / cell).rounded(.up))
                let rows = Int((size.height / cell).rounded(.up))
                for row in 0..<rows {
                    for column in 0..<columns where (row + column).isMultiple(of: 2) {
                        let rect = CGRect(x: CGFloat(column) * cell, y: CGFloat(row) * cell, width: cell, height: cell)
                        context.fill(Path(rect), with: .color(.primary.opacity(0.12)))
                    }
                }
            }
            .clipShape(shape)
            shape.fill(Color(.sRGB, red: clamped(red), green: clamped(green), blue: clamped(blue), opacity: clamped(alpha)))
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.separator, lineWidth: 0.5))
        .accessibilityHidden(true)
    }

    private func clamped(_ value: Double) -> Double { min(1, max(0, value)) }
}
