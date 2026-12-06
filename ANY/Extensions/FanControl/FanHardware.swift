import Foundation

nonisolated struct FanReading: Identifiable, Equatable, Sendable {
    let id: Int
    let actual: Double?
    let target: Double?
    let minimum: Int?
    let maximum: Int?
    let mode: Int?

    var limits: ClosedRange<Int>? {
        guard let minimum, let maximum, minimum > 0, maximum >= minimum else { return nil }
        return minimum...maximum
    }

    var canSetSpeed: Bool { limits != nil && target != nil && [0, 1, 3].contains(mode) }

    var manualStartingRPM: Int? {
        guard canSetSpeed, let limits, let target, let rpm = Int(exactly: target.rounded()) else { return nil }
        return min(limits.upperBound, max(limits.lowerBound, rpm))
    }
}

nonisolated enum FanControlError: String, LocalizedError {
    case unsupported, outOfRange, busy, alreadyManual, interrupted, temperature, reclaimed, restoreFailed

    var errorDescription: String? {
        switch self {
        case .unsupported: "这台 Mac 或所选风扇未提供可用的调速接口。"
        case .outOfRange: "目标转速超出了该风扇的可设范围。"
        case .busy: "另一个风扇调速操作正在进行，请稍后再试。"
        case .alreadyManual: "检测到手动风扇控制。请先恢复系统自动控制。"
        case .interrupted: "手动调速已结束。"
        case .temperature: "系统温度压力较高，风扇已交由 macOS 控制。"
        case .reclaimed: "未能维持目标转速，风扇已交由 macOS 控制。"
        case .restoreFailed: "未能确认已恢复系统自动控制，请再次尝试恢复。"
        }
    }
}

nonisolated protocol FanSMC {
    func key(_ name: String) throws -> AppleSMC.Key
    func optionalKey(_ name: String) throws -> AppleSMC.Key?
    func read(_ key: AppleSMC.Key) throws -> Double
    func write(_ value: Int, to key: AppleSMC.Key) throws
}

extension AppleSMC: FanSMC {}

nonisolated final class FanHardware {
    private let smc: any FanSMC

    init(smc: any FanSMC) { self.smc = smc }
    convenience init() throws { self.init(smc: try AppleSMC()) }

    func readings() throws -> [FanReading] {
        try fanIndices().map { index in
            let mode = try? modeKey(index)
            let target = try? smc.key(fanKey(index, "Tg"))
            return FanReading(
                id: index,
                actual: try? smc.read(smc.key(fanKey(index, "Ac"))),
                target: target.flatMap { try? smc.read($0) },
                minimum: rpmLimit(try? smc.read(smc.key(fanKey(index, "Mn"))), rounding: .up),
                maximum: rpmLimit(try? smc.read(smc.key(fanKey(index, "Mx"))), rounding: .down),
                mode: mode.flatMap { try? Int(exactly: smc.read($0)) }
            )
        }
    }

    // Only the helper's serial worker mutates a hardware session.
    private struct Target {
        let mode: AppleSMC.Key
        let key: AppleSMC.Key
        let rpm: Int
    }
    private var targets: [Int: Target] = [:]
    private var ownedDiagnostic: AppleSMC.Key?

    var hasManualTargets: Bool { !targets.isEmpty }

    func setTarget(fan index: Int, rpm: Int, checkSession: () throws -> Void) throws {
        let fans = try readings()
        guard let fan = fans.first(where: { $0.id == index }), fan.canSetSpeed, let limits = fan.limits,
              let mode = try modeKey(index) else { throw FanControlError.unsupported }
        guard limits.contains(rpm) else { throw FanControlError.outOfRange }

        let target = try smc.key(fanKey(index, "Tg"))
        _ = try AppleSMC.encode(rpm, key: target)
        _ = try AppleSMC.encode(1, key: mode)
        let diagnostic = try smc.optionalKey("Ftst")
        guard !fans.contains(where: { targets[$0.id] == nil && ($0.mode == 1 || $0.mode == 2) }),
              try ownedDiagnostic != nil || (diagnostic.map(smc.read) ?? 0) == 0 else {
            throw FanControlError.alreadyManual
        }
        try checkSession()
        let previous = targets[index]
        do {
            if previous == nil {
                do {
                    try smc.write(1, to: mode)
                } catch SMCError.firmware(_, 0x82) {
                    guard let diagnostic else { throw SMCError.firmware(mode.name, 0x82) }
                    if ownedDiagnostic == nil {
                        try smc.write(1, to: diagnostic)
                        ownedDiagnostic = diagnostic
                    }
                    try retryModeWrite(mode, checkSession: checkSession)
                }
            }
            targets[index] = Target(mode: mode, key: target, rpm: rpm)
            try smc.write(rpm, to: target)
            try waitForTarget(rpm, mode: mode, target: target, checkSession: checkSession)
        } catch {
            // A refused update can leave the previous target fully intact.
            if let previous, (try? targetMatches(previous.rpm, mode: mode, target: target)) == true {
                targets[index] = previous
            } else {
                let modes = targets[index].map { [$0.mode] } ?? []
                let lastFan = targets.keys.allSatisfy { $0 == index }
                try returnToSystem(modes: modes, diagnostic: lastFan ? ownedDiagnostic : nil)
                targets.removeValue(forKey: index)
                if lastFan { ownedDiagnostic = nil }
            }
            throw error
        }
    }

    func verifyTargets() throws {
        for target in targets.values {
            guard try targetMatches(target.rpm, mode: target.mode, target: target.key) else {
                throw FanControlError.reclaimed
            }
        }
    }

    func releaseTargets() throws {
        try returnToSystem(modes: targets.values.map(\.mode), diagnostic: ownedDiagnostic)
        targets.removeAll()
        ownedDiagnostic = nil
    }

    func restoreAutomatic() throws {
        let modes = try fanIndices().compactMap(modeKey)
        guard !modes.isEmpty else { throw FanControlError.unsupported }
        try returnToSystem(modes: modes, diagnostic: smc.optionalKey("Ftst"))
    }

    func isAutomatic(fan index: Int) throws -> Bool {
        guard let mode = try modeKey(index), isAutomatic(mode) else { return false }
        return try (smc.optionalKey("Ftst").map(smc.read) ?? 0) == 0
    }

    private func returnToSystem(modes: [AppleSMC.Key], diagnostic: AppleSMC.Key?) throws {
        for _ in 0..<12 {
            for mode in modes where !isAutomatic(mode) {
                try? smc.write(0, to: mode)
            }
            if let diagnostic, (try? smc.read(diagnostic)) != 0 {
                try? smc.write(0, to: diagnostic)
            }
            let diagnosticReleased = diagnostic.map { (try? smc.read($0)) == 0 } ?? true
            if modes.allSatisfy(isAutomatic) && diagnosticReleased { return }
            Thread.sleep(forTimeInterval: 0.25)
        }
        throw FanControlError.restoreFailed
    }

    private func isAutomatic(_ mode: AppleSMC.Key) -> Bool {
        guard let value = try? smc.read(mode) else { return false }
        return value == 0 || value == 3
    }

    private func retryModeWrite(_ mode: AppleSMC.Key, checkSession: () throws -> Void) throws {
        let clock = ContinuousClock()
        let end = clock.now + .seconds(6)
        while true {
            try checkSession()
            do {
                return try smc.write(1, to: mode)
            } catch SMCError.firmware(_, 0x82) where clock.now < end {
                Thread.sleep(forTimeInterval: 0.25)
            }
        }
    }

    private func waitForTarget(_ rpm: Int, mode: AppleSMC.Key, target: AppleSMC.Key, checkSession: () throws -> Void) throws {
        for _ in 0..<12 {
            try checkSession()
            if try targetMatches(rpm, mode: mode, target: target) { return }
            Thread.sleep(forTimeInterval: 0.25)
        }
        throw FanControlError.reclaimed
    }

    private func targetMatches(_ rpm: Int, mode: AppleSMC.Key, target: AppleSMC.Key) throws -> Bool {
        try smc.read(mode) == 1 && abs(smc.read(target) - Double(rpm)) <= 1
    }

    private func fanIndices() throws -> Range<Int> {
        let count = try smc.read(smc.key("FNum"))
        guard let count = Int(exactly: count), (0...16).contains(count) else { throw SMCError.invalidValue("FNum") }
        return 0..<count
    }

    private func modeKey(_ index: Int) throws -> AppleSMC.Key? {
        try smc.optionalKey(fanKey(index, "Md")) ?? smc.optionalKey(fanKey(index, "md"))
    }

    private func fanKey(_ index: Int, _ suffix: String) -> String {
        "F\(String(index, radix: 16, uppercase: true))\(suffix)"
    }

    private func rpmLimit(_ rpm: Double?, rounding: FloatingPointRoundingRule) -> Int? {
        rpm.flatMap { Int(exactly: $0.rounded(rounding)) }
    }
}
