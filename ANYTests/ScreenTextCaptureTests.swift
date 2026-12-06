import AppKit
import SwiftUI
import Testing
@testable import ANY

@MainActor
struct ScreenTextCaptureTests {
    @Test("Vision preserves recognized line breaks in the launcher query")
    func recognizesLinesInReadingOrder() async throws {
        let image = try render(["屏幕文字", "Hello ANY"])
        let text = try await ScreenTextCapture.query(in: image)
        #expect(text.replacingOccurrences(of: " ", with: "") == "屏幕文字\nHelloANY")
    }

    @Test("A blank region yields an empty query")
    func emptyRegion() async throws {
        let image = try render([])
        #expect(try await ScreenTextCapture.query(in: image).isEmpty)
    }

    @Test("A captured expression opens root search with the ordinary calculator result")
    func capturedExpression() async throws {
        let services = makeIsolatedServices()
        let host = SpyExtensionHost()
        let calculator = CalculatorExtension(storage: services.storage(for: "calculator"))
        calculator.activate(context: ExtensionContext(extensionID: "calculator", services: services, host: host))
        let usage = UsageStore(defaults: services.defaults)
        let engine = SearchEngine(capabilities: services.capabilities, commands: services.commands, usage: usage)
        let model = LauncherViewModel(root: engine, usage: usage)
        await model.open(.detail(DetailPage(title: "Detail", icon: .symbol("doc")) { EmptyView() }), animated: false)
        let text = try await ScreenTextCapture.query(in: render(["12 + 34"]))
        model.prepareForPresentation(rootQuery: text)

        let deadline = ContinuousClock.now + .seconds(3)
        while !model.current.hasLoaded && ContinuousClock.now < deadline {
            await Task.yield()
        }
        #expect(!model.canGoBack)
        #expect(model.query == text)
        #expect(model.items.first?.title == "46")
    }

    private func render(_ lines: [String]) throws -> CGImage {
        let size = NSSize(width: 600, height: 180)
        let image = NSImage(size: size, flipped: false) { bounds in
            NSColor.white.setFill()
            bounds.fill()
            for (index, line) in lines.enumerated() {
                (line as NSString).draw(
                    at: NSPoint(x: 20, y: 110 - index * 70),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 40), .foregroundColor: NSColor.black]
                )
            }
            return true
        }
        return try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
    }
}
