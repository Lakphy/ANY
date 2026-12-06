import Testing
@testable import ANY

@MainActor
struct FanControlTests {
    @Test("Fan search opens the hardware controls through the registered command")
    func launcherCommand() async throws {
        let services = makeIsolatedServices()
        let host = SpyExtensionHost()
        let ext = FanControlExtension()
        ext.activate(context: ExtensionContext(extensionID: ext.manifest.id, services: services, host: host))
        let engine = SearchEngine(capabilities: services.capabilities, commands: services.commands, usage: UsageStore(defaults: services.defaults))
        let results = await engine.sections(for: SearchQuery(raw: "风扇"))
        #expect(results.flatMap(\.items).contains { $0.id == "fan-control/open" })

        let command = try #require(services.capabilities.command(qualifiedID: "fan-control/open"))
        let outcome = await command.descriptor.run(CommandInvocation(argument: nil, query: "风扇", host: host))
        guard case .push(.detail(let page)) = outcome else {
            Issue.record("The fan command should open its detail page")
            return
        }
        #expect(page.title == "风扇控制")
    }

    @Test("Fan readings preserve zero RPM and resolve either spelling of the SMC mode key")
    func fanReadings() throws {
        let smc = TestFanSMC()
        smc.values["F0Ac"] = 0
        smc.values["F0md"] = smc.values.removeValue(forKey: "F0Md")
        smc.values.removeValue(forKey: "F0Mx")

        let fan = try #require(FanHardware(smc: smc).readings().first)
        #expect(fan.actual == 0)
        #expect(fan.mode == 0)
        #expect(!fan.canSetSpeed)

        smc.values["FNum"] = 0
        #expect(try FanHardware(smc: smc).readings().isEmpty)
    }

    @Test("Targets outside hardware limits never write SMC keys")
    func targetValidation() throws {
        let smc = TestFanSMC()
        #expect(throws: FanControlError.outOfRange) {
            try FanHardware(smc: smc).setTarget(fan: 0, rpm: 900, checkSession: {})
        }
        #expect(smc.writes.isEmpty)
    }

    @Test("Switching to manual starts each adjustable fan at its own bounded target")
    func manualStartingSpeeds() throws {
        let smc = TestFanSMC()
        smc.addSecondFan()
        let hardware = FanHardware(smc: smc)
        smc.values["F0Tg"] = 0
        smc.values["F1Tg"] = 2700.6
        #expect(try hardware.readings().map(\.manualStartingRPM) == [1200, 2701])
        smc.values["F0Tg"] = 6000
        smc.values["F1Md"] = 2
        #expect(try hardware.readings().map(\.manualStartingRPM) == [5700, nil])
    }

    @Test("Switching to automatic releases all fans and clears diagnostic mode")
    func restoreAllFans() throws {
        let smc = TestFanSMC()
        smc.addSecondFan()
        smc.values["Ftst"] = 1
        smc.values["F0Md"] = 1
        smc.values["F1Md"] = 1
        let hardware = FanHardware(smc: smc)
        try hardware.restoreAutomatic()
        #expect(try hardware.isAutomatic(fan: 0))
        #expect(try hardware.isAutomatic(fan: 1))
        #expect(smc.writes == ["F0Md=0", "F1Md=0", "Ftst=0"])
    }

    @Test("A rejected target restores manual mode and any diagnostic state the session enabled")
    func rollbackAfterTargetFailure() throws {
        let smc = TestFanSMC()
        smc.values["Ftst"] = 0
        smc.rejectManualUntilDiagnostic = true
        smc.rejectedKey = "F0Tg"

        #expect(throws: SMCError.self) {
            try FanHardware(smc: smc).setTarget(fan: 0, rpm: 3600, checkSession: {})
        }
        #expect(smc.writes == ["Ftst=1", "F0Md=1", "F0Md=0", "Ftst=0"])
        #expect(try FanHardware(smc: smc).isAutomatic(fan: 0))
    }

    @Test("Both fans can be adjusted repeatedly in one diagnostic session")
    func independentTargets() throws {
        let smc = TestFanSMC()
        smc.addSecondFan()
        smc.values["Ftst"] = 0
        smc.rejectManualUntilDiagnostic = true
        let hardware = FanHardware(smc: smc)

        try hardware.setTarget(fan: 0, rpm: 4000) {}
        try hardware.setTarget(fan: 1, rpm: 3100) {}
        try hardware.setTarget(fan: 0, rpm: 3700) {}
        try hardware.verifyTargets()
        #expect(smc.writes == ["Ftst=1", "F0Md=1", "F0Tg=4000", "F1Md=1", "F1Tg=3100", "F0Tg=3700"])

        try hardware.releaseTargets()
        #expect(try hardware.isAutomatic(fan: 0))
        #expect(try hardware.isAutomatic(fan: 1))
        #expect(smc.writes.last == "Ftst=0")
    }

    @Test("A failed second fan and a rejected retune leave the first target intact")
    func isolatedRollback() throws {
        let smc = TestFanSMC()
        smc.addSecondFan()
        smc.values["Ftst"] = 0
        smc.rejectManualUntilDiagnostic = true
        let hardware = FanHardware(smc: smc)
        try hardware.setTarget(fan: 0, rpm: 3600) {}
        smc.rejectedKey = "F1Tg"
        #expect(throws: SMCError.self) { try hardware.setTarget(fan: 1, rpm: 3000) {} }
        #expect(smc.values["F1Md"] == 0)
        #expect(smc.values["Ftst"] == 1)
        smc.rejectedKey = "F0Tg"
        #expect(throws: SMCError.self) { try hardware.setTarget(fan: 0, rpm: 4000) {} }
        #expect(smc.values["F0Tg"] == 3600)
        try hardware.verifyTargets()
        try hardware.releaseTargets()
        #expect(try hardware.isAutomatic(fan: 0))
    }

    @Test("Manual control owned elsewhere is preserved")
    func externalControl() throws {
        let smc = TestFanSMC()
        smc.addSecondFan()
        smc.values["F1Md"] = 1
        let hardware = FanHardware(smc: smc)
        #expect(throws: FanControlError.alreadyManual) { try hardware.setTarget(fan: 0, rpm: 4000) {} }
        try hardware.releaseTargets()
        #expect(smc.writes.isEmpty)
    }

    @Test("Monitoring detects either target being reclaimed")
    func reclaimedTarget() throws {
        let smc = TestFanSMC()
        smc.addSecondFan()
        let hardware = FanHardware(smc: smc)
        try hardware.setTarget(fan: 0, rpm: 3300) {}
        try hardware.setTarget(fan: 1, rpm: 3100) {}
        smc.values["F0Tg"] = 3000
        #expect(throws: FanControlError.reclaimed) { try hardware.verifyTargets() }
        try hardware.releaseTargets()
        #expect(try hardware.isAutomatic(fan: 0))
        #expect(try hardware.isAutomatic(fan: 1))
    }

    @Test("Ending a manual session returns mode to automatic without writing an idle target")
    func restoreAfterInterruption() throws {
        let smc = TestFanSMC()
        #expect(throws: FanControlError.interrupted) {
            try FanHardware(smc: smc).setTarget(fan: 0, rpm: 4000) {
                if smc.values["F0Tg"] == 4000 { throw FanControlError.interrupted }
            }
        }
        #expect(smc.writes == ["F0Md=1", "F0Tg=4000", "F0Md=0"])
        #expect(try FanHardware(smc: smc).isAutomatic(fan: 0))
    }
}

private nonisolated final class TestFanSMC: FanSMC {
    var values: [String: Double] = [
        "FNum": 1, "F0Ac": 1800, "F0Tg": 1800, "F0Mn": 1200, "F0Mx": 5700, "F0Md": 0,
    ]
    func addSecondFan() {
        values["FNum"] = 2
        values.merge(["F1Ac": 1600, "F1Tg": 1600, "F1Mn": 1000, "F1Mx": 3400, "F1Md": 0]) { _, new in new }
    }

    var writes: [String] = []
    var rejectManualUntilDiagnostic = false
    var rejectedKey: String?

    func key(_ name: String) throws -> AppleSMC.Key {
        guard let key = try optionalKey(name) else { throw SMCError.firmware(name, 0x84) }
        return key
    }

    func optionalKey(_ name: String) throws -> AppleSMC.Key? {
        guard values[name] != nil else { return nil }
        let isRPM = ["Ac", "Tg", "Mn", "Mx"].contains { name.hasSuffix($0) }
        return AppleSMC.Key(name: name, code: AppleSMC.fourCC(name), size: isRPM ? 4 : 1,
                            type: AppleSMC.fourCC(isRPM ? "flt " : "ui8 "))
    }

    func read(_ key: AppleSMC.Key) throws -> Double {
        guard let value = values[key.name] else { throw SMCError.invalidValue(key.name) }
        return value
    }

    func write(_ value: Int, to key: AppleSMC.Key) throws {
        if key.name == rejectedKey {
            throw SMCError.firmware(key.name, 0x86)
        }
        if rejectManualUntilDiagnostic, key.name == "F0Md", value == 1, values["Ftst"] != 1 {
            throw SMCError.firmware(key.name, 0x82)
        }
        values[key.name] = Double(value)
        writes.append("\(key.name)=\(value)")
    }
}
