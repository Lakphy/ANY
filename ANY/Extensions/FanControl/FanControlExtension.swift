import SwiftUI

final class FanControlExtension: ANYExtension {
    let manifest = ExtensionManifest(
        id: "fan-control",
        title: "风扇控制",
        subtitle: "查看实时转速并临时调整 Mac 风扇",
        icon: .symbol("fan")
    )

    private let control = FanControl()

    func activate(context: ExtensionContext) {
        control.activate()
        context.capabilities.register(command: CommandDescriptor(
            id: "open",
            title: manifest.title,
            subtitle: manifest.subtitle,
            icon: manifest.icon,
            keywords: ["风扇转速", "调速", "散热", "fan", "rpm", "fan speed", "smc"]
        ) { [self] _ in
            .push(.detail(DetailPage(title: manifest.title, icon: manifest.icon) {
                FanControlView(control: control)
            }))
        })
    }

    func deactivate() { control.deactivate() }
}
