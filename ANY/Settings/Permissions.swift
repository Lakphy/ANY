import AppKit
import Carbon
import CoreLocation
import ServiceManagement
import SwiftUI

enum Permissions {
    static var accessibilityGranted: Bool {
        // Ask macOS for trust across all apps directly instead of probing the focused AX element:
        // when ANY itself is frontmost, reading its own focused element succeeds even without
        // Accessibility access, making the status flip between granted and missing as focus moves.
        if #available(macOS 27.3, *) {
            // Xcode 27.2's SDK does not declare the 27.3 constants. The runtime
            // values are the option key and the all-apps target.
            let options: [CFString: Any] = [
                "AXTrustedCheckOptionTargetBundleIdentifier" as CFString: "*" as CFString,
            ]
            return AXIsProcessTrustedWithOptions(options as CFDictionary)
        }
        return AXIsProcessTrusted()
    }
    static let location = LocationPermission()

    static func configureScreenRecording(granted: Bool) {
        if !granted && CGRequestScreenCaptureAccess() { return }
        openPrivacyPane("ScreenCapture")
    }

    private static func promptForAccessibility() -> Bool {
        let promptKey = "AXTrustedCheckOptionPrompt" as CFString
        if #available(macOS 27.3, *) {
            let options: [CFString: Any] = [
                promptKey: true,
                "AXTrustedCheckOptionTargetBundleIdentifier" as CFString: "*" as CFString,
            ]
            return AXIsProcessTrustedWithOptions(options as CFDictionary)
        }
        return AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary)
    }

    static func configureAccessibility() {
        if !accessibilityGranted { _ = promptForAccessibility() }
        openPrivacyPane("Accessibility")
    }

    static func configureLocation() {
        location.refresh()
        guard CLLocationManager.locationServicesEnabled() else {
            openPrivacyPane("LocationServices")
            return
        }
        if location.status == .notDetermined {
            let alreadyRequested = location.didRequest
            location.request()
            if alreadyRequested {
                openPrivacyPane("LocationServices")
            }
        } else {
            openPrivacyPane("LocationServices")
        }
    }

    static func configurePasteboard() {
        if NSPasteboard.general.accessBehavior == .default { _ = NSPasteboard.general.string(forType: .string) }
        openPrivacyPane("Pasteboard")
    }

    static func openPrivacyPane(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    static let fan = SMAppService.daemon(plistName: FanServiceID.name + ".plist")
    nonisolated static let targets = ["com.apple.finder", "com.apple.systemevents"]

    nonisolated static func automation(_ id: String, request: Bool = false) -> OSStatus {
        let target = NSAppleEventDescriptor(bundleIdentifier: id)
        return AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, request)
    }

    static func startTarget(_ id: String) async throws {
        if NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        }
    }

    static func requestAutomation(_ id: String) async throws {
        try await startTarget(id)
        let result = await Task.detached { automation(id, request: true) }.value
        RuntimeLog.record("permissions.automation.request", result == noErr ? .ok : .failed, component: id, code: Int(result))
        if result == errAEEventNotPermitted {
            openPrivacyPane("Automation")
        } else if result != noErr { throw NSError(domain: NSOSStatusErrorDomain, code: Int(result)) }
    }
}

@Observable
final class LocationPermission: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private(set) var status: CLAuthorizationStatus
    private(set) var didRequest = false

    override init() {
        status = manager.authorizationStatus
        super.init()
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        manager.delegate = self
    }

    var isGranted: Bool {
        switch status {
        case .authorizedAlways, .authorizedWhenInUse: true
        default: false
        }
    }

    func refresh() {
        status = manager.authorizationStatus
    }

    func request() {
        didRequest = true
        // On macOS (especially for LSUIElement apps), requestWhenInUseAuthorization() alone can
        // be ignored by locationd; starting location updates triggers the system prompt and
        // registers ANY in System Settings > Location Services, then stops as soon as decided.
        manager.requestWhenInUseAuthorization()
        manager.startUpdatingLocation()
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            let latest = self.manager.authorizationStatus
            self.status = latest
            if latest != .notDetermined {
                self.manager.stopUpdatingLocation()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in self.manager.stopUpdatingLocation() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.manager.stopUpdatingLocation() }
    }
}

struct PermissionsView: View {
    @State private var screenRecording = CGPreflightScreenCaptureAccess()
    @State private var permissionRevision = 0
    @State private var accessibility = Permissions.accessibilityGranted
    @State private var pasteboard = NSPasteboard.general.accessBehavior
    @State private var automation: [String: OSStatus] = [:]
    @State private var service = Permissions.fan.status
    @State private var requestingAutomation = false
    @State private var message: String?

    var body: some View {
        SettingsForm {
            Section {
                row("屏幕录制", status: screenRecording ? "已允许" : "未授权") {
                    Permissions.configureScreenRecording(granted: screenRecording)
                }
                row("辅助功能", status: accessibility ? "已允许" : "未授权", configure: Permissions.configureAccessibility)
                row("剪贴板访问", status: pasteboardStatus, configure: Permissions.configurePasteboard)
                row("定位服务", status: locationStatus, configure: Permissions.configureLocation)
                row("自动化", status: automationStatus, configure: configureAutomation)
                    .disabled(requestingAutomation)
                    .help("允许 ANY 控制 Finder 和系统事件")
                LabeledContent("后台服务") {
                    switch service {
                    case .enabled:
                        Text("已启用")
                        Button("停用") {
                            Task {
                                do { try await Permissions.fan.unregister() }
                                catch {
                                    RuntimeLog.record("permissions.fan.unregister", .failed, error: error)
                                    message = error.localizedDescription
                                }
                                service = Permissions.fan.status
                            }
                        }
                    case .requiresApproval:
                        Text("等待批准")
                        Button("配置…") { SMAppService.openSystemSettingsLoginItems() }
                    default:
                        Text("未启用")
                        Button("启用…") {
                            do {
                                try Permissions.fan.register()
                                service = Permissions.fan.status
                                if service == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
                            } catch {
                                RuntimeLog.record("permissions.fan.register", .failed, error: error)
                                message = error.localizedDescription
                            }
                        }
                    }
                }
            } footer: {
                Text("授权后，ANY 中使用同一权限的功能会共享该授权。")
            }
            if let message { Text(message) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            permissionRevision += 1
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didDeactivateApplicationNotification)) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.bundleIdentifier == "com.apple.systempreferences" { permissionRevision += 1 }
        }
        .onReceive(NSPasteboard.general.publisher(for: \.accessBehavior)) { pasteboard = $0 }
        .task(id: permissionRevision) {
            // Returning from System Settings immediately refreshes every row. Only the
            // screen check needs a new process, so keep it outside the polling loop.
            async let screenAccess = ScreenCaptureWorker.hasAccess()
            await refreshSystemStatus()
            if let granted = try? await screenAccess, !Task.isCancelled { screenRecording = granted }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                await refreshSystemStatus()
            }
        }
    }

    private func refreshSystemStatus() async {
        accessibility = Permissions.accessibilityGranted
        pasteboard = NSPasteboard.general.accessBehavior
        service = Permissions.fan.status
        for id in Permissions.targets {
            let status = await Task.detached { Permissions.automation(id) }.value
            guard !Task.isCancelled else { return }
            automation[id] = status
        }
    }

    private func row(_ title: String, status: String, configure: @escaping () -> Void) -> some View {
        LabeledContent(title) {
            Text(status)
            Button("配置…", action: configure)
                .accessibilityLabel("配置" + title)
        }
    }

    private var pasteboardStatus: String {
        switch pasteboard {
        case .alwaysAllow: "始终允许"
        case .alwaysDeny: "已拒绝"
        case .ask: "每次询问"
        default: "系统默认"
        }
    }

    private var locationStatus: String {
        switch Permissions.location.status {
        case .authorizedAlways, .authorizedWhenInUse: "已允许"
        case .denied: "已拒绝"
        case .restricted: "受系统限制"
        case .notDetermined: "未授权"
        @unknown default: "未知"
        }
    }

    private var automationStatus: String {
        guard automation.count == Permissions.targets.count else { return "检查中…" }
        if automation.values.contains(OSStatus(procNotFound)) { return "目标应用未运行" }
        let count = automation.values.filter { $0 == noErr }.count
        if count == Permissions.targets.count { return "已允许" }
        return count == 0 ? "未授权" : "已允许 \(count)/\(Permissions.targets.count)"
    }

    private func configureAutomation() {
        let missing = Permissions.targets.filter { automation[$0] != noErr }
        guard !missing.isEmpty else {
            Permissions.openPrivacyPane("Automation")
            return
        }
        requestingAutomation = true
        Task {
            defer { requestingAutomation = false }
            for id in missing {
                do { try await Permissions.requestAutomation(id) }
                catch { message = error.localizedDescription }
            }
        }
    }
}
