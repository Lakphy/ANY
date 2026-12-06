import AppKit
import IOKit.hidsystem
import Testing
@testable import ANY

@Suite(.serialized)
@MainActor
struct KeyboardCleaningTests {
    @Test("The filter consumes keys, modifiers and media controls and passes pointer events through")
    func filter() throws {
        let event = try #require(CGEvent(source: nil))
        for type: CGEventType in [.keyDown, .keyUp, .flagsChanged] {
            #expect(CleaningKeyboardTap.blocks(type, event: event))
            #expect(CleaningKeyboardTap.eventMask & (1 << type.rawValue) != 0)
        }
        for type: CGEventType in [.leftMouseDown, .leftMouseUp, .mouseMoved, .rightMouseDown, .scrollWheel] {
            #expect(!CleaningKeyboardTap.blocks(type, event: event))
            #expect(CleaningKeyboardTap.eventMask & (1 << type.rawValue) == 0)
        }
        for (subtype, blocked) in [(NX_SUBTYPE_AUX_CONTROL_BUTTONS, true), (NX_SUBTYPE_EJECT_KEY, true),
                                   (NX_SUBTYPE_AUX_MOUSE_BUTTONS, false)] {
            let media = try #require(NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, subtype: Int16(subtype), data1: 0, data2: 0)?.cgEvent)
            #expect(CleaningKeyboardTap.blocks(media.type, event: media) == blocked)
            #expect(CleaningKeyboardTap.eventMask & (1 << media.type.rawValue) != 0)
        }
    }

    @Test("Every screen has a clickable exit before input is blocked and until input is restored")
    func exitButton() async throws {
        let blocker = TestBlocker()
        let host = SpyExtensionHost()
        let session = KeyboardCleaningSession(blocker: blocker)
        defer { session.finish() }
        await session.start(using: host)
        await session.start(using: host)
        #expect(blocker.visibleAtEnable == NSScreen.screens.count)
        #expect(host.hideLauncherCount == 1 && host.suppressesLauncherHotKey)
        let panel = try #require(cleaningPanels.first)
        panel.orderOut(nil)
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        #expect(panel.isVisible && blocker.isEnabled)

        let view = try #require(panel.contentView as? KeyboardCleaningView)
        let button = view.releaseButton
        let center = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        func send(_ type: NSEvent.EventType, at point: CGPoint) throws {
            let click = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 0))
            panel.sendEvent(click)
        }
        button.performClick(nil)
        try send(.leftMouseDown, at: .zero)
        try send(.leftMouseUp, at: .zero)
        try send(.leftMouseDown, at: center)
        try send(.leftMouseUp, at: .zero)
        #expect(blocker.isEnabled && panel.isVisible)
        try send(.leftMouseDown, at: center)
        try send(.leftMouseUp, at: center)
        #expect(!blocker.isEnabled && !host.suppressesLauncherHotKey)
        #expect(blocker.visibleAtDisable == NSScreen.screens.count)
        #expect(cleaningPanels.isEmpty)
    }

    @Test("A higher window covering the exit releases the keyboard even when the overlay is partly visible")
    func coveredButton() async throws {
        let host = SpyExtensionHost()
        let blocker = TestBlocker()
        let session = KeyboardCleaningSession(blocker: blocker)
        defer { session.finish() }
        await session.start(using: host)
        let panel = try #require(cleaningPanels.first)
        let overlay = try #require(panel.contentView as? KeyboardCleaningView)
        let button = overlay.releaseButton
        let rect = panel.convertToScreen(button.convert(button.bounds, to: nil))
        let cover = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        cover.level = NSWindow.Level(rawValue: panel.level.rawValue + 1)
        cover.orderFrontRegardless()
        cover.display()
        CATransaction.flush()
        defer { cover.orderOut(nil) }
        #expect(blocker.isEnabled)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        try await Task.sleep(for: .milliseconds(1100))
        #expect(!blocker.isEnabled && !host.suppressesLauncherHotKey && cleaningPanels.isEmpty)
    }

    @Test("Failed startup, lost input interception and sleep all release the session for reuse")
    func interruptions() async {
        let host = SpyExtensionHost()
        let blocker = TestBlocker()
        let session = KeyboardCleaningSession(blocker: blocker)
        defer { session.finish() }

        blocker.fail = true
        await session.start(using: host)
        #expect(!blocker.isEnabled && !host.suppressesLauncherHotKey && cleaningPanels.isEmpty)
        #expect(host.toasts.count == 1)

        blocker.fail = false
        await session.start(using: host)
        blocker.isEnabled = false
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        #expect(!host.suppressesLauncherHotKey && cleaningPanels.isEmpty)
        #expect(host.toasts.count == 2)

        await session.start(using: host)
        #expect(blocker.isEnabled)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        #expect(!blocker.isEnabled && !host.suppressesLauncherHotKey && cleaningPanels.isEmpty)
    }
}

@MainActor private var cleaningPanels: [NSWindow] {
    NSApp.windows.filter { $0.isVisible && $0.contentView is KeyboardCleaningView }
}

@MainActor private final class TestBlocker: CleaningKeyboardBlocker {
    var isEnabled = false
    var fail = false
    var visibleAtEnable = 0
    var visibleAtDisable = 0

    func enable() throws {
        visibleAtEnable = cleaningPanels.count
        if fail { throw SystemControlError.unavailable("无法拦截键盘") }
        isEnabled = true
    }

    func disable() {
        visibleAtDisable = cleaningPanels.count
        isEnabled = false
    }
}
