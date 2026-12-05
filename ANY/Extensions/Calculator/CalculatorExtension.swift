import Charts
import Foundation
import Observation
import SwiftUI

@Observable
final class CalculatorExtension: ANYExtension {
    let manifest = ExtensionManifest(
        id: "calculator",
        title: "计算器",
        subtitle: "在搜索框中计算，并换算单位、日期、百分比和复利",
        icon: .symbol("plus.forwardslash.minus")
    )

    static let fractionDigitOptions = [0, 2, 4, 6, 10]

    let maximumFractionDigitsPref: Preference<Int>
    let usesGroupingSeparatorPref: Preference<Bool>
    let pixelsPerRemPref: Preference<Int>

    var maximumFractionDigits: Int {
        get { maximumFractionDigitsPref.value }
        set { maximumFractionDigitsPref.value = newValue }
    }

    var usesGroupingSeparator: Bool {
        get { usesGroupingSeparatorPref.value }
        set { usesGroupingSeparatorPref.value = newValue }
    }

    /// Pixels in 1 rem or 1 em. Matches the Raycast calculator default of 16.
    var pixelsPerRem: Int {
        get { pixelsPerRemPref.value }
        set { pixelsPerRemPref.value = newValue }
    }

    init(storage: ExtensionStorage = ExtensionStorage(extensionID: "calculator")) {
        maximumFractionDigitsPref = storage.preference("maximumFractionDigits", default: 10)
        usesGroupingSeparatorPref = storage.preference("usesGroupingSeparator", default: true)
        pixelsPerRemPref = storage.preference("pixelsPerRem", default: 16)
    }

    func activate(context: ExtensionContext) {
        context.capabilities.registerQueryCommand(
            manifest: manifest, keywords: ["calculator", "计算", "单位换算", "函数绘图"],
            placeholder: "输入算式、单位换算或函数…", examples: ["2 + 3 * 4", "10ft in m", "sin(x)"],
            results: evaluate
        )
        context.capabilities.register(instantProvider: InstantAnswerProvider(id: "eval", mode: .fast) { [weak self] query in
            self?.evaluate(query: query) ?? []
        })
        context.capabilities.register(selectionTool: SelectionTool(id: "plot", manifest: manifest, score: 1) { [self] query in
            guard let function = ExpressionEvaluator.functionOfX(query.text) else { return [] }
            return [plotItem(for: function)]
        })
        context.capabilities.register(selectionTool: SelectionTool(
            id: "calculator",
            title: "计算",
            symbol: "plus.forwardslash.minus",
            relevance: { selection in
                let text = selection.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let probe = NaturalContext(
                    now: Date(), timeZone: .current, maximumFractionDigits: 10,
                    usesGroupingSeparator: false, pixelsPerRem: 16
                )
                if let score = NaturalCalculator.selectionScore(for: text, context: probe) { return score }
                guard ExpressionEvaluator.looksLikeExpression(text),
                      let value = try? ExpressionEvaluator.evaluate(text),
                      value.isFinite
                else { return 0 }
                return 0.95
            },
            makeSession: { [weak self] context in
                CalculatorSelectionSession(ext: self, context: context)
            }
        ))
    }

    private func evaluate(query: SearchQuery) -> [ResultItem] {
        let expression = query.text
        if let function = ExpressionEvaluator.functionOfX(expression) {
            return [plotItem(for: function)]
        }
        if let natural = naturalAnswer(for: expression) {
            return [naturalItem(natural, expression: expression)]
        }
        guard ExpressionEvaluator.looksLikeExpression(expression),
              let value = try? ExpressionEvaluator.evaluate(expression),
              value.isFinite
        else { return [] }

        let display = format(value, forDisplay: true)
        let raw = format(value, forDisplay: false)

        return [
            ResultItem(
                id: "result",
                title: display,
                subtitle: "= \(expression)",
                icon: manifest.icon,
                kind: .instant(score: 1000),
                actions: [
                    .copy(raw, title: "复制结果", shortcut: nil),
                    .copy("\(expression) = \(raw)", title: "复制算式"),
                    ItemAction("用结果继续计算", systemImage: "arrow.turn.down.right") { _ in .setQuery(raw) },
                ],
                card: AnyView(CalculationCard(expression: expression, result: display))
            ),
        ]
    }

    private func naturalContext() -> NaturalContext {
        NaturalContext(
            now: Date(),
            timeZone: .current,
            maximumFractionDigits: maximumFractionDigits,
            usesGroupingSeparator: usesGroupingSeparator,
            pixelsPerRem: Double(max(pixelsPerRem, 1))
        )
    }

    fileprivate func naturalAnswer(for expression: String) -> NaturalAnswer? {
        NaturalCalculator.evaluate(expression, context: naturalContext())
    }

    private func naturalItem(_ answer: NaturalAnswer, expression: String) -> ResultItem {
        var actions = [
            ItemAction.copy(answer.copyText, title: "复制结果", shortcut: nil),
            ItemAction.copy("\(expression) = \(answer.copyText)", title: "复制算式"),
            ItemAction("用结果继续计算", systemImage: "arrow.turn.down.right") { _ in .setQuery(answer.copyText) },
        ]
        if let swap = answer.swapQuery {
            actions.append(ItemAction("对调单位", systemImage: "arrow.left.arrow.right") { _ in .setQuery(swap) })
        }
        return ResultItem(
            id: "result",
            title: answer.title,
            subtitle: "= \(expression)",
            icon: manifest.icon,
            kind: .instant(score: 1000),
            actions: actions,
            card: AnyView(CalculationCard(expression: expression, result: answer.title))
        )
    }

    private func plotItem(for function: String) -> ResultItem {
        let equation = "y = \(function)"
        return ResultItem(
            id: "plot",
            title: equation,
            subtitle: "函数图像",
            icon: .symbol("function"),
            kind: .instant(score: 1000),
            actions: [
                .copy(equation, title: "复制函数", shortcut: nil),
            ],
            card: AnyView(FunctionPlotCard(equation: equation, function: function))
        )
    }

    func makeSettingsView(context: SettingsContext) -> AnyView? {
        AnyView(CalculatorSettingsView(ext: self))
    }

    /// Display output follows the user's locale and grouping preference; copied output is plain digits.
    func format(_ value: Double, forDisplay: Bool) -> String {
        let magnitude = abs(value)
        if magnitude >= 1e15 || (magnitude < 1e-10 && magnitude > 0) {
            return String(format: "%.\(max(maximumFractionDigits, 1))g", value)
        }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = maximumFractionDigits
        if forDisplay {
            formatter.usesGroupingSeparator = usesGroupingSeparator
        } else {
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.usesGroupingSeparator = false
        }
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }
}

/// Evaluates selected math expressions inside the selection popup, proving smart relevance routing.
private final class CalculatorSelectionSession: SelectionSession {
    private let expression: String
    private let display: String
    private let raw: String

    init(ext: CalculatorExtension?, context: SelectionContext) {
        let expr = context.selection.text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.expression = expr
        if let natural = ext?.naturalAnswer(for: expr) ?? NaturalCalculator.evaluate(expr, context: NaturalContext(
            now: Date(), timeZone: .current, maximumFractionDigits: 10, usesGroupingSeparator: false, pixelsPerRem: 16
        )) {
            self.display = natural.title
            self.raw = natural.copyText
        } else if let value = try? ExpressionEvaluator.evaluate(expr), value.isFinite {
            self.display = ext?.format(value, forDisplay: true) ?? String(value)
            self.raw = ext?.format(value, forDisplay: false) ?? String(value)
        } else {
            self.display = "—"
            self.raw = ""
        }
    }

    var content: AnyView {
        AnyView(
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                CardHeader(symbol: "plus.forwardslash.minus", title: "计算结果")
                Text(display)
                    .font(Theme.Typography.display.monospacedDigit())
                    .textSelection(.enabled)
            }
            .padding(Theme.Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.fill.quaternary, in: Theme.itemShape(radius: Theme.Radius.card))
        )
    }

    var copyableText: String? { raw.isEmpty ? nil : raw }

    var actions: [ItemAction] {
        guard !raw.isEmpty else { return [] }
        return [
            .copy(raw, title: "复制结果", shortcut: nil),
            ItemAction("替换为结果", systemImage: "text.insert") { [raw] context in
                await ItemAction.paste(raw).handler(context)
            },
            .copy("\(expression) = \(raw)", title: "复制算式", shortcut: .init(.character("e"), modifiers: [.command])),
        ]
    }
}

private struct CalculatorSettingsView: View {
    @Bindable var ext: CalculatorExtension

    var body: some View {
        Section {
            Picker("最多小数位数", selection: $ext.maximumFractionDigits) {
                ForEach(CalculatorExtension.fractionDigitOptions, id: \.self) { digits in
                    Text(digits == 0 ? "取整" : "\(digits) 位").tag(digits)
                }
            }
            Toggle("显示千位分隔符", isOn: $ext.usesGroupingSeparator)
            Stepper(value: $ext.pixelsPerRem, in: 1...128) {
                Text("1 rem = \(ext.pixelsPerRem) px")
            }
            LabeledContent("示例", value: ext.format(1_234_567.891_234_5, forDisplay: true))
        } header: {
            Text("结果格式")
        } footer: {
            Text("支持四则、函数和函数图像，以及单位换算、日期与时长、百分比、小费、税和复利。复制结果时不带千分位。")
                .foregroundStyle(.secondary)
        }
    }
}

private struct CalculationCard: View {
    let expression: String
    let result: String

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            CardHeader(symbol: "plus.forwardslash.minus", title: "计算器")
            HStack(spacing: Theme.Space.l) {
                column(expression, caption: "算式", font: Theme.Typography.title, style: .secondary)
                Image(systemName: "arrow.right")
                    .font(Theme.Typography.bodyMedium)
                    .foregroundStyle(.tertiary)
                column(result, caption: "结果", font: Theme.Typography.display, style: .primary)
            }
            .frame(height: 56)
        }
    }

    private func column(_ text: String, caption: String, font: Font, style: HierarchicalShapeStyle) -> some View {
        VStack(spacing: Theme.Space.xs) {
            Text(text)
                .font(font.monospacedDigit())
                .foregroundStyle(style)
                .lineLimit(1)
                .minimumScaleFactor(0.4)
                .textSelection(.enabled)
            Text(caption)
                .font(Theme.Typography.caption)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
    }
}
