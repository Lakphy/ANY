import AppKit
import Testing
@testable import ANY

@MainActor
struct ColorPickerTests {
    @Test("The menu invokes the launcher command; sampling hides the panel and copies rounded sRGB")
    func pickAndCancel() async throws {
        let host = SpyExtensionHost()
        let services = makeIsolatedServices()
        var samples: [NSColor?] = [
            NSColor(srgbRed: 0.5, green: 1, blue: 1 / 255, alpha: 1),
            nil,
            NSColor(white: 0, alpha: 1),
        ]
        var copies: [String] = []
        let picker = ColorPickerExtension(sample: {
            #expect(host.lastHideAnimated == false)
            return samples.removeFirst()
        }, copy: { copies.append($0) })
        let registry = ExtensionRegistry(services: services)
        registry.register(picker)
        registry.activateEnabled(host: host)

        let menu = try #require(services.capabilities.menuBarItems.first)
        menu.item.action(host)
        let id = try #require(host.invokedCommands.first?.commandID)
        let command = try #require(services.capabilities.command(qualifiedID: id))
        let invocation = CommandInvocation(argument: nil, query: "", host: host)
        _ = await command.descriptor.run(invocation)
        #expect(copies == ["#80FF01"])
        #expect(host.toasts.map(\.message) == ["已复制 #80FF01"])

        _ = await command.descriptor.run(invocation)
        #expect(copies == ["#80FF01"])
        #expect(host.toasts.count == 1)

        // Grayscale samples also need conversion to three sRGB components.
        _ = await command.descriptor.run(invocation)
        #expect(copies == ["#80FF01", "#000000"])
    }

    @Test("Repeated invocations share one pending pick and disabling drops its result")
    func duplicateAndDisable() async throws {
        let host = SpyExtensionHost()
        let services = makeIsolatedServices()
        let registry = ExtensionRegistry(services: services)
        let invocation = CommandInvocation(argument: nil, query: "", host: host)
        var sampleCount = 0
        let picker = ColorPickerExtension(sample: {
            sampleCount += 1
            if sampleCount == 1 {
                let command = services.capabilities.command(qualifiedID: "color-picker/pick")
                _ = await command?.descriptor.run(invocation)
                registry.setEnabled(false, for: "color-picker")
            }
            return .white
        }, copy: { _ in Issue.record("A disabled picker copied a stale sample") })
        registry.register(picker)
        registry.activateEnabled(host: host)
        let command = try #require(services.capabilities.command(qualifiedID: "color-picker/pick"))
        _ = await command.descriptor.run(invocation)
        #expect(sampleCount == 1)
        #expect(host.hideLauncherCount == 1)
        #expect(host.toasts.isEmpty)
        #expect(services.capabilities.menuBarItems.isEmpty)
    }
}
