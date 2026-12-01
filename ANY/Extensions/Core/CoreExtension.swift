import AppKit
import SwiftUI

/// Commands for ANY itself.
final class CoreExtension: ANYExtension {
    let manifest = ExtensionManifest(
        id: "any",
        title: "ANY",
        subtitle: "ANY 自身的设置与管理命令",
        icon: .symbol("sparkle.magnifyingglass"),
        canBeDisabled: false
    )

    func activate(context: ExtensionContext) {
        let icon = manifest.icon
        context.capabilities.register(commands: [
            CommandDescriptor(
                id: "settings",
                title: "ANY 设置",
                subtitle: "ANY",
                icon: .symbol("gearshape.fill"),
                keywords: ["settings", "preferences"],
                canBeDisabled: false,
                actionTitle: "打开设置",
                actionSymbol: "gearshape"
            ) { invocation in
                invocation.host.openSettings()
                return .keepOpen
            },
            CommandDescriptor(
                id: "about",
                title: "关于 ANY",
                subtitle: "ANY",
                icon: .symbol("info.circle.fill"),
                keywords: ["about", "version"],
                canBeDisabled: false,
                actionTitle: "查看",
                actionSymbol: "info.circle"
            ) { _ in
                .push(.detail(DetailPage(title: "关于 ANY", icon: icon) { AboutView() }))
            },
            CommandDescriptor(
                id: "quit",
                title: "退出 ANY",
                subtitle: "ANY",
                icon: .symbol("power"),
                keywords: ["quit", "exit"],
                canBeDisabled: false,
                isDestructive: true,
                actionTitle: "退出",
                actionSymbol: "power"
            ) { _ in
                NSApp.terminate(nil)
                return .dismiss
            },
        ])
    }

    func makeSettingsView(context: SettingsContext) -> AnyView? {
        AnyView(
            Section {
                EmptyView()
            } footer: {
                Text("唤起快捷键与登录启动可在「通用」中修改。")
                    .foregroundStyle(.secondary)
            }
        )
    }
}
