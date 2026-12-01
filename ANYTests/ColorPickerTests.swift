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
        let picker = ColorPickerExtension(waitForResignation: {}, activate: { true }, sample: {
            #expect(host.lastHideAnimated == false)
            #expect(host.suppressesLauncherHotKey)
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
        #expect(!host.suppressesLauncherHotKey)
    }

    @Test("Repeated invocations share one pending pick and disabling drops its result")
    func duplicateAndDisable() async throws {
        let host = SpyExtensionHost()
        let services = makeIsolatedServices()
        let registry = ExtensionRegistry(services: services)
        let invocation = CommandInvocation(argument: nil, query: "", host: host)
        var sampleCount = 0
        let picker = ColorPickerExtension(waitForResignation: {}, activate: { true }, sample: {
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
        #expect(!host.suppressesLauncherHotKey)
    }

    @Test("Sampling waits until the launcher has resigned, then activates before the loupe")
    func activatesAfterTheLauncherResigns() async throws {
        let host = SpyExtensionHost()
        let services = makeIsolatedServices()
        var order: [String] = []
        let picker = ColorPickerExtension(
            waitForResignation: {
                #expect(host.hideLauncherCount == 1)
                #expect(host.lastHideAnimated == false)
                order.append("resign")
            },
            activate: {
                order.append("activate")
                return true
            },
            sample: {
                #expect(host.suppressesLauncherHotKey)
                order.append("sample")
                return NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
            },
            copy: { _ in }
        )
        let registry = ExtensionRegistry(services: services)
        registry.register(picker)
        registry.activateEnabled(host: host)
        let command = try #require(services.capabilities.command(qualifiedID: "color-picker/pick"))
        _ = await command.descriptor.run(CommandInvocation(argument: nil, query: "", host: host))
        #expect(order == ["resign", "activate", "sample"])
        #expect(!host.suppressesLauncherHotKey)
    }

    @Test("Failing to activate reports an error and is not a silent cancel")
    func activationFailureIsNotACancel() async throws {
        let host = SpyExtensionHost()
        let services = makeIsolatedServices()
        var sampled = false
        let picker = ColorPickerExtension(
            waitForResignation: {},
            activate: { false },
            sample: {
                sampled = true
                return nil
            },
            copy: { _ in Issue.record("A failed activation copied a color") }
        )
        let registry = ExtensionRegistry(services: services)
        registry.register(picker)
        registry.activateEnabled(host: host)
        let command = try #require(services.capabilities.command(qualifiedID: "color-picker/pick"))
        let invocation = CommandInvocation(argument: nil, query: "", host: host)
        _ = await command.descriptor.run(invocation)
        #expect(!sampled)
        #expect(host.toasts.map(\.message) == ["无法打开取色器"])
        guard case .failure = host.toasts.first?.style else {
            Issue.record("Expected a failure toast, got \(String(describing: host.toasts.first?.style))")
            return
        }
        #expect(!host.suppressesLauncherHotKey)
    }
}

@MainActor
struct LauncherHotKeyPolicyTests {
    @Test("A suppressed hotkey does not hide or present, whether or not the launcher is visible")
    func suppressedHotKeyDoesNothing() {
        #expect(LauncherHotKeyPolicy.action(hotKeySuppressed: true, launcherVisible: false) == .ignore)
        #expect(LauncherHotKeyPolicy.action(hotKeySuppressed: true, launcherVisible: true) == .ignore)
        #expect(LauncherHotKeyPolicy.action(hotKeySuppressed: false, launcherVisible: true) == .hide)
        #expect(LauncherHotKeyPolicy.action(hotKeySuppressed: false, launcherVisible: false) == .present)
    }
}

@MainActor
struct AlphaFadeTests {
    @Test("Stopping a fade pins alpha and drops a late tick that would have finished at zero")
    func stopIgnoresTheOriginalTarget() throws {
        let fade = AlphaFade(alpha: 1)
        var writes: [CGFloat] = []
        var completed = false
        fade.animate(to: 0, duration: 10, onChange: { writes.append($0) }, completion: { completed = true })
        let run = try #require(fade.activeRun)
        #expect(fade.apply(0.5, run: run, onChange: { writes.append($0) }, completion: nil))
        #expect(fade.alpha == 0.5)

        fade.stop(at: 1)
        #expect(fade.alpha == 1)
        #expect(!fade.apply(1, run: run, onChange: { writes.append($0) }, completion: { completed = true }))
        #expect(fade.alpha == 1)
        #expect(!completed)
        #expect(!writes.contains(0))
    }
}
