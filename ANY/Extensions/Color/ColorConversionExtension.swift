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
        return [item(for: color, original: query.text)]
    }

    func makeSettingsView(context: SettingsContext) -> AnyView? {
        AnyView(Section {
            LabeledContent("示例", value: "#FF6363")
        } footer: {
            Text("在搜索框输入 #FF6363、rgb(255, 99, 99) 或 oklch(0.7 0.15 30) 即可预览，并复制为 HEX、RGB、HSL、HWB、Lab、LCH、OKLab 或 OKLCH。从屏幕取色仍使用「屏幕取色」。")
                .foregroundStyle(.secondary)
        })
    }

    private static func item(for color: ColorValue, original: String) -> ResultItem {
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
            allowsTextSelection: true,
            expandedPage: {
                let editor = ColorConversionEditor(original: original, color: color)
                return .detail(DetailPage(title: "色值转换", icon: manifestIcon, actions: editor.actions) {
                    ColorEditorView(editor: editor)
                })
            }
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
            ColorLines(lines: lines, selected: color.format)
        }
    }
}

/// Keep the exact input until a control edits it. Changing notation should not round
/// the underlying channels or clip a wide-gamut Lab color to the preview's sRGB.
@Observable
final class ColorConversionEditor {
    let original: String
    private(set) var input: String
    private(set) var color: ColorValue
    private(set) var isValid = true

    init(original: String, color: ColorValue) {
        self.original = original
        self.input = original
        self.color = color
    }

    func edit(_ text: String) {
        input = text
        let parsed = ColorConversion.parse(text)
        isValid = parsed != nil
        if let parsed { color = parsed }
    }

    func select(_ format: ColorFormat) {
        color.format = format
        input = color.string(as: format)
        isValid = true
    }

    func adjust(_ channel: WritableKeyPath<ColorValue, Double>, to value: Double) {
        color[keyPath: channel] = min(1, max(0, value))
        select(color.format)
    }

    var output: String? { isValid ? color.string(as: color.format) : nil }

    var actions: [ItemAction] {
        [
            ItemAction("复制当前色值", systemImage: "doc.on.doc") { context in
                guard let output = self.output else { return .keepOpen }
                return await ItemAction.copy(output).handler(context)
            },
            ItemAction("粘贴到当前应用", systemImage: "doc.on.clipboard") { context in
                guard let output = self.output else { return .keepOpen }
                return await ItemAction.paste(output).handler(context)
            },
        ]
    }
}

private struct ColorEditorView: View {
    let editor: ColorConversionEditor

    var body: some View {
        let color = editor.color
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack(spacing: Theme.Space.m) {
                ColorSwatch(red: color.red, green: color.green, blue: color.blue, alpha: color.alpha)
                TextField("色值", text: Binding(get: { editor.input }, set: editor.edit))
                    .textFieldStyle(.roundedBorder)
                    .font(Theme.Typography.body.monospaced())
                Picker("色值格式", selection: Binding(get: { editor.color.format }, set: editor.select)) {
                    ForEach(ColorFormat.allCases) { format in Text(format.title).tag(format) }
                }
                .labelsHidden()
                .fixedSize()
                Button("还原") { editor.edit(editor.original) }
                    .help("还原为 \(editor.original)")
            }
            Grid(horizontalSpacing: Theme.Space.l, verticalSpacing: Theme.Space.s) {
                GridRow {
                    channel("红", \.red)
                    channel("绿", \.green)
                }
                GridRow {
                    channel("蓝", \.blue)
                    channel("不透明度", \.alpha, percent: true)
                }
            }
            Divider()
            if editor.isValid {
                ColorLines(lines: color.lines, selected: color.format, showsCopy: true)
            } else {
                Text("请输入完整色值，例如 #FF6363 或 rgb(255 99 99 / 50%)。")
                    .font(Theme.Typography.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func channel(_ title: String, _ key: WritableKeyPath<ColorValue, Double>, percent: Bool = false) -> some View {
        let maximum = percent ? 100.0 : 255.0
        let value = Binding(
            get: { min(1, max(0, editor.color[keyPath: key])) * maximum },
            set: { editor.adjust(key, to: $0 / maximum) }
        )
        return HStack(spacing: Theme.Space.s) {
            Text(title).frame(width: 52, alignment: .leading)
            Slider(value: value, in: 0...maximum, step: 1)
                .accessibilityLabel(title)
            Text(verbatim: "\(Int(value.wrappedValue.rounded()))" + (percent ? "%" : ""))
                .frame(width: 38, alignment: .trailing)
        }
        .font(Theme.Typography.callout.monospacedDigit())
        .foregroundStyle(.secondary)
    }
}

private struct ColorLines: View {
    let lines: [ColorFormatLine]
    let selected: ColorFormat
    var showsCopy = false
    @State private var copied: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            ForEach(lines) { line in
                HStack(spacing: Theme.Space.s) {
                    Text(line.format.title)
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.tertiary)
                        .frame(width: 52, alignment: .leading)
                    Text(verbatim: line.text)
                        .font(line.format == selected ? Theme.Typography.bodyMedium.monospaced() : Theme.Typography.body.monospaced())
                        .foregroundStyle(line.format == selected ? .primary : .secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .textSelection(.enabled)
                    if showsCopy {
                        Spacer(minLength: 0)
                        Button {
                            Pasteboard.copy(line.text)
                            copied = line.text
                        } label: {
                            Image(systemName: copied == line.text ? "checkmark" : "doc.on.doc")
                                .frame(width: 24, height: 22)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .help("复制 \(line.format.title)")
                        .accessibilityLabel("复制 \(line.format.title)")
                    }
                }
            }
        }
        .task(id: copied) {
            guard copied != nil else { return }
            try? await Task.sleep(for: .seconds(1.4))
            if !Task.isCancelled { copied = nil }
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
