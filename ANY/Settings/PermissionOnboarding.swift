import AppKit
import Carbon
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

    /// What to do once the system prompt or the System Settings pane for this permission opens.
    var instructions: String {
        switch self {
        case .accessibility:
            if #available(macOS 27.3, *) {
                "如果弹出系统授权提示，请点击「允许」；未弹出时，请滚到「系统与 App 保护覆盖」列表底部点 + 选择 ANY.app（此页面不支持直接拖入）。"
            } else {
                "在列表中允许 ANY 控制所有 App；如果没有 ANY，把旁边的图标拖进列表。如果列表中已有 ANY 仍显示未授权，请先移除旧条目再重新添加。"
            }
        case .screenRecording:
            "在「隐私与安全性」的屏幕录制列表中打开 ANY 的开关，没有 ANY 就把旁边的 ANY 图标拖进列表。系统提示退出并重新打开时，点哪个都可以：ANY 会继续运行并自动检测授权，即使被重新打开也会接着引导。"
        case .location:
            "在弹出的系统提示中选择「允许」。如果没有弹出，在「隐私与安全性 › 定位服务」中打开 ANY 的开关。"
        case .automation:
            "在弹出的系统提示中依次允许 ANY 控制「访达」和「System Events」。如果没有弹出，在「隐私与安全性 › 自动化」中展开 ANY，打开这两项开关。"
        case .pasteboard:
            "在「隐私与安全性」的粘贴设置中，把 ANY 设为始终允许。"
        case .backgroundService:
            "在「通用 › 登录项与扩展」的「允许在后台」中打开 ANY 的开关。"
        }
    }

    /// System Settings lists apps for this permission and accepts an app dragged into the list.
    /// On macOS 27.3+, "System and App Protection Overrides" does not accept drag-and-drop.
    var acceptsDraggedApp: Bool {
        if #available(macOS 27.3, *) { return self == .screenRecording }
        return self == .accessibility || self == .screenRecording
    }

    /// Whether the guide card should offer quick access to ANY.app in Finder.
    var showsAppLocation: Bool {
        self == .accessibility || self == .screenRecording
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
    /// Walking the user through each missing permission: the current step's prompt or System
    /// Settings pane opens by itself, then the next one once it's granted.
    private(set) var isGuiding: Bool {
        didSet { defaults.set(isGuiding, forKey: Self.guideKey) }
    }
    private(set) var isRefreshing = false
    var message: String?
    /// The request the guide opened for the current step.
    @ObservationIgnored private(set) var guideTask: Task<Void, Never>?
    @ObservationIgnored private var guidedKinds: Set<PermissionKind> = []
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var lastRefreshedAt: ContinuousClock.Instant?

    @ObservationIgnored private let probe: any PermissionProbe
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let readiness: PermissionReadiness?

    static let completedKey = "permissions.onboarding.completed.v1"
    /// Set by earlier versions once they had requested permissions at launch.
    static let legacySetupKey = "permissions.didBeginSetup.v1"
    /// Keeps the guide going if ANY is quit and relaunched mid-way, e.g. by System Settings.
    static let guideKey = "permissions.guide.active.v1"

    init(probe: any PermissionProbe, defaults: UserDefaults = .standard, readiness: PermissionReadiness? = nil) {
        self.probe = probe
        self.defaults = defaults
        self.readiness = readiness
        hasCompletedOnboarding = defaults.bool(forKey: Self.completedKey) || defaults.bool(forKey: Self.legacySetupKey)
        isGuiding = defaults.bool(forKey: Self.guideKey)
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

    /// Diagnostic summary (0/1 per permission, no private data) for `permissions.check` / `confirm`.
    var statusMetrics: [String: Int] {
        var metrics: [String: Int] = ["missing": required.count - grantedCount]
        for kind in required {
            metrics[kind.rawValue] = state(of: kind) == .granted ? 1 : 0
        }
        return metrics
    }

    /// The first permission still missing, in the order the onboarding lists them. Nil while
    /// an earlier one is still being checked.
    var currentStep: PermissionKind? {
        guard let kind = required.first(where: { state(of: $0) != .granted }),
              case .missing = state(of: kind) else { return nil }
        return kind
    }

    /// Starts the guide from the first missing permission.
    func startGuide() {
        isGuiding = true
        guidedKinds = []
        message = nil
        advanceGuide()
    }

    func stopGuide() {
        isGuiding = false
    }

    /// Opens the current step's request once. If the user dismisses it, the step's button opens
    /// it again; polling alone never reopens System Settings.
    private func advanceGuide() {
        guard isGuiding, let kind = currentStep, !guidedKinds.contains(kind), requesting.isEmpty else { return }
        guidedKinds.insert(kind)
        RuntimeLog.record("permissions.guide.step", component: kind.rawValue)
        guideTask = Task { await request(kind) }
    }

    /// Checks every required permission, including the ones that need a worker process.
    /// Concurrent callers share one in-flight check instead of spawning duplicate workers.
    func refresh() async {
        if let refreshTask {
            await refreshTask.value
            return
        }
        isRefreshing = true
        let task = Task {
            defer {
                self.lastRefreshedAt = .now
                self.refreshTask = nil
                self.isRefreshing = false
            }
            await self.performRefresh()
        }
        refreshTask = task
        await task.value
    }

    /// Skips a redundant full check (and its screen-capture worker) when one just finished.
    func refreshIfStale(within window: Duration = .seconds(1)) async {
        if let lastRefreshedAt, lastRefreshedAt.duration(to: .now) < window { return }
        await refresh()
    }

    private func performRefresh() async {
        var asyncKinds: [PermissionKind] = []
        for kind in required {
            if let state = probe.currentState(of: kind) {
                set(kind, state)
            } else {
                asyncKinds.append(kind)
            }
        }
        let tasks = asyncKinds.map { kind in (kind, Task { await self.probe.checkState(of: kind) }) }
        for (kind, task) in tasks {
            set(kind, await task.value)
        }
        advanceGuide()
    }

    /// Re-checks the permissions that are cheap to read, while the onboarding page is open.
    func poll() async {
        for kind in required where kind.isPolled {
            let state = await probe.checkState(of: kind)
            guard !Task.isCancelled else { return }
            set(kind, state)
        }
        advanceGuide()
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
        var asyncKinds: [PermissionKind] = []
        for kind in required {
            if let fresh = probe.currentState(of: kind) {
                set(kind, fresh)
            } else {
                asyncKinds.append(kind)
            }
        }
        let tasks = asyncKinds.map { kind in
            (kind, Task { () -> PermissionState? in
                if let fresh = await self.probe.liveState(of: kind) { return fresh }
                if self.state(of: kind) == .checking { return await self.probe.checkState(of: kind) }
                return nil
            })
        }
        for (kind, task) in tasks {
            if let fresh = await task.value { set(kind, fresh) }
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
        requesting.remove(kind)
        advanceGuide()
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
        isGuiding = false
        readiness?.update(!needsOnboarding)
        return true
    }

    private func set(_ kind: PermissionKind, _ state: PermissionState) {
        states[kind] = state
        readiness?.update(!needsOnboarding)
    }
}

/// After a Screen Recording grant, System Settings offers to quit and reopen the app. ANY checks
/// that grant in a fresh worker process, so it never needs the restart: while onboarding is
/// open, a quit request sent by System Settings is declined and the guide just carries on.
enum PermissionQuitPolicy {
    static func declinesQuit(senderBundleID: String?, onboardingVisible: Bool) -> Bool {
        onboardingVisible && senderBundleID == PermissionGuidePanel.settingsBundleID
    }

    /// The app that sent the quit Apple event being handled, if any.
    static var currentQuitSender: String? {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventClass == AEEventClass(kCoreEventClass), event.eventID == AEEventID(kAEQuitApplication),
              let pid = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value, pid > 0
        else { return nil }
        return NSRunningApplication(processIdentifier: pid_t(pid))?.bundleIdentifier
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
    /// Brings this page back once the guide has nothing left, so the user sees the start button.
    let onGuideFinished: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(gate.hasCompletedOnboarding ? "ANY 还需要以下权限" : "欢迎使用 ANY")
                    .font(Theme.Typography.headline)
                Text("点击「开始授权」后，ANY 会依次打开每项权限的系统提示或设置页，并告诉你需要做什么。完成一项后自动进入下一项。")
                    .font(Theme.Typography.callout)
                    .foregroundStyle(.secondary)
            }
            .padding([.horizontal, .top], Theme.Space.xl)

            // Laid out directly rather than in a Form: a Form scrolls and has no height of its
            // own, so the window, which sizes itself to fit, would collapse the list.
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                VStack(spacing: 0) {
                    ForEach(Array(gate.required.enumerated()), id: \.element) { index, kind in
                        if index > 0 { Divider().padding(.leading, Theme.IconSize.row + Theme.Space.m * 2) }
                        row(kind)
                            .padding(.horizontal, Theme.Space.m)
                            .padding(.vertical, Theme.Space.s + Theme.Space.xxs)
                    }
                }
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: Theme.Space.s))
                Text("全部授权后才能使用 ANY。选中文字后按下 \(hotKey) 即可划词，读取选中的文字需要辅助功能权限。")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let message = gate.message {
                    Text(message)
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(Theme.Space.xl)

            HStack {
                Text("已完成 \(gate.grantedCount)/\(gate.required.count)")
                    .font(Theme.Typography.callout)
                    .foregroundStyle(.secondary)
                Button {
                    Task { await gate.refresh() }
                } label: {
                    Label("重新检测", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .disabled(gate.isRefreshing)
                .help("立即重新检查全部权限")
                if gate.isRefreshing { ProgressView().controlSize(.small) }
                Spacer()
                if gate.isReady {
                    Button("开始使用 ANY", action: onFinish)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                } else if gate.isGuiding {
                    Button("暂停引导", action: gate.stopGuide)
                    Button("开始使用 ANY", action: onFinish)
                        .buttonStyle(.borderedProminent)
                        .disabled(true)
                } else {
                    Button("开始授权", action: gate.startGuide)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(gate.currentStep == nil)
                }
            }
            .padding([.horizontal, .bottom], Theme.Space.xl)
        }
        .frame(width: 560)
        .onChange(of: gate.isReady) { _, ready in
            if ready && gate.isGuiding { onGuideFinished() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didDeactivateApplicationNotification)) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.bundleIdentifier == PermissionGuidePanel.settingsBundleID {
                Task { await gate.refreshIfStale(within: .milliseconds(500)) }
            }
        }
        .task {
            // Skip re-running right after launch's check; polling catches grants made while
            // the page stays in the background.
            await gate.refreshIfStale(within: .seconds(1))
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                await gate.poll()
            }
        }
    }

    private func row(_ kind: PermissionKind) -> some View {
        let isCurrent = gate.isGuiding && gate.currentStep == kind
        return HStack(alignment: .top, spacing: Theme.Space.m) {
            Image(systemName: kind.symbol)
                .frame(width: Theme.IconSize.row)
                .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            VStack(alignment: .leading, spacing: Theme.Space.xxs) {
                Text(kind.title).font(Theme.Typography.bodySemibold)
                Text(kind.purpose)
                    .font(Theme.Typography.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if isCurrent {
                    Label(kind.instructions, systemImage: "hand.point.right.fill")
                        .font(Theme.Typography.callout)
                        .foregroundStyle(.tint)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, Theme.Space.xxs)
                }
            }
            Spacer(minLength: Theme.Space.m)
            status(kind)
        }
        .accessibilityElement(children: .contain)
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
                Button(gate.isGuiding && gate.currentStep == kind ? "重新打开…" : "授权…") {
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
    private lazy var guide = PermissionGuidePanel(gate: gate) { [weak self] in self?.show() }
    private var activationObservers: [NSObjectProtocol] = []
    /// Called once the user finishes onboarding with every permission granted.
    var onFinish: (() -> Void)?

    init(gate: PermissionGate, hotKey: @escaping () -> String) {
        self.gate = gate
        self.hotKey = hotKey
        super.init()
        // The guide card stands in for this window while System Settings is in front.
        activationObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateGuide() }
        })
        observeGuide()
    }

    private func observeGuide() {
        withObservationTracking {
            updateGuide()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeGuide() }
        }
    }

    private func updateGuide() {
        let step = gate.isGuiding ? gate.currentStep : nil
        let settingsInFront = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == PermissionGuidePanel.settingsBundleID
        if let step, isVisible, settingsInFront {
            guide.show(step)
        } else {
            guide.hide()
        }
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

    func windowDidBecomeKey(_ notification: Notification) {
        Task { await gate.refreshIfStale(within: .milliseconds(500)) }
    }

    func windowWillClose(_ notification: Notification) {
        // Closing with everything granted counts as finishing; otherwise the next hotkey reopens it.
        gate.complete()
        gate.stopGuide()
        window?.contentViewController = nil
        window = nil
        updateGuide()
    }

    private func finish() {
        guard gate.complete() else { return }
        close()
        onFinish?()
    }

    private func makeWindow() -> NSWindow {
        let view = PermissionOnboardingView(gate: gate, hotKey: hotKey()) { [weak self] in
            self?.finish()
        } onGuideFinished: { [weak self] in
            self?.show()
        }
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = "ANY 权限设置"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        return window
    }
}

/// A floating card docked beside the System Settings window while it's in front. It shows the
/// current step's instructions and an ANY icon that can be dragged into the permission list.
/// It never takes focus from System Settings, and follows its window when it moves.
final class PermissionGuidePanel {
    private let gate: PermissionGate
    private let onReturn: () -> Void
    private var panel: NSPanel?
    private var shownStep: PermissionKind?
    private var tracking: Timer?

    static let settingsBundleID = "com.apple.systempreferences"
    private static let gap: CGFloat = 12

    init(gate: PermissionGate, onReturn: @escaping () -> Void) {
        self.gate = gate
        self.onReturn = onReturn
    }

    func show(_ step: PermissionKind) {
        let panel = panel ?? makePanel()
        self.panel = panel
        if shownStep != step {
            shownStep = step
            panel.contentView = FirstClickHostingView(rootView: PermissionGuideCard(
                step: step,
                number: (gate.required.firstIndex(of: step) ?? 0) + 1,
                total: gate.required.count,
                gate: gate,
                onReturn: onReturn
            ))
            panel.setContentSize(panel.contentView?.fittingSize ?? .zero)
        }
        place()
        panel.orderFrontRegardless()
        if tracking == nil {
            tracking = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.place() }
            }
        }
    }

    func hide() {
        tracking?.invalidate()
        tracking = nil
        shownStep = nil
        panel?.orderOut(nil)
    }

    private func place() {
        guard let panel else { return }
        let screens = NSScreen.screens.map(\.visibleFrame)
        let settings = Self.settingsWindowFrame()
        let screen = settings.flatMap { frame in screens.first { $0.intersects(frame) } } ?? NSScreen.main?.visibleFrame ?? .zero
        let frame = Self.frame(for: panel.frame.size, beside: settings, in: screen)
        if panel.frame.origin != frame.origin { panel.setFrameOrigin(frame.origin) }
    }

    /// Beside the System Settings window, top-aligned: on its right when there's room, else on
    /// its left, else inside its bottom-right corner. Top-right of the screen without a window.
    static func frame(for size: NSSize, beside settings: NSRect?, in screen: NSRect) -> NSRect {
        guard let settings else {
            return NSRect(x: screen.maxX - size.width - gap * 2, y: screen.maxY - size.height - gap * 2,
                          width: size.width, height: size.height)
        }
        let top = min(settings.maxY, screen.maxY) - size.height
        let y = max(screen.minY, top)
        if settings.maxX + gap + size.width <= screen.maxX {
            return NSRect(x: settings.maxX + gap, y: y, width: size.width, height: size.height)
        }
        if settings.minX - gap - size.width >= screen.minX {
            return NSRect(x: settings.minX - gap - size.width, y: y, width: size.width, height: size.height)
        }
        return NSRect(x: settings.maxX - size.width - gap, y: max(screen.minY, settings.minY + gap),
                      width: size.width, height: size.height)
    }

    /// The largest on-screen System Settings window, in AppKit coordinates. Window bounds
    /// are available without Screen Recording; only titles are not.
    private static func settingsWindowFrame() -> NSRect? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: settingsBundleID).first,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]],
              let primaryHeight = NSScreen.screens.first?.frame.height else { return nil }
        let frames = windows.compactMap { info -> CGRect? in
            guard (info[kCGWindowOwnerPID as String] as? pid_t) == app.processIdentifier,
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds), rect.width > 200, rect.height > 200 else { return nil }
            return rect
        }
        guard let rect = frames.max(by: { $0.width * $0.height < $1.width * $1.height }) else { return nil }
        // Core Graphics measures from the top of the primary screen; AppKit from its bottom.
        return NSRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return panel
    }
}

private struct PermissionGuideCard: View {
    let step: PermissionKind
    let number: Int
    let total: Int
    let gate: PermissionGate
    let onReturn: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack(spacing: Theme.Space.s) {
                Image(systemName: step.symbol).foregroundStyle(.tint)
                Text("第 \(number)/\(total) 项：\(step.title)")
                    .font(Theme.Typography.bodySemibold)
            }
            Text(step.instructions)
                .font(Theme.Typography.callout)
                .fixedSize(horizontal: false, vertical: true)
            if step.acceptsDraggedApp {
                HStack(spacing: Theme.Space.m) {
                    AppDragSource()
                        .frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: Theme.Space.xxs) {
                        Text("拖动 ANY 到左侧列表")
                            .font(Theme.Typography.bodyMedium)
                        Text("列表里找不到 ANY 时使用")
                            .font(Theme.Typography.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button("在访达中显示") {
                        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                    }
                    .controlSize(.small)
                }
                .padding(Theme.Space.s)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: Theme.Space.s))
            } else if step.showsAppLocation {
                HStack(spacing: Theme.Space.m) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 36, height: 36)
                    VStack(alignment: .leading, spacing: Theme.Space.xxs) {
                        Text("从列表底部点 + 添加 ANY.app")
                            .font(Theme.Typography.bodyMedium)
                        Text(Bundle.main.bundleURL.path)
                            .font(Theme.Typography.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                    Button("在访达中显示") {
                        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                    }
                    .controlSize(.small)
                }
                .padding(Theme.Space.s)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: Theme.Space.s))
            }
            HStack(spacing: Theme.Space.s) {
                if gate.isRefreshing {
                    ProgressView().controlSize(.small)
                    Text("正在检测…")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("完成后自动进入下一项")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("重新检测") {
                    Task { await gate.refresh() }
                }
                .controlSize(.small)
                .disabled(gate.isRefreshing)
                Button("回到 ANY", action: onReturn)
                    .controlSize(.small)
            }
        }
        .padding(Theme.Space.l)
        .frame(width: 320)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.Space.m))
    }
}

/// The card's panel never becomes key, so its buttons have to respond to the first click.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// ANY's icon as a drag source carrying the app bundle's file URL, which System Settings
/// accepts when it's dropped on a privacy list.
private struct AppDragSource: NSViewRepresentable {
    func makeNSView(context: Context) -> AppDragSourceView { AppDragSourceView() }
    func updateNSView(_ view: AppDragSourceView, context: Context) {}
}

final class AppDragSourceView: NSView, NSDraggingSource {
    private let icon = NSApp.applicationIconImage ?? NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)

    override var intrinsicContentSize: NSSize { NSSize(width: 48, height: 48) }

    // The panel never becomes key, so the first click has to start the drag.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func draw(_ dirtyRect: NSRect) {
        icon.draw(in: bounds)
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseDragged(with event: NSEvent) {
        let item = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
        item.setDraggingFrame(bounds, contents: icon)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .generic, .link] : []
    }
}
