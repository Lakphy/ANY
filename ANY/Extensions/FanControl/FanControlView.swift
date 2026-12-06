import SwiftUI

struct FanControlView: View {
    let control: FanControl
    @State private var serviceEnabled = Permissions.fan.status == .enabled
    @State private var snapshot: Result<[FanReading], Error>?

    private var fans: [FanReading] { (try? snapshot?.get()) ?? [] }
    private var showsManual: Bool { control.isManual || fans.contains { $0.mode == 1 || $0.mode == 2 } }
    private var canAdjust: Bool { serviceEnabled && control.isManual && !control.isRestoring }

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
                        FanSpeedRow(fan: fan, pendingRPM: control.pendingRPM[fan.id],
                                    appliedRPM: control.appliedRPM[fan.id], error: control.errors[fan.id],
                                    canAdjust: canAdjust) { rpm in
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
                serviceEnabled = Permissions.fan.status == .enabled
                let result = await control.readings()
                guard !Task.isCancelled else { return }
                snapshot = result
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            if !control.isEnabled {
                Text("风扇控制扩展已停用。")
            } else {
                let hasSwitch = showsManual || fans.contains { $0.manualStartingRPM != nil }
                if hasSwitch {
                    Toggle("手动调速", isOn: Binding(
                        get: { showsManual },
                        set: { manual in
                            if manual { control.enableManual(for: fans) } else { control.restore() }
                        }
                    ))
                    .toggleStyle(.switch)
                    .disabled(!serviceEnabled || control.isRestoring)
                }

                if control.isRestoring {
                    Text("正在恢复系统自动控制…")
                } else if !serviceEnabled && hasSwitch {
                    Text("请在 ANY 设置的「权限」中启用「后台服务」。")
                } else if let message = control.message {
                    Text(message)
                } else if control.isManual {
                    Text("手动调速没有时限。退出 ANY、从睡眠唤醒或系统温度压力过高时，会恢复系统自动控制。")
                        .foregroundStyle(.secondary)
                } else if showsManual {
                    Text("检测到风扇已被接管。关闭手动调速可恢复系统自动控制。")
                } else if hasSwitch {
                    Text("macOS 会自动调节风扇转速。").foregroundStyle(.secondary)
                }
                if control.canRetryRestore && !showsManual && !control.isRestoring && serviceEnabled {
                    Button("恢复系统自动") { control.restore() }
                }
            }
        }
    }
}

private struct FanSpeedRow: View {
    let fan: FanReading
    let pendingRPM: Int?
    let appliedRPM: Int?
    let error: String?
    let canAdjust: Bool
    let setSpeed: (Int) -> Void
    @State private var draft: Int?
    @State private var isDragging = false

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
                let rpm = displayedRPM(in: limits)
                HStack(spacing: Theme.Space.s) {
                    if limits.lowerBound < limits.upperBound {
                        Text("\(limits.lowerBound)").font(Theme.Typography.caption)
                        Slider(value: Binding(
                            get: { Double(rpm) },
                            set: { draft = Int($0.rounded()) }
                        ), in: Double(limits.lowerBound)...Double(limits.upperBound)) { editing in
                            isDragging = editing
                            if !editing { submitDraft() }
                        }
                        .accessibilityLabel("风扇 \(fan.id + 1) 的目标转速")
                        .accessibilityValue("\(rpm) RPM")
                        .onChange(of: draft) {
                            // Keyboard and accessibility adjustments can arrive without a drag.
                            if !isDragging { submitDraft() }
                        }
                        Text("\(limits.upperBound)").font(Theme.Typography.caption)
                    } else {
                        Button("设为 \(rpm) RPM") { setSpeed(rpm) }
                    }
                    Spacer(minLength: Theme.Space.s)
                    Text(pendingRPM == nil ? "\(rpm) RPM" : "正在设定 \(rpm) RPM…")
                        .monospacedDigit()
                }
                .disabled(!canAdjust || pendingRPM != nil)
                .onChange(of: canAdjust) {
                    if !canAdjust {
                        draft = nil
                        isDragging = false
                    }
                }
            } else {
                Text("此风扇目前无法调速。").foregroundStyle(.secondary)
            }
            if let error { Text(error).foregroundStyle(.secondary) }
        }
        .padding(Theme.Metrics.cardPadding)
        .background(.fill.quaternary, in: Theme.itemShape(radius: Theme.Radius.card))
    }

    private var modeLabel: String {
        switch fan.mode {
        case 0, 3: "系统自动"
        case 1: "手动控制"
        case 2: "模式 2（暂不可调）"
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

    private func displayedRPM(in limits: ClosedRange<Int>) -> Int {
        let measured = (fan.target ?? fan.actual).flatMap { Int(exactly: $0.rounded()) }
        return min(limits.upperBound, max(limits.lowerBound, draft ?? pendingRPM ?? appliedRPM ?? measured ?? limits.lowerBound))
    }

    private func submitDraft() {
        guard let draft else { return }
        self.draft = nil
        guard canAdjust, pendingRPM == nil else { return }
        setSpeed(draft)
    }
}
