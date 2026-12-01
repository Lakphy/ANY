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
            try FanHardware(smc: smc).runManual(fan: 0, rpm: 900, checkSession: {})
        }
        #expect(smc.writes.isEmpty)
    }

    @Test("A rejected target restores manual mode and any diagnostic state the session enabled")
    func rollbackAfterTargetFailure() throws {
        let smc = TestFanSMC()
        smc.values["Ftst"] = 0
        smc.rejectManualUntilDiagnostic = true
        smc.rejectedKey = "F0Tg"

        #expect(throws: SMCError.self) {
            try FanHardware(smc: smc).runManual(fan: 0, rpm: 3600, checkSession: {})
        }
        #expect(smc.writes == ["Ftst=1", "F0Md=1", "F0Md=0", "Ftst=0"])
        #expect(try FanHardware(smc: smc).isAutomatic(fan: 0))
    }

    @Test("Ending a manual session returns mode to automatic without writing an idle target")
    func restoreAfterInterruption() throws {
        let smc = TestFanSMC()
        #expect(throws: FanControlError.interrupted) {
            try FanHardware(smc: smc).runManual(fan: 0, rpm: 4000) {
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
