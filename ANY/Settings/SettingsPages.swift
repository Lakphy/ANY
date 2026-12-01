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
                Text("在任意位置按下快捷键即可打开 ANY。")
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("有选中文字时在选区旁显示", isOn: $settings.hotKeyUsesSelection)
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
struct AccessibilityAccessRow: View {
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

/// Standard page for one extension: enable switch, framework-managed Command aliases,
/// then the extension's own settings sections.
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
                    Text("在主搜索框中输入别名可快速触发对应命令，留空则不设别名。")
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

/// Native grouped-form row for any registered command: icon + title on the left, alias field on the right.
private struct CommandSettingsRow: View {
    let command: CapabilityRegistry.RegisteredCommand
    let store: CommandStore

    var body: some View {
        let descriptor = command.descriptor
        let id = command.qualifiedID

        LabeledContent {
            TextField(
                "",
                text: Binding(
                    get: { store.alias(for: id, default: descriptor.defaultAlias) },
                    set: { store.setAlias($0, for: id, default: descriptor.defaultAlias) }
                ),
                prompt: Text("别名")
            )
            .labelsHidden()
            .multilineTextAlignment(.trailing)
            .frame(maxWidth: 120)
            .help("在主搜索框中输入此别名快速触发")
        } label: {
            HStack(spacing: Theme.Space.s) {
                ItemIconView(icon: descriptor.icon, size: Theme.IconSize.small)
                Text(descriptor.title)
                    .lineLimit(1)
            }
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
