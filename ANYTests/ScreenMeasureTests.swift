import AppKit
import Carbon.HIToolbox
import Testing
@testable import ANY

@MainActor
struct ScreenMeasureTests {
    @Test("Offsets use the original screen point and a downward-positive Y axis")
    func globalCoordinates() {
        let origin = CGPoint(x: -301, y: 202)
        let result = ScreenMeasurement(from: origin, to: CGPoint(x: -1, y: -198))
        #expect(result.dx == 300)
        #expect(result.dy == 400)
        #expect(result.distance == 500)
        let upperLeft = ScreenMeasurement(from: .zero, to: CGPoint(x: -3, y: 4))
        #expect(upperLeft.dx == -3 && upperLeft.dy == -4 && upperLeft.distance == 5)
        #expect(ScreenMeasurement(from: origin, to: origin).distance == 0)
    }

    @Test("Menu and launcher use one overlay; each measurement takes a new origin and Escape releases the picker")
    func pointSelection() async throws {
        let services = makeIsolatedServices()
        let registry = ExtensionRegistry(services: services)
        let host = SpyExtensionHost()
        let ext = ScreenMeasureExtension()
        registry.register(ext)
        registry.register(ColorPickerExtension(waitForResignation: {}, sample: {
            Issue.record("The color picker started during screen measurement")
            return nil
        }))
        registry.activateEnabled(host: host)
        defer { registry.deactivateAll() }

        let menu = try #require(services.capabilities.menuBarItems.first { $0.item.title == ext.manifest.title })
        menu.item.action(host)
        let id = try #require(host.invokedCommands.first?.commandID)
        let command = try #require(services.capabilities.command(qualifiedID: id))
        let invocation = CommandInvocation(argument: nil, query: "", host: host)
        _ = await command.descriptor.run(invocation)
        _ = await command.descriptor.run(invocation)
        #expect(host.hideLauncherCount == 1 && host.lastHideAnimated == false)
        #expect(host.suppressesLauncherHotKey)
        let color = try #require(services.capabilities.command(qualifiedID: "color-picker/pick"))
        _ = await color.descriptor.run(invocation)
        #expect(host.hideLauncherCount == 1 && host.suppressesLauncherHotKey)
        let panels = NSApp.windows.filter { $0.isVisible && $0.contentView is ScreenMeasureView }
        #expect(panels.count == NSScreen.screens.count)
        let panel = try #require(panels.first)
        let view = try #require(panel.contentView as? ScreenMeasureView)
        let session = try #require(view.session)

        func send(_ type: NSEvent.EventType, at point: CGPoint, to panel: NSWindow) throws {
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0,
                clickCount: type == .leftMouseDown ? 1 : 0, pressure: 0))
            panel.sendEvent(event)
        }
        let firstOrigin = CGPoint(x: 80, y: 40)
        let firstEnd = CGPoint(x: 83, y: 44)
        try send(.leftMouseDown, at: firstOrigin, to: panel)
        #expect(session.pendingOrigin == panel.convertPoint(toScreen: firstOrigin))
        #expect(session.measurements.isEmpty)
        try send(.leftMouseDown, at: firstEnd, to: panel)
        #expect(session.pendingOrigin == nil)

        let preview = CGPoint(x: 78, y: 42)
        try send(.mouseMoved, at: preview, to: panel)
        #expect(session.pointer == panel.convertPoint(toScreen: preview))
        #expect(session.pendingOrigin == nil)
        #expect(session.measurements.count == 1)

        let secondOrigin = CGPoint(x: 74, y: 32)
        try send(.leftMouseDown, at: secondOrigin, to: panel)
        let endPanel = panels.first { $0 !== panel } ?? panel
        try send(.mouseMoved, at: preview, to: endPanel)
        #expect(session.pendingOrigin == panel.convertPoint(toScreen: secondOrigin))
        #expect(session.pointer == endPanel.convertPoint(toScreen: preview))
        #expect(session.measurements.count == 1)
        for overlay in panels { overlay.display() }

        try send(.leftMouseDown, at: preview, to: endPanel)
        #expect(session.pendingOrigin == nil)
        #expect(session.measurements.map(\.origin) == [firstOrigin, secondOrigin].map { panel.convertPoint(toScreen: $0) })
        #expect(session.measurements.map(\.end) == [panel.convertPoint(toScreen: firstEnd), endPanel.convertPoint(toScreen: preview)])
        for overlay in panels { overlay.display() }

        let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: UInt16(kVK_Escape)))
        panel.sendEvent(escape)
        #expect(panels.allSatisfy { !$0.isVisible })
        #expect(!host.suppressesLauncherHotKey)

        _ = await command.descriptor.run(invocation)
        let fresh = try #require(NSApp.windows.first { $0.isVisible && $0.contentView is ScreenMeasureView })
        let freshSession = try #require((fresh.contentView as? ScreenMeasureView)?.session)
        #expect(freshSession.measurements.isEmpty && freshSession.pendingOrigin == nil)
        registry.setEnabled(false, for: ext.manifest.id)
        #expect(!fresh.isVisible && !host.suppressesLauncherHotKey)
    }
}
