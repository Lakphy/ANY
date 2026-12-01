import AppKit

final class ColorPickerExtension: ANYExtension {
    let manifest = ExtensionManifest(
        id: "color-picker",
        title: "屏幕取色",
        subtitle: "从屏幕选取像素并复制 HEX 色值",
        icon: .symbol("eyedropper")
    )

    private let sample: @MainActor () async -> NSColor?
    private let copy: @MainActor (String) -> Void
    private var activeSession: UUID?

    init(
        sample: @escaping @MainActor () async -> NSColor? = { await NSColorSampler().sample() },
        copy: @escaping @MainActor (String) -> Void = Pasteboard.copy
    ) {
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

    private func pick(using host: any ExtensionHost) async {
        guard activeSession == nil else { return }
        let session = UUID()
        activeSession = session
        host.hideLauncher(animated: false)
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
        let hex = String(format: "#%02X%02X%02X", byte(rgb.redComponent), byte(rgb.greenComponent), byte(rgb.blueComponent))
        copy(hex)
        host.showToast("已复制 \(hex)")
    }
}
