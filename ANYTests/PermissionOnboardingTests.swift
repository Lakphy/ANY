import Foundation
import Testing
@testable import ANY

/// Permissions that flip to granted when requested, like a user approving each prompt.
@MainActor
final class FakePermissionProbe: PermissionProbe {
    var granted: Set<PermissionKind>
    /// Permissions a live check can't determine right now, like automation with its target quit.
    var undetermined: Set<PermissionKind> = []
    /// False to leave the grant to the test, like a user who hasn't acted on the prompt yet.
    var grantsOnRequest = true
    private(set) var requests: [PermissionKind] = []
    private(set) var fullChecks: [PermissionKind] = []

    init(granted: Set<PermissionKind> = []) {
        self.granted = granted
    }

    private func state(_ kind: PermissionKind) -> PermissionState {
        granted.contains(kind) ? .granted : .missing("未授权")
    }

    func currentState(of kind: PermissionKind) -> PermissionState? {
        // Mirror the real probe: screen recording and automation need an async check.
        kind == .screenRecording || kind == .automation ? nil : state(kind)
    }

    func checkState(of kind: PermissionKind) async -> PermissionState {
        fullChecks.append(kind)
        return state(kind)
    }

    func liveState(of kind: PermissionKind) async -> PermissionState? {
        undetermined.contains(kind) ? nil : state(kind)
    }

    func request(_ kind: PermissionKind) async -> String? {
        requests.append(kind)
        if grantsOnRequest { granted.insert(kind) }
        return nil
    }
}

@MainActor
struct PermissionOnboardingTests {
    private func makeGate(probe: FakePermissionProbe, defaults: UserDefaults = makeIsolatedDefaults()) -> PermissionGate {
        PermissionGate(probe: probe, defaults: defaults)
    }

    @Test("All six permissions are required, whether or not their extensions are enabled")
    func everyPermissionIsRequired() async {
        let gate = makeGate(probe: FakePermissionProbe(granted: [.accessibility, .screenRecording]))
        #expect(gate.required == [.accessibility, .screenRecording, .location, .automation, .pasteboard, .backgroundService])
        await gate.refresh()
        #expect(!gate.isReady)
        #expect(!gate.complete())
        #expect(gate.grantedCount == 2)
    }

    @Test("Before the first check nothing counts as granted, so ANY starts on the onboarding page")
    func uncheckedPermissionsAreNotReady() {
        let gate = makeGate(probe: FakePermissionProbe(granted: Set(PermissionKind.allCases)))
        #expect(gate.state(of: .screenRecording) == .checking)
        #expect(!gate.isReady)
        #expect(gate.needsOnboarding)
    }

    @Test("A missing permission keeps the onboarding page up and the launcher hotkey on it")
    func missingPermissionStaysOnOnboarding() async {
        let probe = FakePermissionProbe(granted: Set(PermissionKind.allCases).subtracting([.accessibility]))
        let gate = makeGate(probe: probe)
        await gate.refresh()

        #expect(gate.state(of: .accessibility) == .missing("未授权"))
        #expect(gate.grantedCount == PermissionKind.allCases.count - 1)
        #expect(!gate.isReady)
        #expect(!gate.complete())
        #expect(!gate.hasCompletedOnboarding)
        #expect(gate.needsOnboarding)
        #expect(!gate.checkReady())
        #expect(LauncherHotKeyPolicy.action(hotKeySuppressed: false, launcherVisible: false,
                                            permissionsReady: gate.checkReady()) == .onboard)
    }

    @Test("ANY becomes usable only once every permission is granted and onboarding is finished")
    func grantingEverythingUnlocksTheLauncher() async {
        let defaults = makeIsolatedDefaults()
        let probe = FakePermissionProbe()
        let gate = makeGate(probe: probe, defaults: defaults)
        await gate.refresh()

        for (index, kind) in gate.required.enumerated() {
            #expect(!gate.isReady)
            #expect(!gate.complete())
            await gate.request(kind)
            #expect(gate.state(of: kind) == .granted)
            #expect(gate.grantedCount == index + 1)
        }
        #expect(probe.requests == PermissionKind.allCases)
        #expect(gate.isReady)
        // Granted but not finished yet: the first launch still waits for the start button.
        #expect(gate.needsOnboarding)
        #expect(LauncherHotKeyPolicy.action(hotKeySuppressed: false, launcherVisible: false,
                                            permissionsReady: gate.checkReady()) == .onboard)

        #expect(gate.complete())
        #expect(!gate.needsOnboarding)
        #expect(LauncherHotKeyPolicy.action(hotKeySuppressed: false, launcherVisible: false,
                                            permissionsReady: gate.checkReady()) == .present)

        // The next launch skips onboarding while everything stays granted.
        let relaunched = makeGate(probe: probe, defaults: defaults)
        #expect(relaunched.hasCompletedOnboarding)
        await relaunched.refresh()
        #expect(!relaunched.needsOnboarding)
    }

    @Test("Revoking a permission after setup sends the hotkey back to onboarding")
    func revokedPermissionReturnsToOnboarding() async {
        let probe = FakePermissionProbe(granted: Set(PermissionKind.allCases))
        let gate = makeGate(probe: probe)
        await gate.refresh()
        #expect(gate.complete())
        #expect(gate.checkReady())

        probe.granted.remove(.accessibility)
        #expect(!gate.checkReady())
        #expect(gate.hasCompletedOnboarding)
        #expect(gate.needsOnboarding)

        probe.granted.insert(.accessibility)
        #expect(gate.checkReady())
        // Screen recording is only re-read by a full check, so a feature reports it instead.
        gate.noteMissing(.screenRecording)
        #expect(!gate.checkReady())
    }

    @Test("Upgrading from a version that already ran setup only shows onboarding for missing permissions")
    func legacySetupSkipsWelcome() async {
        let defaults = makeIsolatedDefaults()
        defaults.set(true, forKey: PermissionGate.legacySetupKey)
        let probe = FakePermissionProbe(granted: Set(PermissionKind.allCases))
        let gate = makeGate(probe: probe, defaults: defaults)
        #expect(gate.hasCompletedOnboarding)
        await gate.refresh()
        #expect(!gate.needsOnboarding)

        probe.granted.remove(.screenRecording)
        await gate.refresh()
        #expect(gate.needsOnboarding)
    }

    @Test("Selecting text without Accessibility asks for access instead of opening the launcher")
    func selectionWithoutAccessibilityRequestsAccess() {
        #expect(SelectionHotKeyPolicy.route(usesSelection: true, hasTools: true, accessibility: false) == .requestAccess)
        #expect(SelectionHotKeyPolicy.route(usesSelection: true, hasTools: true, accessibility: true) == .readSelection)
        #expect(SelectionHotKeyPolicy.route(usesSelection: false, hasTools: true, accessibility: false) == .launcher)
        #expect(SelectionHotKeyPolicy.route(usesSelection: true, hasTools: false, accessibility: true) == .launcher)
    }

    @Test("Revoking screen recording or automation after setup sends the hotkey back to onboarding", arguments: [PermissionKind.screenRecording, .automation])
    func revokedAsyncPermissionReturnsToOnboarding(kind: PermissionKind) async {
        let probe = FakePermissionProbe(granted: Set(PermissionKind.allCases))
        let gate = makeGate(probe: probe)
        await gate.refresh()
        #expect(gate.complete())
        #expect(await gate.confirmReady())

        probe.granted.remove(kind)
        // The synchronous check can't see it, which is why the hotkey confirms before opening.
        #expect(gate.checkReady())
        let ready = await gate.confirmReady()
        #expect(!ready)
        #expect(gate.state(of: kind) == .missing("未授权"))
        #expect(LauncherHotKeyPolicy.action(hotKeySuppressed: false, launcherVisible: false, permissionsReady: ready) == .onboard)

        probe.granted.insert(kind)
        #expect(await gate.confirmReady())
    }

    @Test("Right after launch, a granted user's unchecked permissions are confirmed instead of treated as missing")
    func checkingWindowIsNotMissing() async {
        let defaults = makeIsolatedDefaults()
        defaults.set(true, forKey: PermissionGate.completedKey)
        let probe = FakePermissionProbe(granted: Set(PermissionKind.allCases))
        // System Events isn't running yet, so the quick live check can't tell.
        probe.undetermined = [.automation]
        let gate = makeGate(probe: probe, defaults: defaults)
        #expect(gate.state(of: .screenRecording) == .checking)
        #expect(gate.state(of: .automation) == .checking)

        let ready = await gate.confirmReady()
        #expect(ready)
        #expect(probe.fullChecks == [.automation])
        #expect(LauncherHotKeyPolicy.action(hotKeySuppressed: false, launcherVisible: false, permissionsReady: ready) == .present)

        // Once known, an undeterminable live check keeps the last result without a full check.
        #expect(await gate.confirmReady())
        #expect(probe.fullChecks == [.automation])
    }

    @Test("Readiness turns on only after every permission is granted and onboarding is finished")
    func readinessFollowsOnboarding() async {
        let readiness = PermissionReadiness()
        let probe = FakePermissionProbe()
        let gate = PermissionGate(probe: probe, defaults: makeIsolatedDefaults(), readiness: readiness)
        await gate.refresh()
        #expect(!readiness.isReady)

        for kind in gate.required { await gate.request(kind) }
        #expect(gate.isReady)
        #expect(!readiness.isReady)

        #expect(gate.complete())
        #expect(readiness.isReady)

        probe.granted.remove(.pasteboard)
        #expect(!gate.checkReady())
        #expect(!readiness.isReady)
    }

    @Test("Clipboard history doesn't watch or read the pasteboard until onboarding is finished")
    func clipboardWaitsForOnboarding() async throws {
        let services = makeIsolatedServices()
        let probe = FakePermissionProbe(granted: Set(PermissionKind.allCases))
        let gate = PermissionGate(probe: probe, defaults: makeIsolatedDefaults(), readiness: services.permissionReadiness)
        let ext = ClipboardExtension(storage: services.storage(for: "clipboard"))
        ext.activate(context: ExtensionContext(extensionID: "clipboard", services: services, host: SpyExtensionHost()))
        defer { ext.deactivate() }
        let history = try #require(ext.history)
        #expect(!history.isMonitoring)

        // Everything granted, but the user hasn't pressed the start button yet.
        await gate.refresh()
        #expect(gate.isReady)
        #expect(!history.isMonitoring)

        #expect(gate.complete())
        #expect(history.isMonitoring)

        // A revoked permission stops monitoring again.
        probe.granted.remove(.accessibility)
        #expect(!gate.checkReady())
        #expect(!history.isMonitoring)

        ext.deactivate()
        services.permissionReadiness.update(true)
        #expect(ext.history == nil)
        #expect(!history.isMonitoring)
    }

    @Test("Screen measure and the color picker don't start without confirmed permissions")
    func screenToolsRequirePermissions() async throws {
        let host = SpyExtensionHost()
        host.permissionsGranted = false
        let services = makeIsolatedServices()
        let picker = ColorPickerExtension(waitForResignation: {}, sample: {
            Issue.record("Sampled without screen recording")
            return .white
        }, copy: { _ in Issue.record("Copied without screen recording") })
        let registry = ExtensionRegistry(services: services)
        registry.register(picker)
        registry.register(ScreenMeasureExtension())
        registry.activateEnabled(host: host)
        let invocation = CommandInvocation(argument: nil, query: "", host: host)

        for id in ["color-picker/pick", "screen-measure/measure"] {
            let command = try #require(services.capabilities.command(qualifiedID: id))
            _ = await command.descriptor.run(invocation)
        }
        #expect(host.confirmPermissionsCount == 2)
        #expect(host.hideLauncherCount == 0)
        #expect(!host.suppressesLauncherHotKey)
        #expect(host.toasts.isEmpty)
    }

    @Test("The guide opens each missing permission in turn, once, and moves on after it's granted")
    func guideOpensEachStepInTurn() async {
        let probe = FakePermissionProbe(granted: [.screenRecording, .pasteboard])
        probe.grantsOnRequest = false
        let gate = makeGate(probe: probe)
        await gate.refresh()
        // Nothing opens until the user starts the guide.
        #expect(probe.requests.isEmpty)
        #expect(gate.currentStep == .accessibility)

        gate.startGuide()
        await gate.guideTask?.value
        #expect(probe.requests == [.accessibility])

        // Polling while the user is still in System Settings doesn't reopen the pane.
        await gate.poll()
        await gate.guideTask?.value
        #expect(probe.requests == [.accessibility])

        // Granted: the next missing permission opens, skipping the ones already granted.
        probe.granted.insert(.accessibility)
        await gate.poll()
        await gate.guideTask?.value
        #expect(gate.currentStep == .location)
        #expect(probe.requests == [.accessibility, .location])

        gate.stopGuide()
        probe.granted.insert(.location)
        await gate.poll()
        #expect(gate.currentStep == .automation)
        #expect(probe.requests == [.accessibility, .location])
    }

    @Test("With the guide running, approving every prompt walks through all six and enables start")
    func guideWalksThroughAllPermissions() async {
        let probe = FakePermissionProbe()
        let gate = makeGate(probe: probe)
        await gate.refresh()
        gate.startGuide()
        while let task = gate.guideTask, gate.currentStep != nil {
            await task.value
        }
        await gate.guideTask?.value
        #expect(probe.requests == PermissionKind.allCases)
        #expect(gate.currentStep == nil)
        #expect(gate.isReady)
        #expect(gate.complete())
    }
}
