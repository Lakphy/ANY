import AppKit
import Carbon
import ServiceManagement
import SwiftUI

enum Permissions {
    // Set before opening system UI so a declined grant is retried from Settings.
    static func beginInitialSetup(fans: Bool, system: Bool, clipboard: Bool) async {
        let defaults = UserDefaults.standard
        let key = "permissions.didBeginSetup.v1"
        guard !defaults.bool(forKey: key) else { return }
        defaults.set(true, forKey: key)
        if fans && fan.status == .notRegistered { try? fan.register() }
        for id in targets where system {
            if await Task.detached(operation: { automation(id) }).value != noErr {
                try? await requestAutomation(id)
            }
        }
        if clipboard && NSPasteboard.general.accessBehavior == .default { _ = NSPasteboard.general.string(forType: .string) }
        if !SelectionReader.hasAccess(prompt: false) { _ = SelectionReader.hasAccess(prompt: true) }
        if fans && fan.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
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
        if result == errAEEventNotPermitted,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        } else if result != noErr { throw NSError(domain: NSOSStatusErrorDomain, code: Int(result)) }
    }
}

struct PermissionsView: View {
    @State private var status: [String: OSStatus] = [:]
    @State private var service = Permissions.fan.status
    @State private var message: String?
    @State private var pasteboard = NSPasteboard.general.accessBehavior
    @State private var requesting = false

    var body: some View {
        SettingsForm {
            Section("读取选区与模拟粘贴") { AccessibilityAccessRow() }
            Section("系统命令自动化") {
                ForEach(Permissions.targets, id: \.self) { id in
                    LabeledContent(id == "com.apple.finder" ? "Finder" : "系统事件") {
                        if status[id] == noErr { Text("已允许") }
                        else {
                            Button("配置…") {
                                requesting = true
                                Task {
                                    defer { requesting = false }
                                    do { try await Permissions.requestAutomation(id) }
                                    catch { message = error.localizedDescription }
                                }
                            }.disabled(requesting)
                        }
                    }
                }
            }
            Section("剪贴板历史") {
                LabeledContent("剪贴板访问") {
                    Text(pasteboard == .alwaysAllow ? "始终允许" : pasteboard == .alwaysDeny ? "已拒绝" : pasteboard == .ask ? "每次询问" : "系统默认")
                    Button("配置…") {
                        if NSPasteboard.general.accessBehavior == .default { _ = NSPasteboard.general.string(forType: .string) }
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
            Section("风扇控制服务") {
                LabeledContent("后台服务") {
                    switch service {
                    case .enabled:
                        Button("停用") {
                            Task {
                                do { try await Permissions.fan.unregister() }
                                catch { message = error.localizedDescription }
                                service = Permissions.fan.status
                            }
                        }
                    case .requiresApproval:
                        Button("前往允许…") { SMAppService.openSystemSettingsLoginItems() }
                    default:
                        Button("启用…") {
                            do {
                                try Permissions.fan.register()
                                service = Permissions.fan.status
                                if service == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
                            } catch { message = error.localizedDescription }
                        }
                    }
                }
                Text(service == .enabled ? "已启用，可直接设定转速和恢复自动控制。" : "启用后，在系统设置的登录项与扩展中允许 ANY 后台运行。")
            }
            if let message { Text(message) }
        }
        .task {
            while !Task.isCancelled {
                for id in Permissions.targets {
                    status[id] = await Task.detached { Permissions.automation(id) }.value
                }
                service = Permissions.fan.status
                pasteboard = NSPasteboard.general.accessBehavior
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}
