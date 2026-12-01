import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Grouped form that sits directly on the launcher's glass.
struct SettingsForm<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        Form {
            content
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .scrollIndicators(.hidden)
        .scrollEdgeEffectStyle(.soft, for: .vertical)
    }
}

struct GeneralSettingsView: View {
    @Bindable var settings: AppSettings

    var body: some View {
        SettingsForm {
            Section {
                Picker("唤起快捷键", selection: $settings.hotKey) {
                    ForEach(HotKeyPreset.allCases) { preset in
                        Text(preset.hotKey.displayText).tag(preset)
                    }
                }
                Picker("隐藏后返回首页", selection: $settings.popToRootPolicy) {
                    ForEach(PopToRootPolicy.allCases) { policy in
                        Text(policy.title).tag(policy)
                    }
                }
            } footer: {
                Text("在任意位置按下快捷键即可打开 ANY。也可以在各个扩展的设置页面中，为单个命令绑定全局快捷键或别名。")
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("有选中文字时在选区旁显示", isOn: $settings.hotKeyUsesSelection)
                AccessibilityAccessRow()
            } header: {
                Text("划词")
            } footer: {
                Text("在任意应用中选中文字后按下 \(settings.hotKey.hotKey.displayText)，匹配的划词工具（如翻译、计算）会直接显示在选区旁边；没有选中文字时照常打开 ANY。读取选中的文字需要辅助功能权限。")
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("登录时自动启动", isOn: Binding(
                    get: { settings.launchAtLogin },
                    set: { settings.setLaunchAtLogin($0) }
                ))
            }
        }
    }
}

/// Platform-wide AI configuration shared by all AI-powered extensions.
struct AISettingsView: View {
    @Bindable var ai: AIService

    @State private var testState = TestState.idle

    private enum TestState {
        case idle
        case testing
        case succeeded(String)
        case failed(String)
    }

    var body: some View {
        SettingsForm {
            Section {
                Picker("接口协议", selection: $ai.api) {
                    ForEach(LanguageModelAPI.allCases) { api in
                        Text("\(api.name)（\(api.vendor)）").tag(api)
                    }
                }
                TextField("Base URL", text: $ai.baseURL, prompt: Text(ai.api.defaultBaseURL))
                SecureField("API Key", text: $ai.apiKey, prompt: Text("未设置"))
                TextField("模型", text: $ai.model, prompt: Text("模型名称"))
                LabeledContent("连接") {
                    HStack(spacing: Theme.Space.s) {
                        status
                        Button("测试", action: test)
                            .disabled(isTesting || !ai.isConfigured)
                    }
                }
                .onChange(of: ai.configurationSignature) { testState = .idle }
            } header: {
                Text("默认语言模型")
            } footer: {
                Text("全局 AI 配置可供翻译及未来所有 AI 扩展共享。Base URL 留空使用官方地址，可填到 /v1 或完整接口地址；API Key 保存在系统钥匙串中。")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var isTesting: Bool {
        if case .testing = testState { return true }
        return false
    }

    @ViewBuilder
    private var status: some View {
        switch testState {
        case .idle:
            EmptyView()
        case .testing:
            ProgressView().controlSize(.small)
        case .succeeded(let text):
            Label(text, systemImage: "checkmark")
                .foregroundStyle(.secondary)
                .lineLimit(1)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func test() {
        testState = .testing
        Task {
            do {
                let reply = try await ai.testConnection()
                testState = .succeeded(reply.isEmpty ? "已连接" : reply)
            } catch {
                testState = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }
}

/// System Settings doesn't announce changes to the permission, so it's checked while the row is visible.
private struct AccessibilityAccessRow: View {
    @State private var isTrusted = SelectionReader.hasAccess(prompt: false)

    var body: some View {
        LabeledContent("辅助功能权限") {
            if isTrusted {
                Label("已允许", systemImage: "checkmark")
                    .foregroundStyle(.secondary)
            } else {
                Button("前往允许…") { SelectionReader.requestAccess() }
            }
        }
        .task {
            while !Task.isCancelled {
                isTrusted = SelectionReader.hasAccess(prompt: false)
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

/// Standard page for one extension: enable switch, framework-managed Commands (visibility,
/// alias, global hotkey), then the extension's own settings sections.
struct ExtensionSettingsPage: View {
    let ext: any ANYExtension
    let registry: ExtensionRegistry

    var body: some View {
        let manifest = ext.manifest
        let isEnabled = registry.isEnabled(manifest.id)
        let registeredCommands = registry.services.capabilities.commands(for: manifest.id)

        SettingsForm {
            Section {
                Toggle("启用", isOn: Binding(
                    get: { registry.isEnabled(manifest.id) },
                    set: { registry.setEnabled($0, for: manifest.id) }
                ))
                .disabled(!manifest.canBeDisabled)
            } footer: {
                Text(manifest.canBeDisabled ? manifest.subtitle : "\(manifest.subtitle)。这是 ANY 的核心扩展，无法关闭。")
                    .foregroundStyle(.secondary)
            }

            if !registeredCommands.isEmpty {
                Section {
                    ForEach(registeredCommands) { command in
                        CommandSettingsRow(
                            command: command,
                            store: registry.services.commands
                        )
                    }
                } header: {
                    Text("命令")
                } footer: {
                    Text("可为每个命令设置开关、快捷别名与全局快捷键。")
                        .foregroundStyle(.secondary)
                }
                .disabled(!isEnabled)
            }

            if let settings = ext.makeSettingsView(context: registry.settingsContext(for: ext)) {
                settings
                    .disabled(!isEnabled)
            }
        }
    }
}

/// Unified row for any registered command: icon, title, inline alias field, global hotkey recorder, and toggle.
private struct CommandSettingsRow: View {
    let command: CapabilityRegistry.RegisteredCommand
    let store: CommandStore

    var body: some View {
        let descriptor = command.descriptor
        let id = command.qualifiedID
        let enabled = store.isEnabled(id, canBeDisabled: descriptor.canBeDisabled)

        HStack(spacing: Theme.Space.s) {
            ItemIconView(icon: descriptor.icon, size: Theme.IconSize.small)
            Text(descriptor.title)
                .font(Theme.Typography.body)
                .lineLimit(1)

            Spacer(minLength: Theme.Space.s)

            TextField(
                "",
                text: Binding(
                    get: { store.alias(for: id, default: descriptor.defaultAlias) },
                    set: { store.setAlias($0, for: id, default: descriptor.defaultAlias) }
                ),
                prompt: Text("别名")
            )
            .textFieldStyle(.roundedBorder)
            .font(Theme.Typography.caption)
            .frame(width: 64)
            .disabled(!enabled)
            .help("在主搜索框中输入此别名快速触发")

            HotKeyRecorderButton(
                hotKey: Binding(
                    get: { store.hotKey(for: id) },
                    set: { store.setHotKey($0, for: id) }
                )
            )
            .disabled(!enabled)

            if descriptor.canBeDisabled {
                Toggle("", isOn: Binding(
                    get: { enabled },
                    set: { store.setEnabled($0, for: id, canBeDisabled: descriptor.canBeDisabled) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }
        }
    }
}

/// Coordinates with `LauncherWindowController` so keystrokes while recording a hotkey go solely
/// to the active recorder button instead of triggering launcher navigation.
enum HotKeyRecorderState {
    private(set) static var isRecording = false

    static func setRecording(_ recording: Bool) {
        isRecording = recording
    }
}

/// Click-to-record global hotkey button for commands. Press a modifier+key to bind, Esc to cancel,
/// or ⌫ while recording (or the × button) to clear.
private struct HotKeyRecorderButton: View {
    @Binding var hotKey: HotKey?

    @State private var isRecording = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: Theme.Space.xxs) {
            Button {
                isRecording ? stopRecording() : startRecording()
            } label: {
                Text(labelText)
                    .font(Theme.Typography.caption)
                    .foregroundStyle(isRecording ? .primary : (hotKey == nil ? .tertiary : .secondary))
                    .padding(.horizontal, Theme.Space.s)
                    .frame(minWidth: 72, minHeight: 22)
                    .background {
                        let pill = RoundedRectangle(cornerRadius: Theme.Space.xs + 2, style: .continuous)
                        if isRecording {
                            pill.fill(.fill.secondary)
                        } else {
                            pill.fill(.fill.tertiary)
                        }
                    }
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help(isRecording ? "按下快捷键组合（Esc 取消，⌫ 清除）" : "点击录制全局快捷键")

            if hotKey != nil, !isRecording {
                Button {
                    hotKey = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help("清除快捷键")
            }
        }
        .onDisappear { stopRecording() }
    }

    private var labelText: String {
        if isRecording { return "按下快捷键…" }
        return hotKey?.displayText ?? "录制快捷键"
    }

    private func startRecording() {
        stopRecording()
        isRecording = true
        HotKeyRecorderState.setRecording(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let code = Int(event.keyCode)
            let modifiers = event.modifierFlags.intersection(KeyShortcut.relevantModifiers)
            if code == kVK_Escape && modifiers.isEmpty {
                stopRecording()
                return nil
            }
            if (code == kVK_Delete || code == kVK_ForwardDelete) && modifiers.isEmpty {
                hotKey = nil
                stopRecording()
                return nil
            }
            if let recorded = HotKey(event: event) {
                hotKey = recorded
                stopRecording()
                return nil
            }
            return nil
        }
    }

    private func stopRecording() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        if isRecording {
            isRecording = false
            HotKeyRecorderState.setRecording(false)
        }
    }
}

struct AboutView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            ItemIconView(icon: .file(Bundle.main.bundlePath), size: Theme.IconSize.hero)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text("ANY")
                    .font(Theme.Typography.title.weight(.semibold))
                Text("版本 \(AppInfo.versionString)")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.secondary)
            }
            Text("随时按下快捷键，搜索应用、执行命令、计算、翻译、查看剪贴板历史。")
                .font(Theme.Typography.body)
                .foregroundStyle(.secondary)
        }
    }
}
