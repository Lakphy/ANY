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
                Text("在任意应用中选中文字后按下 \(settings.hotKey.hotKey.displayText)，可在选区旁查看匹配的卡片。例如，选中 100USD 可查看汇率，普通文本可查看翻译。没有选中文字时照常打开 ANY。读取选中的文字需要辅助功能权限。")
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("开机自动启动", isOn: Binding(
                    get: { settings.launchAtLogin },
                    set: { settings.setLaunchAtLogin($0) }
                ))
                if settings.launchAtLoginRequiresApproval {
                    LabeledContent("等待系统批准") {
                        Button("前往系统设置…") { settings.openLoginItemsSettings() }
                    }
                }
                if let error = settings.launchAtLoginError {
                    Text(error)
                        .font(Theme.Typography.callout)
                        .foregroundStyle(.red)
                }
            } footer: {
                Text(settings.launchAtLoginRequiresApproval
                     ? "请在系统设置的「通用 › 登录项与扩展」中允许 ANY 登录时启动。"
                     : "登录 macOS 时自动在后台启动 ANY。")
                    .foregroundStyle(.secondary)
            }
            Section {
                Button("打开本地诊断日志") { NSWorkspace.shared.open(RuntimeLog.directory) }
            } footer: {
                Text("记录运行结果、错误码和性能数据。日志仅保存在本机，按 UTC 日期轮转，最多保留最近 7 天、约 14 MiB。风扇后台服务日志由系统统一日志记录，可在终端运行：log show --predicate 'subsystem == \"com.lakphy.any.fan-control\"' --last 7d --info")
            }
        }
        .onAppear { settings.refreshLaunchAtLogin() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            settings.refreshLaunchAtLogin()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didDeactivateApplicationNotification)) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.bundleIdentifier == "com.apple.systempreferences" { settings.refreshLaunchAtLogin() }
        }
    }
}

/// Platform-wide AI configuration shared by all AI-powered extensions.
struct AISettingsView: View {
    @Bindable var ai: AIService
    @Bindable var decisions: CardDecisionService

    var body: some View {
        SettingsForm {
            Section {
                ModelConfigurationFields(ai: ai)
            } header: {
                Text("默认语言模型")
            } footer: {
                Text("供翻译等 AI 扩展使用。Base URL 可填写到 /v1 或完整接口地址，留空使用官方地址。API Key 保存在系统钥匙串中。")
            }
            Section {
                LabeledContent("接口协议", value: "TypeSafe System One")
                TextField("决策接口地址", text: $decisions.endpoint, prompt: Text(CardDecisionService.defaultEndpoint))
                ModelAPIKeyField(key: $decisions.apiKey)
                TextField("模型", text: $decisions.model, prompt: Text(CardDecisionService.defaultModel))
                ModelConnectionTest(component: "ai.decision", canTest: decisions.configuration != nil, run: decisions.testConnection)
                    .id(decisions.configuration)
                Toggle("用于搜索框", isOn: $decisions.searchEnabled)
                Toggle("用于划词", isOn: $decisions.selectionEnabled)
            } header: {
                Text("决策模型")
            } footer: {
                Text("开启后，ANY 会将对应入口的文本、候选卡片的标识和名称发送到此接口，按相关性评分筛选、排列卡片。请填写完整的 System One 接口地址。连接失败时使用本地排序。自建免鉴权接口可留空 API Key。")
            }
        }
    }
}

private struct ModelConfigurationFields: View {
    @Bindable var ai: AIService

    var body: some View {
        Group {
            Picker("接口协议", selection: $ai.api) {
                ForEach(LanguageModelAPI.allCases) { api in
                    Text("\(api.name)（\(api.vendor)）").tag(api)
                }
            }
            TextField("Base URL", text: $ai.baseURL, prompt: Text(ai.api.defaultBaseURL))
            ModelAPIKeyField(key: $ai.apiKey)
            TextField("模型", text: $ai.model, prompt: Text("模型名称"))
            ModelConnectionTest(component: "ai", canTest: ai.isConfigured, run: ai.testConnection)
                .id(ai.configurationSignature)
        }
    }
}

private struct ModelAPIKeyField: View {
    private enum FocusTarget { case entry, visibility }

    @Binding var key: String
    @State private var isRevealed = false
    @State private var isHovering = false
    @FocusState private var focus: FocusTarget?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    private var visibilityAction: String { isRevealed ? "隐藏 API Key" : "显示 API Key" }
    private var showsIcon: Bool { isHovering || focus != nil || isRevealed || voiceOverEnabled }

    var body: some View {
        LabeledContent("API Key") {
            HStack(spacing: Theme.Space.xs) {
                Group {
                    if isRevealed {
                        TextField("API Key", text: $key, prompt: Text("未设置"))
                    } else {
                        SecureField("API Key", text: $key, prompt: Text("未设置"))
                    }
                }
                .labelsHidden()
                .focused($focus, equals: .entry)
                if !key.isEmpty || isRevealed {
                    Button {
                        isRevealed.toggle()
                    } label: {
                        Image(systemName: isRevealed ? "eye.slash" : "eye")
                            .font(Theme.Typography.caption)
                            .foregroundStyle(.secondary)
                            .opacity(showsIcon ? 1 : 0)
                            .frame(width: Theme.Space.xxl, height: Theme.Space.xxl)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focused($focus, equals: .visibility)
                    .accessibilityLabel(visibilityAction)
                    .help(visibilityAction)
                }
            }
        }
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onDisappear { isRevealed = false }
    }
}

private struct ModelConnectionTest: View {
    let component: String
    let canTest: Bool
    let run: () async throws -> String

    @State private var testState = TestState.idle

    private enum TestState {
        case idle
        case testing
        case succeeded(String)
        case failed(String)
    }

    var body: some View {
        LabeledContent("连接") {
            HStack(spacing: Theme.Space.s) {
                status
                Button("测试", action: test)
                    .disabled(isTesting || !canTest)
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
        let span = RuntimeLog.Span()
        Task {
            do {
                let reply = try await run()
                RuntimeLog.record("settings.connectionTest", .ok, component: component, span: span)
                testState = .succeeded(reply.isEmpty ? "已连接" : reply)
            } catch {
                let statusCode: Int? = switch error {
                case LanguageModelError.rejected(let status, _): status
                case SystemOneClient.ServiceError.http(let status): status
                default: nil
                }
                RuntimeLog.record("settings.connectionTest", .failed, component: component, span: span, error: error, code: statusCode)
                testState = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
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
