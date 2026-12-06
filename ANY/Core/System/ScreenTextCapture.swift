import AppKit
import ScreenCaptureKit
import ImageIO
import UniformTypeIdentifiers

enum ScreenTextCapture {
    /// A nil result means the user cancelled the selection.
    static func selectImage() async throws -> CGImage? {
        guard let rect = await ScreenRegionPicker().select() else { return nil }
        let config = SCScreenshotConfiguration()
        config.showsCursor = false
        config.dynamicRange = .sdr
        let screenshot: SCScreenshotOutput
        do {
            screenshot = try await SCScreenshotManager.captureScreenshot(rect: rect, configuration: config)
        } catch let error as SCStreamError where error.code == .userDeclined {
            throw CaptureError.permission
        }
        guard let image = screenshot.sdrImage else { throw CaptureError.missingImage }
        return image
    }

    static func query(in image: CGImage) async throws -> String {
        let lines = try await Task.detached(priority: .userInitiated) {
            try ImageVision.recognizeLines(in: image)
        }.value
        // The launcher's search field is single-line.
        return lines.split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    enum CaptureError: LocalizedError {
        case permission
        case missingImage

        var errorDescription: String? {
            switch self {
            case .permission: "请在 ANY 的权限设置中配置「屏幕录制」。"
            case .missingImage: "无法截取所选区域。"
            }
        }
    }
}

/// Run the system permission check and region picker in a fresh instance of our signed executable.
/// Only the picker runs AppKit. Neither worker starts the launcher, clipboard history or hotkeys.
enum ScreenCaptureWorker {
    enum Mode: String, Sendable {
        case access = "--any-screen-access"
        case select = "--any-select-screen"
    }

    private enum Status: Int32 {
        case success = 0, denied = 1, failed = 2, cancelled = 3
    }

    static func serve(_ mode: Mode) -> Never {
        let parent = getppid()
        guard let ownURL = Bundle.main.executableURL,
              let parentURL = NSRunningApplication(processIdentifier: parent)?.executableURL,
              parentURL.resolvingSymlinksInPath() == ownURL.resolvingSymlinksInPath() else {
            exit(Status.failed.rawValue)
        }
        guard CGPreflightScreenCaptureAccess() else { exit(Status.denied.rawValue) }
        if mode == .access { exit(Status.success.rawValue) }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let parentExit = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .main)
        parentExit.setEventHandler { exit(Status.cancelled.rawValue) }
        parentExit.resume()
        Task {
            do {
                guard let image = try await ScreenTextCapture.selectImage() else { exit(Status.cancelled.rawValue) }
                let png = NSMutableData()
                guard let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)
                else { exit(Status.failed.rawValue) }
                CGImageDestinationAddImage(destination, image, nil)
                guard CGImageDestinationFinalize(destination) else { exit(Status.failed.rawValue) }
                try FileHandle.standardOutput.write(contentsOf: png as Data)
                exit(Status.success.rawValue)
            } catch ScreenTextCapture.CaptureError.permission {
                exit(Status.denied.rawValue)
            } catch {
                exit(Status.failed.rawValue)
            }
        }
        withExtendedLifetime(parentExit) { app.run() }
        exit(Status.cancelled.rawValue)
    }

    static func hasAccess() async throws -> Bool {
        let (status, _) = try await run(.access)
        switch status {
        case .success: return true
        case .denied: return false
        default: throw ScreenTextCapture.CaptureError.missingImage
        }
    }

    static func selectImage() async throws -> CGImage? {
        let (status, png) = try await run(.select)
        switch status {
        case .denied: throw ScreenTextCapture.CaptureError.permission
        case .cancelled: return nil
        case .failed: throw ScreenTextCapture.CaptureError.missingImage
        case .success:
            guard let source = CGImageSourceCreateWithData(png as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw ScreenTextCapture.CaptureError.missingImage
            }
            return image
        }
    }

    @concurrent private static func run(_ mode: Mode) async throws -> (Status, Data) {
        guard let executable = Bundle.main.executableURL else { throw CocoaError(.executableNotLoadable) }
        let process = Process()
        process.executableURL = executable
        process.arguments = [mode.rawValue]
        let pipe = Pipe()
        process.standardOutput = pipe
        let span = RuntimeLog.Span()
        do { try process.run() }
        catch {
            RuntimeLog.record("capture.worker.launch", .failed, component: mode.rawValue, error: error)
            throw error
        }
        // Drain the pipe before waiting: a Retina screenshot can exceed its buffer.
        let data = try pipe.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationReason == .exit, let status = Status(rawValue: process.terminationStatus)
        else {
            RuntimeLog.record("capture.worker.exit", .failed, component: mode.rawValue, span: span,
                              code: Int(process.terminationStatus), metrics: ["reason": process.terminationReason.rawValue])
            throw ScreenTextCapture.CaptureError.missingImage
        }
        let outcome: RuntimeLog.Outcome = switch status {
        case .success: .ok
        case .cancelled: .cancelled
        case .denied, .failed: .failed
        }
        RuntimeLog.record("capture.worker.exit", outcome, component: mode.rawValue, span: span, code: Int(status.rawValue))
        return (status, data)
    }
}

/// Transparent panels receive the drag over other apps, including full-screen Spaces.
/// The selection uses global AppKit points until the final conversion to display coordinates.
private final class ScreenRegionPicker {
    private var panels: [ScreenSelectionPanel] = []
    private var start: CGPoint?
    private var continuation: CheckedContinuation<CGRect?, Never>?
    private var displayObserver: NSObjectProtocol?
    private var primaryTop: CGFloat = 0

    func select() async -> CGRect? {
        let screens = NSScreen.screens
        guard let primary = screens.first else { return nil }
        primaryTop = primary.frame.maxY
        defer {
            if let displayObserver { NotificationCenter.default.removeObserver(displayObserver) }
            panels.forEach { $0.orderOut(nil) }
        }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            for screen in screens {
                let view = SelectionView()
                view.picker = self
                let panel = ScreenSelectionPanel(screen: screen, overlay: view)
                panels.append(panel)
                panel.orderFrontRegardless()
                panel.makeFirstResponder(view)
            }
            (panels.first { $0.frame.contains(NSEvent.mouseLocation) } ?? panels.first)?.makeKey()
            displayObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.finish(nil) }
            }
        }
    }

    fileprivate func begin(at point: CGPoint) {
        start = point
    }

    fileprivate func drag(to point: CGPoint, finished: Bool) {
        guard let start else { return }
        let selection = CGRect(x: min(start.x, point.x), y: min(start.y, point.y),
                               width: abs(point.x - start.x), height: abs(point.y - start.y))
        if finished {
            let rect = CGRect(x: selection.minX, y: primaryTop - selection.maxY,
                              width: selection.width, height: selection.height)
            finish(rect.width >= 1 && rect.height >= 1 ? rect : nil)
        } else {
            for panel in panels {
                (panel.contentView as? SelectionView)?.selection = panel.convertFromScreen(selection)
            }
        }
    }

    fileprivate func finish(_ rect: CGRect?) {
        continuation?.resume(returning: rect)
        continuation = nil
    }
}

private final class SelectionView: NSView {
    weak var picker: ScreenRegionPicker?
    var selection: CGRect = .zero { didSet { needsDisplay = true } }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.2).setFill()
        bounds.fill(using: .copy)
        if !selection.isEmpty {
            NSColor.clear.setFill()
            selection.fill(using: .copy)
            NSColor.white.setStroke()
            NSBezierPath(rect: selection.insetBy(dx: -0.5, dy: -0.5)).stroke()
        }
    }

    override func mouseDown(with event: NSEvent) {
        if let point = window?.convertPoint(toScreen: event.locationInWindow) { picker?.begin(at: point) }
    }

    override func mouseDragged(with event: NSEvent) {
        if let point = window?.convertPoint(toScreen: event.locationInWindow) { picker?.drag(to: point, finished: false) }
    }

    override func mouseUp(with event: NSEvent) {
        if let point = window?.convertPoint(toScreen: event.locationInWindow) { picker?.drag(to: point, finished: true) }
    }

    override func cancelOperation(_ sender: Any?) { picker?.finish(nil) }
    override func keyDown(with event: NSEvent) { interpretKeyEvents([event]) }
}
