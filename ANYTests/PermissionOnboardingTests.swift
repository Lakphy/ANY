import Foundation
import Testing
@testable import ANY

/// Permissions that flip to granted when requested, like a user approving each prompt.
@MainActor
final class FakePermissionProbe: PermissionProbe {
    var granted: Set<PermissionKind>
    private(set) var requests: [PermissionKind] = []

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
        state(kind)
    }

    func request(_ kind: PermissionKind) async -> String? {
        requests.append(kind)
        granted.insert(kind)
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
}
