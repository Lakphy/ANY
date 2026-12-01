import SwiftUI

struct FanControlView: View {
    let control: FanControl
    @State private var snapshot: Result<[FanReading], Error>?

    private var fans: [FanReading] { (try? snapshot?.get()) ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            status

            if control.isEnabled {
                switch snapshot {
                case nil:
                    ProgressView("正在读取风扇…").controlSize(.small)
                case .failure(let error):
                    Text(error.localizedDescription).foregroundStyle(.secondary)
                case .success(let fans) where fans.isEmpty:
                    Text("这台 Mac 没有风扇。").foregroundStyle(.secondary)
                case .success(let fans):
                    ForEach(fans) { fan in
                        FanSpeedRow(fan: fan, canSet: control.operation == nil && !hasManualFan) { rpm in
                            control.set(rpm, for: fan)
                        }
                    }
                }
            }
        }
        .font(Theme.Typography.body)
        .task(id: control.isEnabled) {
            guard control.isEnabled else { return }
            while !Task.isCancelled {
                let result = await control.readings()
                guard !Task.isCancelled else { return }
                snapshot = result
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var hasManualFan: Bool { fans.contains { $0.mode == 1 || $0.mode == 2 } }

    private var status: some View {
        HStack(alignment: .top, spacing: Theme.Space.m) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                if !control.isEnabled {
                    Text("风扇控制扩展已停用。")
                } else if case .set(let id, let rpm) = control.operation {
                    if let fan = fans.first(where: { $0.id == id }), fan.isManual,
                       let target = fan.target, abs(target - Double(rpm)) <= 1 {
                        Text("风扇 \(id + 1) 的目标转速已设为 \(rpm) RPM。")
                    } else {
                        Text("正在应用转速…")
                    }
                } else if control.operation == .restore {
                    Text("正在恢复系统自动控制…")
                } else if let message = control.message {
                    Text(message).foregroundStyle(control.hasError ? .primary : .secondary)
                }

                if fans.contains(where: \.canSetSpeed), control.isEnabled {
                    Text("手动调速最长持续 5 分钟。")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if control.isEnabled && (control.operation != nil || fans.contains { $0.mode != nil }) {
                Button("恢复系统自动") { control.restore() }
                    .disabled(control.operation == .restore)
            }
        }
    }
}

private struct FanSpeedRow: View {
    let fan: FanReading
    let canSet: Bool
    let setSpeed: (Int) -> Void
    @State private var input = ""

    private var validRPM: Int? {
        guard let rpm = Int(input.trimmingCharacters(in: .whitespacesAndNewlines)),
              fan.limits?.contains(rpm) == true else { return nil }
        return rpm
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text("风扇 \(fan.id + 1)").font(Theme.Typography.headline)
                    Text(modeLabel).foregroundStyle(.secondary)
                }
                Spacer()
                reading("实时转速", fan.actual)
                reading("目标转速", fan.target)
            }

            if let limits = fan.limits, fan.canSetSpeed {
                Divider()
                HStack(spacing: Theme.Space.s) {
                    Text("\(limits.lowerBound)–\(limits.upperBound) RPM")
                        .foregroundStyle(.secondary)
                    Spacer()
                    TextField("目标 RPM", text: $input)
                        .textFieldStyle(.roundedBorder)
                        .monospacedDigit()
                        .frame(width: 98)
                        .accessibilityLabel("风扇 \(fan.id + 1) 的目标 RPM")
                        .disabled(!canSet)
                        .onSubmit(apply)
                    Button("设定转速", action: apply)
                        .disabled(!canSet || validRPM == nil)
                }
            } else {
                Text("此风扇目前无法调速。").foregroundStyle(.secondary)
            }
        }
        .padding(Theme.Metrics.cardPadding)
        .background(.fill.quaternary, in: Theme.itemShape(radius: Theme.Radius.card))
    }

    private var modeLabel: String {
        switch fan.mode {
        case 0, 3: "系统自动"
        case 1: "手动控制"
        default: "模式未知"
        }
    }

    private func reading(_ label: String, _ rpm: Double?) -> some View {
        VStack(alignment: .trailing, spacing: Theme.Space.xs) {
            Text(rpm.map { "\($0.formatted(.number.precision(.fractionLength(0)))) RPM" } ?? "—")
                .font(Theme.Typography.bodySemibold)
                .monospacedDigit()
            Text(label).font(Theme.Typography.caption).foregroundStyle(.secondary)
        }
        .frame(minWidth: 90, alignment: .trailing)
    }

    private func apply() {
        guard canSet, let validRPM else { return }
        setSpeed(validRPM)
    }
}
