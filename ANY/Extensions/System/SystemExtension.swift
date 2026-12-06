import SwiftUI

final class SystemExtension: ANYExtension {
    let manifest = ExtensionManifest(
        id: "system",
        title: "系统",
        subtitle: "锁屏、睡眠、深色模式、音量、媒体、蓝牙和 Wi-Fi",
        icon: .symbol("gearshape.2.fill")
    )

    private let controls: SystemControls
    private let cleaning = KeyboardCleaningSession()

    init(controls: SystemControls = .live) {
        self.controls = controls
    }

    func activate(context: ExtensionContext) {
        let clean = CommandDescriptor(
            id: "clean-keyboard", title: "清理键盘", subtitle: "暂停键盘输入，点击解除按钮恢复",
            icon: .symbol("keyboard"), keywords: ["键盘清洁", "擦键盘", "keyboard cleaning", "keyboard lock"]
        ) { [cleaning] invocation in
            await cleaning.start(using: invocation.host)
            return .keepOpen
        }
        context.capabilities.register(command: clean)
        let cleaningID = "\(manifest.id)/\(clean.id)"
        context.capabilities.register(menuBarItem: MenuBarContribution(
            id: clean.id, title: clean.title, systemImage: "keyboard"
        ) { host in host.invoke(commandID: cleaningID) })

        let controls = self.controls
        var commands = [
            command("lock-screen", "锁定屏幕", symbol: "lock.fill", keywords: ["lock screen"]) { _ in
                SystemActions.lockScreen()
                return nil
            },
            command("sleep", "睡眠", symbol: "moon.zzz.fill", keywords: ["sleep"]) { _ in
                SystemActions.sleep()
                return nil
            },
            command("toggle-appearance", "切换深色模式", symbol: "circle.lefthalf.filled", keywords: ["dark mode", "appearance", "theme"]) { _ in
                try await SystemActions.toggleDarkMode()
                return nil
            },
            command("screen-saver", "启动屏幕保护程序", symbol: "sparkles.tv.fill", keywords: ["screen saver"]) { _ in
                SystemActions.startScreenSaver()
                return nil
            },
            command(
                "empty-trash", "清空废纸篓", symbol: "trash.fill", keywords: ["empty trash"],
                confirmation: .init(title: "清空废纸篓？", message: "废纸篓中的项目将被永久删除，此操作无法撤销。", confirmTitle: "清空")
            ) { _ in
                try await SystemActions.emptyTrash()
                return nil
            },
            command(
                "restart", "重新启动", symbol: "arrow.clockwise.circle.fill", keywords: ["restart", "reboot"],
                confirmation: .init(title: "确定要重新启动吗？", message: nil, confirmTitle: "重新启动")
            ) { _ in
                try await SystemActions.restart()
                return nil
            },
            command(
                "shut-down", "关机", symbol: "power.circle.fill", keywords: ["shut down", "power off"],
                confirmation: .init(title: "确定要关机吗？", message: nil, confirmTitle: "关机")
            ) { _ in
                try await SystemActions.shutDown()
                return nil
            },
            command("toggle-mute", "切换静音", symbol: "speaker.slash.fill", keywords: ["mute", "unmute", "volume", "音量"]) { _ in
                SystemControls.muteMessage(isMuted: try controls.toggleMute())
            },
            command("volume-up", "调高音量", symbol: "speaker.wave.3.fill", keywords: ["volume up", "louder"]) { _ in
                SystemControls.volumeMessage(try controls.turnVolumeUp())
            },
            command("volume-down", "调低音量", symbol: "speaker.wave.1.fill", keywords: ["volume down", "quieter"]) { _ in
                SystemControls.volumeMessage(try controls.turnVolumeDown())
            },
            command(
                "set-volume", "设置音量", symbol: "speaker.wave.2.fill", keywords: ["set volume", "volume"],
                subtitle: "例如 vol 40", argument: CommandArgument(placeholder: "0–100"), defaultAlias: "vol"
            ) { invocation in
                guard let raw = invocation.argument, let percent = SystemControls.parseVolume(raw) else {
                    throw SystemControlError.invalidVolume
                }
                return SystemControls.volumeMessage(try controls.setVolume(percent))
            },
            command("play-pause", "播放 / 暂停", symbol: "playpause.fill", keywords: ["play", "pause", "media", "媒体"]) { _ in
                try controls.playPause()
                return nil
            },
            command("next-track", "下一首", symbol: "forward.end.fill", keywords: ["next track", "skip", "media", "媒体"]) { _ in
                try controls.nextTrack()
                return nil
            },
            command("previous-track", "上一首", symbol: "backward.end.fill", keywords: ["previous track", "media", "媒体"]) { _ in
                try controls.previousTrack()
                return nil
            },
            command("toggle-bluetooth", "开关蓝牙", symbol: "bluetooth", keywords: ["bluetooth", "toggle bluetooth"]) { _ in
                SystemControls.bluetoothMessage(isOn: try controls.toggleBluetooth())
            },
            command("toggle-wifi", "开关 Wi-Fi", symbol: "wifi", keywords: ["wifi", "wi-fi", "wlan", "无线网络"]) { _ in
                SystemControls.wifiMessage(isOn: try controls.toggleWiFi())
            },
        ]
        commands += SystemControls.presets.map { preset in
            command(
                "volume-\(preset)", "音量设为 \(preset)%", symbol: "speaker.wave.2.fill",
                keywords: ["volume \(preset)", "set volume"]
            ) { _ in
                SystemControls.volumeMessage(try controls.setVolume(preset))
            }
        }
        context.capabilities.register(commands: commands)
    }

    func deactivate() { cleaning.finish() }

    private func command(
        _ id: String,
        _ title: String,
        symbol: String,
        keywords: [String],
        subtitle: String? = nil,
        argument: CommandArgument? = nil,
        defaultAlias: String? = nil,
        confirmation: ItemAction.Confirmation? = nil,
        run: @escaping (CommandInvocation) async throws -> String?
    ) -> CommandDescriptor {
        CommandDescriptor(
            id: id,
            title: title,
            subtitle: subtitle ?? manifest.title,
            icon: .symbol(symbol),
            keywords: keywords,
            defaultAlias: defaultAlias,
            argument: argument,
            confirmation: confirmation,
            isDestructive: confirmation != nil,
            actionTitle: title,
            actionSymbol: "play.fill"
        ) { invocation in
            let span = RuntimeLog.Span()
            RuntimeLog.record("system.command", .started, component: id, span: span)
            do {
                if let message = try await run(invocation) {
                    invocation.host.showToast(message)
                }
                RuntimeLog.record("system.command.returned", component: id, span: span)
            } catch let error as SystemControlError {
                RuntimeLog.record("system.command", .failed, component: id, span: span, error: error)
                invocation.host.showToast(error.localizedDescription, style: .failure)
            } catch {
                RuntimeLog.record("system.command", .failed, component: id, span: span, error: error)
                invocation.host.showToast("执行失败：\(error.localizedDescription)", style: .failure)
            }
            return .dismiss
        }
    }
}
