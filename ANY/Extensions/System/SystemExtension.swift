import SwiftUI

final class SystemExtension: ANYExtension {
    let manifest = ExtensionManifest(
        id: "system",
        title: "系统",
        subtitle: "锁屏、睡眠、深色模式等系统命令",
        icon: .symbol("gearshape.2.fill")
    )

    func activate(context: ExtensionContext) {
        context.capabilities.register(commands: [
            command("lock-screen", "锁定屏幕", symbol: "lock.fill", keywords: ["lock screen"]) {
                SystemActions.lockScreen()
            },
            command("sleep", "睡眠", symbol: "moon.zzz.fill", keywords: ["sleep"]) {
                SystemActions.sleep()
            },
            command("toggle-appearance", "切换深色模式", symbol: "circle.lefthalf.filled", keywords: ["dark mode", "appearance", "theme"]) {
                try await SystemActions.toggleDarkMode()
            },
            command("screen-saver", "启动屏幕保护程序", symbol: "sparkles.tv.fill", keywords: ["screen saver"]) {
                SystemActions.startScreenSaver()
            },
            command(
                "empty-trash", "清空废纸篓", symbol: "trash.fill", keywords: ["empty trash"],
                confirmation: .init(title: "清空废纸篓？", message: "废纸篓中的项目将被永久删除，此操作无法撤销。", confirmTitle: "清空")
            ) {
                try await SystemActions.emptyTrash()
            },
            command(
                "restart", "重新启动", symbol: "arrow.clockwise.circle.fill", keywords: ["restart", "reboot"],
                confirmation: .init(title: "确定要重新启动吗？", message: nil, confirmTitle: "重新启动")
            ) {
                try await SystemActions.restart()
            },
            command(
                "shut-down", "关机", symbol: "power.circle.fill", keywords: ["shut down", "power off"],
                confirmation: .init(title: "确定要关机吗？", message: nil, confirmTitle: "关机")
            ) {
                try await SystemActions.shutDown()
            },
        ])
    }

    private func command(
        _ id: String,
        _ title: String,
        symbol: String,
        keywords: [String],
        confirmation: ItemAction.Confirmation? = nil,
        run: @escaping () async throws -> Void
    ) -> CommandDescriptor {
        CommandDescriptor(
            id: id,
            title: title,
            subtitle: manifest.title,
            icon: .symbol(symbol),
            keywords: keywords,
            confirmation: confirmation,
            isDestructive: confirmation != nil,
            actionTitle: title,
            actionSymbol: "play.fill"
        ) { invocation in
            do {
                try await run()
            } catch {
                invocation.host.showToast("执行失败：\(error.localizedDescription)", style: .failure)
            }
            return .dismiss
        }
    }
}
