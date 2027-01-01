import AppKit
import ServiceManagement
import SwiftUI

/// Every system permission ANY uses. All of them are required, whether or not the extensions
/// that use them are enabled.
enum PermissionKind: String, CaseIterable, Identifiable {
    case accessibility
    case screenRecording
    case location
    case automation
    case pasteboard
    case backgroundService

    var id: String { rawValue }

    var title: String {
        switch self {
        case .accessibility: "辅助功能"
        case .screenRecording: "屏幕录制"
        case .location: "定位服务"
        case .automation: "自动化"
        case .pasteboard: "剪贴板访问"
        case .backgroundService: "后台服务"
        }
    }

    var symbol: String {
        switch self {
        case .accessibility: "accessibility"
        case .screenRecording: "rectangle.dashed.badge.record"
        case .location: "location"
        case .automation: "gearshape.2"
        case .pasteboard: "doc.on.clipboard"
        case .backgroundService: "fan"
        }
    }

    var purpose: String {
        switch self {
        case .accessibility: "读取其他应用中选中的文字（划词），粘贴到当前应用，以及清理键盘时暂停键盘输入。"
        case .screenRecording: "截取屏幕上选定的区域并识别其中的文字。"
        case .location: "查询这里的天气，并在「Mac 信息」中读取当前 Wi-Fi 的信道与信号强度。"
        case .automation: "控制 Finder 与系统事件，以执行清空废纸篓、重新启动、关机等系统命令。"
        case .pasteboard: "在后台记录剪贴板历史，无需每次询问。"
        case .backgroundService: "安装风扇控制服务，以调整 Mac 风扇转速。需要在系统设置的「登录项」中允许。"
        }
    }

    /// Screen recording is checked in a fresh worker process, so only re-check it when the user
    /// comes back to the onboarding page instead of on every poll.
    var isPolled: Bool { self != .screenRecording }
}

enum PermissionState: Equatable {
    case checking
    case granted
    /// Not granted yet; `note` tells the user what's left, e.g. "已拒绝" or "等待批准".
    case missing(String)
}

protocol PermissionProbe {
    /// The state read without blocking, or nil when only `checkState(of:)` is reliable.
    func currentState(of kind: PermissionKind) -> PermissionState?
    func checkState(of kind: PermissionKind) async -> PermissionState
    /// A fresh check quick enough to run right before each use, without side effects such as
    /// launching an app. Nil when it can't tell right now.
    func liveState(of kind: PermissionKind) async -> PermissionState?
    /// Shows the system prompt, or the matching System Settings pane when the prompt can no
    /// longer appear. Returns a message when the request fails.
    func request(_ kind: PermissionKind) async -> String?
}

/// Whether ANY is fully usable: every required permission granted and onboarding finished.
/// Features that touch protected data in the background, like clipboard history, wait for it.
final class PermissionReadiness {
    private(set) var isReady = false
    private var observers: [UUID: (Bool) -> Void] = [:]

    func update(_ ready: Bool) {
        guard ready != isReady else { return }
        isReady = ready
        RuntimeLog.record("permissions.readiness", ready ? .ok : .skipped)
        observers.values.forEach { $0(ready) }
    }

    /// Calls `handler` now and on every change until `removeObserver(_:)`.
    func observe(_ handler: @escaping (Bool) -> Void) -> UUID {
        let id = UUID()
        observers[id] = handler
        handler(isReady)
        return id
    }

    func removeObserver(_ id: UUID) {
        observers[id] = nil
    }
}

/// Decides whether ANY is ready to use. Until every required permission is granted, and the
/// user has finished onboarding once, entry points open the permission onboarding instead.
@Observable
final class PermissionGate {
    let required = PermissionKind.allCases
    private(set) var states: [PermissionKind: PermissionState] = [:]
    private(set) var hasCompletedOnboarding: Bool
    private(set) var requesting: Set<PermissionKind> = []
    var message: String?

    @ObservationIgnored private let probe: any PermissionProbe
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let readiness: PermissionReadiness?

    static let completedKey = "permissions.onboarding.completed.v1"
    /// Set by earlier versions once they had requested permissions at launch.
    static let legacySetupKey = "permissions.didBeginSetup.v1"

    init(probe: any PermissionProbe, defaults: UserDefaults = .standard, readiness: PermissionReadiness? = nil) {
        self.probe = probe
        self.defaults = defaults
        self.readiness = readiness
        hasCompletedOnboarding = defaults.bool(forKey: Self.completedKey) || defaults.bool(forKey: Self.legacySetupKey)
    }

    func state(of kind: PermissionKind) -> PermissionState {
        states[kind] ?? .checking
    }

    var grantedCount: Int {
        required.filter { state(of: $0) == .granted }.count
    }

    var isReady: Bool {
        required.allSatisfy { state(of: $0) == .granted }
    }

    var needsOnboarding: Bool {
        !hasCompletedOnboarding || !isReady
    }

    /// Checks every required permission, including the ones that need a worker process.
    func refresh() async {
        for kind in required {
            let state = await probe.checkState(of: kind)
            guard !Task.isCancelled else { return }
            set(kind, state)
        }
    }

    /// Re-checks the permissions that are cheap to read, while the onboarding page is open.
    func poll() async {
        for kind in required where kind.isPolled {
            let state = await probe.checkState(of: kind)
            guard !Task.isCancelled else { return }
            set(kind, state)
        }
    }

    /// Re-reads the permissions that can be checked synchronously, keeping the last full check
    /// for the rest, and reports whether ANY can open its launcher.
    func checkReady() -> Bool {
        for kind in required {
            if let state = probe.currentState(of: kind) { set(kind, state) }
        }
        return !needsOnboarding
    }

    /// Re-checks every required permission right before ANY opens or a feature starts. Unlike
    /// `checkReady()`, this also re-checks screen recording and automation, and waits for a
    /// result instead of treating a permission that is still being checked as missing.
    func confirmReady() async -> Bool {
        for kind in required {
            if let fresh = probe.currentState(of: kind) {
                set(kind, fresh)
            } else if let fresh = await probe.liveState(of: kind) {
                set(kind, fresh)
            } else if state(of: kind) == .checking {
                // Nothing to fall back on yet, e.g. right after launch: run the full check.
                set(kind, await probe.checkState(of: kind))
            }
        }
        return !needsOnboarding
    }

    func request(_ kind: PermissionKind) async {
        guard !requesting.contains(kind) else { return }
        requesting.insert(kind)
        defer { requesting.remove(kind) }
        message = nil
        if let error = await probe.request(kind) { message = error }
        set(kind, await probe.checkState(of: kind))
    }

    /// A feature found out that access was revoked since the last check.
    func noteMissing(_ kind: PermissionKind) {
        set(kind, .missing("未授权"))
    }

    /// Finishes onboarding. Fails while any required permission is still missing.
    @discardableResult
    func complete() -> Bool {
        guard isReady else { return false }
        if !hasCompletedOnboarding {
            hasCompletedOnboarding = true
            defaults.set(true, forKey: Self.completedKey)
        }
        readiness?.update(!needsOnboarding)
        return true
    }

    private func set(_ kind: PermissionKind, _ state: PermissionState) {
        states[kind] = state
        readiness?.update(!needsOnboarding)
    }
}

/// Reads and requests the real system permissions.
struct SystemPermissionProbe: PermissionProbe {
    func currentState(of kind: PermissionKind) -> PermissionState? {
        switch kind {
        case .accessibility:
            return Permissions.accessibilityGranted ? .granted : .missing("未授权")
        case .location:
            switch Permissions.location.status {
            case .authorizedAlways, .authorizedWhenInUse: return .granted
            case .denied: return .missing("已拒绝")
            case .restricted: return .missing("受系统限制")
            default: return .missing("未授权")
            }
        case .pasteboard:
            switch NSPasteboard.general.accessBehavior {
            case .alwaysAllow: return .granted
            case .alwaysDeny: return .missing("已拒绝")
            case .ask: return .missing("每次询问")
            default: return .missing("未设为始终允许")
            }
        case .backgroundService:
            switch Permissions.fan.status {
            case .enabled: return .granted
            case .requiresApproval: return .missing("等待批准")
            default: return .missing("未启用")
            }
        case .screenRecording, .automation:
            return nil
        }
    }

    func checkState(of kind: PermissionKind) async -> PermissionState {
        if let state = currentState(of: kind) { return state }
        switch kind {
        case .screenRecording:
            // This process keeps the grant it launched with; a worker sees a new grant at once.
            let granted = (try? await ScreenCaptureWorker.hasAccess()) ?? CGPreflightScreenCaptureAccess()
            return granted ? .granted : .missing("未授权")
        case .automation:
            return await automationState(launchingTargets: true) ?? .missing("未授权")
        default:
            return .checking
        }
    }

    func liveState(of kind: PermissionKind) async -> PermissionState? {
        switch kind {
        case .screenRecording: await checkState(of: kind)
        case .automation: await automationState(launchingTargets: false)
        default: currentState(of: kind)
        }
    }

    /// Nil when a target isn't running and `launchingTargets` is false, unless another target
    /// already shows access is missing.
    private func automationState(launchingTargets: Bool) async -> PermissionState? {
        var granted = 0
        var undetermined = 0
        for id in Permissions.targets {
            var status = await Task.detached { Permissions.automation(id) }.value
            if status == OSStatus(procNotFound) {
                guard launchingTargets else {
                    undetermined += 1
                    continue
                }
                // The check needs the target running. System Events quits when idle.
                do { try await Permissions.startTarget(id) }
                catch { RuntimeLog.record("permissions.startTarget", .failed, component: id, error: error) }
                status = await Task.detached { Permissions.automation(id) }.value
            }
            if status == noErr { granted += 1 }
        }
        if granted == Permissions.targets.count { return .granted }
        if granted + undetermined == Permissions.targets.count { return nil }
        return .missing(granted == 0 ? "未授权" : "已允许 \(granted)/\(Permissions.targets.count)")
    }

    func request(_ kind: PermissionKind) async -> String? {
        RuntimeLog.record("permissions.onboarding.request", component: kind.rawValue)
        switch kind {
        case .accessibility:
            Permissions.configureAccessibility()
        case .screenRecording:
            Permissions.configureScreenRecording(granted: false)
        case .location:
            Permissions.configureLocation()
        case .pasteboard:
            Permissions.configurePasteboard()
        case .automation:
            for id in Permissions.targets where await Task.detached(operation: { Permissions.automation(id) }).value != noErr {
                do { try await Permissions.requestAutomation(id) }
                catch { return error.localizedDescription }
            }
        case .backgroundService:
            do {
                if Permissions.fan.status != .requiresApproval { try Permissions.fan.register() }
                if Permissions.fan.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            } catch {
                RuntimeLog.record("permissions.fan.register", .failed, error: error)
                return error.localizedDescription
            }
        }
        return nil
    }
}

/// Lists each required permission with its purpose, state and an authorize button. The start
/// button stays disabled until every permission is granted.
struct PermissionOnboardingView: View {
    let gate: PermissionGate
    let hotKey: String
    let onFinish: () -> Void
    @State private var revision = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(gate.hasCompletedOnboarding ? "ANY 还需要以下权限" : "欢迎使用 ANY")
                    .font(Theme.Typography.headline)
                Text("逐项授权后即可开始使用。需要在系统设置中完成的授权，返回 ANY 后会自动刷新状态。")
                    .font(Theme.Typography.callout)
                    .foregroundStyle(.secondary)
            }
            .padding([.horizontal, .top], Theme.Space.xl)

            SettingsForm {
                Section {
                    ForEach(gate.required) { kind in
                        row(kind)
                    }
                } footer: {
                    Text("全部授权后才能使用 ANY。选中文字后按下 \(hotKey) 即可划词，读取选中的文字需要辅助功能权限。")
                }
                if let message = gate.message {
                    Text(message).foregroundStyle(.secondary)
                }
            }

            HStack {
                Text("已完成 \(gate.grantedCount)/\(gate.required.count)")
                    .font(Theme.Typography.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("开始使用 ANY", action: onFinish)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!gate.isReady)
            }
            .padding([.horizontal, .bottom], Theme.Space.xl)
        }
        .frame(width: 560)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            revision += 1
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didDeactivateApplicationNotification)) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.bundleIdentifier == "com.apple.systempreferences" { revision += 1 }
        }
        .task(id: revision) {
            // Returning from System Settings re-checks everything; the poll catches grants made
            // while the page stays in the background.
            await gate.refresh()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                await gate.poll()
            }
        }
    }

    private func row(_ kind: PermissionKind) -> some View {
        HStack(alignment: .top, spacing: Theme.Space.m) {
            Image(systemName: kind.symbol)
                .frame(width: Theme.IconSize.row)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: Theme.Space.xxs) {
                Text(kind.title).font(Theme.Typography.bodySemibold)
                Text(kind.purpose)
                    .font(Theme.Typography.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Theme.Space.m)
            status(kind)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func status(_ kind: PermissionKind) -> some View {
        switch gate.state(of: kind) {
        case .granted:
            Label("已完成", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .checking:
            ProgressView().controlSize(.small)
        case .missing(let note):
            HStack(spacing: Theme.Space.s) {
                Text(note).foregroundStyle(.secondary)
                Button("授权…") {
                    Task { await gate.request(kind) }
                }
                .disabled(gate.requesting.contains(kind))
                .accessibilityLabel("授权" + kind.title)
            }
        }
    }
}

/// Hosts the onboarding page in a regular window, so it stays put while the user switches to
/// System Settings and back. The launcher panel would hide as soon as it lost focus.
final class PermissionOnboardingWindowController: NSObject, NSWindowDelegate {
    private let gate: PermissionGate
    private let hotKey: () -> String
    private var window: NSWindow?
    /// Called once the user finishes onboarding with every permission granted.
    var onFinish: (() -> Void)?

    init(gate: PermissionGate, hotKey: @escaping () -> String) {
        self.gate = gate
        self.hotKey = hotKey
    }

    var isVisible: Bool { window?.isVisible ?? false }

    func show() {
        let window = window ?? makeWindow()
        self.window = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        // Closing with everything granted counts as finishing; otherwise the next hotkey reopens it.
        gate.complete()
        window?.contentViewController = nil
        window = nil
    }

    private func finish() {
        guard gate.complete() else { return }
        close()
        onFinish?()
    }

    private func makeWindow() -> NSWindow {
        let view = PermissionOnboardingView(gate: gate, hotKey: hotKey()) { [weak self] in self?.finish() }
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = "ANY 权限设置"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        return window
    }
}
