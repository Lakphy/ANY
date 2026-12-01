import AppKit

final class ColorPickerExtension: ANYExtension {
    let manifest = ExtensionManifest(
        id: "color-picker",
        title: "屏幕取色",
        subtitle: "从屏幕选取像素并复制 HEX 色值",
        icon: .symbol("eyedropper")
    )

    private let waitForResignation: @MainActor () async -> Void
    private let activate: @MainActor () async -> Bool
    private let sample: @MainActor () async -> NSColor?
    private let copy: @MainActor (String) -> Void
    private var activeSession: UUID?

    init(
        waitForResignation: @escaping @MainActor () async -> Void = ColorPickerExtension.waitForNextMainTurn,
        activate: @escaping @MainActor () async -> Bool = ColorPickerExtension.activateForColorSampling,
        sample: @escaping @MainActor () async -> NSColor? = { await NSColorSampler().sample() },
        copy: @escaping @MainActor (String) -> Void = Pasteboard.copy
    ) {
        self.waitForResignation = waitForResignation
        self.activate = activate
        self.sample = sample
        self.copy = copy
    }

    func activate(context: ExtensionContext) {
        let command = CommandDescriptor(
            id: "pick",
            title: manifest.title,
            subtitle: manifest.subtitle,
            icon: manifest.icon,
            keywords: ["取色器", "吸管", "color picker", "eyedropper", "hex"],
            actionTitle: "选取颜色",
            actionSymbol: "eyedropper"
        ) { [weak self] invocation in
            await self?.pick(using: invocation.host)
            return .keepOpen
        }
        context.capabilities.register(command: command)
        let commandID = "\(manifest.id)/\(command.id)"
        context.capabilities.register(menuBarItem: MenuBarContribution(
            id: command.id, title: command.title, systemImage: "eyedropper"
        ) { host in
            host.invoke(commandID: commandID)
        })
    }

    func deactivate() {
        activeSession = nil
    }

    /// `orderOut` posts the panel's resignation after `hide` returns. One main-queue turn lets
    /// that land before the loupe is created, and again after `activate()` before we read `isActive`.
    private static func waitForNextMainTurn() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                continuation.resume()
            }
        }
    }

    /// The launcher panel does not activate ANY. Activate this menu-bar app after it has resigned
    /// so the system loupe can appear over whichever app is frontmost. Failure is not Esc.
    private static func activateForColorSampling() async -> Bool {
        NSApp.activate()
        await waitForNextMainTurn()
        return NSApp.isActive
    }

    private func pick(using host: any ExtensionHost) async {
        guard activeSession == nil else { return }
        let session = UUID()
        activeSession = session
        host.setSuppressesLauncherHotKey(true)
        defer { releaseHotKeySuppression(for: session, host: host) }

        host.hideLauncher(animated: false)
        await waitForResignation()
        guard activeSession == session else { return }
        guard await activate() else {
            guard activeSession == session else { return }
            activeSession = nil
            host.showToast("无法打开取色器", style: .failure)
            return
        }
        let color = await sample()
        // A disabled or reactivated extension must ignore the previous sampler's result.
        guard activeSession == session else { return }
        activeSession = nil
        guard let color else { return }
        guard let rgb = color.usingColorSpace(.sRGB) else {
            host.showToast("无法将所选颜色转换为 sRGB", style: .failure)
            return
        }
        func byte(_ component: CGFloat) -> Int {
            Int((min(1, max(0, component)) * 255).rounded())
        }
        let hex = String(format: "#%02X%02X%02X", UInt32(byte(rgb.redComponent)), UInt32(byte(rgb.greenComponent)), UInt32(byte(rgb.blueComponent)))
        copy(hex)
        host.showToast("已复制 \(hex)")
    }

    /// Drops the hotkey block when this pick still owns it, or when deactivation cleared the
    /// session and nothing newer replaced it. A pick that started afterwards keeps its own block.
    private func releaseHotKeySuppression(for session: UUID, host: any ExtensionHost) {
        if activeSession == session {
            activeSession = nil
        } else if activeSession != nil {
            return
        }
        host.setSuppressesLauncherHotKey(false)
    }
}
