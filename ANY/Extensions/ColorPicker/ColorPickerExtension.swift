import AppKit

final class ColorPickerExtension: ANYExtension {
    let manifest = ExtensionManifest(
        id: "color-picker",
        title: "屏幕取色",
        subtitle: "从屏幕选取像素并复制 HEX 色值",
        icon: .symbol("eyedropper")
    )

    private let waitForResignation: @MainActor () async -> Void
    private let sample: @MainActor () async -> NSColor?
    private let copy: @MainActor (String) -> Void
    private var activeSession: UUID?

    init(
        waitForResignation: @escaping @MainActor () async -> Void = ColorPickerExtension.waitForNextMainTurn,
        sample: @escaping @MainActor () async -> NSColor? = { await NSColorSampler().sample() },
        copy: @escaping @MainActor (String) -> Void = Pasteboard.copy
    ) {
        self.waitForResignation = waitForResignation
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
    /// that land before the system presents the loupe over the frontmost app.
    private static func waitForNextMainTurn() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                continuation.resume()
            }
        }
    }

    private func pick(using host: any ExtensionHost) async {
        // A grant revoked since setup sends the user back to the permission onboarding.
        guard activeSession == nil, await host.confirmPermissions(), activeSession == nil,
              host.beginScreenSelection() else { return }
        let session = UUID()
        activeSession = session
        defer {
            if activeSession == session { activeSession = nil }
            host.endScreenSelection()
        }

        host.hideLauncher(animated: false)
        await waitForResignation()
        guard activeSession == session else { return }
        let color = await sample()
        // A disabled or reactivated extension must ignore the previous sampler's result.
        guard activeSession == session else { return }
        guard let color else {
            RuntimeLog.record("colorPicker.sample", .cancelled, component: manifest.id)
            return
        }
        guard let rgb = color.usingColorSpace(.sRGB) else {
            RuntimeLog.record("colorPicker.convert", .failed, component: manifest.id)
            host.showToast("无法将所选颜色转换为 sRGB", style: .failure)
            return
        }
        RuntimeLog.record("colorPicker.sample", .ok, component: manifest.id)
        func byte(_ component: CGFloat) -> Int {
            Int((min(1, max(0, component)) * 255).rounded())
        }
        let hex = String(format: "#%02X%02X%02X", UInt32(byte(rgb.redComponent)), UInt32(byte(rgb.greenComponent)), UInt32(byte(rgb.blueComponent)))
        copy(hex)
        host.showToast("已复制 \(hex)")
    }
}
