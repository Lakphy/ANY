import Carbon.HIToolbox
import Foundation
import ServiceManagement
import SwiftUI
import Testing
@testable import ANY

@MainActor
private final class StreamingListDataSource: ListDataSource {
    let title = "Stream"
    let icon = ItemIcon.symbol("list.bullet")
    let searchPlaceholder = "Search…"

    var snapshots: [ListSnapshot] = []
    var emissionDelay: Duration = .zero
    var initialSelectionID: String?
    var initialQuery: String = ""

    func sectionStream(for query: SearchQuery) -> AsyncStream<ListSnapshot> {
        let emissions = snapshots
        let delay = emissionDelay
        return AsyncStream { continuation in
            let task = Task {
                for (index, snapshot) in emissions.enumerated() {
                    if index > 0 && delay > .zero {
                        try? await Task.sleep(for: delay)
                    }
                    guard !Task.isCancelled else { break }
                    continuation.yield(snapshot)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

@MainActor
private final class MockGridDataSource: GridDataSource {
    let title = "Emoji"
    let icon = ItemIcon.symbol("face.smiling")
    let searchPlaceholder = "搜索表情…"
    let columns = 3

    let items: [ResultItem]

    init(count: Int) {
        self.items = (0..<count).map { index in
            ResultItem(id: "cell-\(index)", title: "Cell \(index)", icon: .emoji("✨"), actions: [])
        }
    }

    func sections(for query: SearchQuery) async -> [ResultSection] {
        [ResultSection(id: "grid", title: nil, items: items)]
    }
}

@MainActor
private final class SectionedGridDataSource: GridDataSource {
    let title = "Emoji"
    let icon = ItemIcon.symbol("face.smiling")
    let searchPlaceholder = "搜索表情…"
    let columns: Int
    let sections: [ResultSection]

    init(columns: Int, sections: [ResultSection]) {
        self.columns = columns
        self.sections = sections
    }

    func sections(for query: SearchQuery) async -> [ResultSection] { sections }
}

@MainActor
private final class MockFormDataSource: FormDataSource {
    let title = "新建笔记"
    let icon = ItemIcon.symbol("square.and.pencil")
    let submitTitle = "保存"
    var submitCount = 0

    func makeContent() -> AnyView {
        AnyView(EmptyView())
    }

    func submit(context: ActionContext) async -> ActionOutcome {
        submitCount += 1
        return .pop
    }
}

@MainActor
struct LauncherNavigationTests {
    @Test("A handed-off selection may arrive late, but never overrides a subsequent manual choice")
    func selectionHandoffToStreamingPage() async throws {
        let model = LauncherViewModel(root: StreamingListDataSource(), usage: UsageStore(defaults: makeIsolatedDefaults()))
        for move in [false, true] {
            let source = StreamingListDataSource()
            source.initialSelectionID = "chosen"
            source.initialQuery = "query"
            source.emissionDelay = .milliseconds(50)
            func snapshot(_ ids: [String], loading: Bool) -> ListSnapshot {
                let items = ids.map { ResultItem(id: $0, title: $0, icon: .symbol("doc"), actions: []) }
                return ListSnapshot(sections: [ResultSection(id: "results", items: items)], isLoading: loading)
            }
            source.snapshots = [
                snapshot(["first", "other"], loading: true),
                snapshot(["first", "other", "chosen"], loading: true),
                snapshot(["other", "chosen", "first"], loading: false),
            ]
            await model.open(.list(source), animated: false)
            let deadline = ContinuousClock.now + .seconds(2)
            while !model.current.hasLoaded && ContinuousClock.now < deadline { await Task.yield() }
            if move { model.select("other") }
            while model.isLoading && ContinuousClock.now < deadline { await Task.yield() }
            #expect(model.current.selectedID == (move ? "other" : "chosen"))
        }
    }

    @Test("Pasting and editing a multiline translation preserves the query's paragraph breaks")
    func multilineTranslationQuery() async throws {
        let services = makeIsolatedServices()
        let root = StreamingListDataSource()
        var submitted: String?
        let action = ItemAction("Translate") { context in
            submitted = context.query
            return .keepOpen
        }
        let item = ResultItem(id: "translate", title: "Translate", icon: .symbol("translate"), actions: [action])
        root.snapshots = [ListSnapshot(sections: [ResultSection(id: "results", title: nil, items: [item])], isLoading: false)]
        let model = LauncherViewModel(root: root, usage: UsageStore(defaults: services.defaults))
        let host = SpyExtensionHost()
        model.host = host
        let controller = LauncherWindowController(model: model, registry: ExtensionRegistry(services: services),
                                                  settings: AppSettings(defaults: services.defaults), onCaptureText: {})
        controller.show(rootQuery: "tr replace")
        defer { controller.hide(animated: false) }
        let panel = try #require(NSApp.windows.compactMap { $0 as? LauncherPanel }.first { $0.isVisible })
        func updateLayout() async throws {
            try await Task.sleep(for: .milliseconds(60))
            panel.contentView?.layoutSubtreeIfNeeded()
        }
        func pressReturn(_ modifiers: NSEvent.ModifierFlags) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: UInt16(kVK_Return)))
            NSApp.sendEvent(event)
        }
        try await updateLayout()
        let editor = try #require(panel.firstResponder as? LauncherSearchTextView)
        let scroll = try #require(editor.enclosingScrollView)
        let compactHeight = scroll.bounds.height
        #expect(editor.bounds.width >= scroll.contentSize.width)
        let text = "📌 Rules\r\n\r\n1. Respect\n2. Share"
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString(text, forType: .string)
        editor.setSelectedRange(NSRange(location: 3, length: 7))
        #expect(editor.readSelection(from: pasteboard))
        try await updateLayout()
        #expect(model.query == "tr " + text)
        #expect(scroll.bounds.height > compactHeight)
        #expect(editor.textContainer?.widthTracksTextView == true)
        try pressReturn(.shift)
        editor.insertText("!", replacementRange: editor.selectedRange())
        #expect(model.query == "tr " + text + "\n!")
        #expect(submitted == nil)

        let longText = String(repeating: "A long paragraph with several words. ", count: 60) + "\nEnd."
        editor.selectAll(nil)
        editor.insertText(longText, replacementRange: editor.selectedRange())
        try await updateLayout()
        #expect(scroll.bounds.height <= compactHeight * 4 + 1)
        #expect(editor.bounds.height > scroll.contentSize.height)
        #expect(editor.bounds.width <= scroll.contentSize.width + 1)
        #expect(editor.visibleRect.maxY >= editor.bounds.maxY - 1)
        let row = try #require(model.selectedRowFrame)
        let inputFrame = scroll.convert(scroll.bounds, to: panel.contentView)
        #expect(inputFrame.maxY <= row.minY)
        try pressReturn([])
        try await updateLayout()
        #expect(submitted == longText)
        #expect(model.query == longText)
        editor.selectAll(nil)
        editor.insertText("short", replacementRange: editor.selectedRange())
        try await updateLayout()
        #expect(scroll.bounds.height == compactHeight)
        try pressReturn(.shift)
        try await updateLayout()
        #expect(model.query == "short\n")
        #expect(scroll.bounds.height > compactHeight)

        editor.selectAll(nil)
        editor.deleteBackward(nil)
        try await updateLayout()
        #expect(model.query.isEmpty)
        #expect(editor.bounds.width >= scroll.contentSize.width)
        #expect(scroll.bounds.height == compactHeight)
        let singleLine = String(repeating: "Long text ", count: 30)
        editor.insertText(singleLine, replacementRange: editor.selectedRange())
        try await updateLayout()
        #expect(scroll.bounds.height == compactHeight)
        #expect(editor.bounds.width > scroll.contentSize.width)
        #expect(editor.visibleRect.minX > 0)
    }

    @Test("Grid page vertical navigation steps by column count and horizontal navigation steps by one")
    func gridTwoDimensionalNavigation() async {
        let usage = UsageStore(defaults: makeIsolatedDefaults())
        let root = StreamingListDataSource()
        let model = LauncherViewModel(root: root, usage: usage)
        let grid = MockGridDataSource(count: 7)

        await model.open(.grid(grid), animated: false)
        #expect(model.current.selectedID == "cell-0")

        model.moveSelection(by: 1)
        #expect(model.current.selectedID == "cell-1")

        model.moveSelectionVertically(by: 1)
        #expect(model.current.selectedID == "cell-4")

        model.moveSelectionVertically(by: -1)
        #expect(model.current.selectedID == "cell-1")
    }

    @Test("Grid up and down follow the visual column when a section is not a full row")
    func gridVerticalMoveFollowsVisualRows() async {
        let usage = UsageStore(defaults: makeIsolatedDefaults())
        let root = StreamingListDataSource()
        let model = LauncherViewModel(root: root, usage: usage)

        func item(_ id: String) -> ResultItem {
            ResultItem(id: id, title: id, icon: .emoji("😀"), actions: [])
        }
        let matches = (0..<16).map { item("m\($0)") }
        for pinCount in 1...7 {
            let pinned = (0..<pinCount).map { item("p\($0)") }
            let grid = SectionedGridDataSource(columns: 8, sections: [
                ResultSection(id: "pinned", title: "已固定", items: pinned),
                ResultSection(id: "matches", title: nil, items: matches),
            ])
            await model.open(.grid(grid), animated: false)
            for column in 0..<pinCount {
                model.select("p\(column)")
                model.moveSelectionVertically(by: 1)
                #expect(model.current.selectedID == "m\(column)")
                model.moveSelectionVertically(by: -1)
                #expect(model.current.selectedID == "p\(column)")
            }
        }

        let widePins = (0..<10).map { item("p\($0)") }
        let wide = SectionedGridDataSource(columns: 8, sections: [
            ResultSection(id: "pinned", title: "已固定", items: widePins),
            ResultSection(id: "matches", title: nil, items: matches),
        ])
        await model.open(.grid(wide), animated: false)
        model.moveSelectionVertically(by: 1)
        #expect(model.current.selectedID == "p8")
        model.select("p2")
        model.moveSelectionVertically(by: 1)
        #expect(model.current.selectedID == "p9")
        model.select("p8")
        model.moveSelectionVertically(by: 1)
        #expect(model.current.selectedID == "m0")
        model.select("m7")
        model.moveSelectionVertically(by: -1)
        #expect(model.current.selectedID == "p9")
    }

    @Test("Action shortcuts stay consistent: index 1 is always secondary on lists, index 0 is secondary on forms")
    func actionShortcutContract() {
        let copyAction = ItemAction.copy("hello") // has explicit ⇧⌘C shortcut
        #expect(LauncherViewModel.shortcut(for: copyAction, at: 0, isFormPage: false) == .primary)
        #expect(LauncherViewModel.shortcut(for: copyAction, at: 1, isFormPage: false) == .secondary)
        #expect(LauncherViewModel.shortcut(for: copyAction, at: 2, isFormPage: false) == copyAction.shortcut)

        let submitAction = ItemAction("保存", shortcut: .secondary) { _ in .pop }
        #expect(LauncherViewModel.shortcut(for: submitAction, at: 0, isFormPage: true) == .secondary)
    }

    @Test("Form page exposes submit as primary action and pops on submit")
    func formPageSubmitFlow() async {
        let usage = UsageStore(defaults: makeIsolatedDefaults())
        let root = StreamingListDataSource()
        let host = SpyExtensionHost()
        let model = LauncherViewModel(root: root, usage: usage)
        model.host = host

        let form = MockFormDataSource()
        await model.open(.form(form), animated: false)
        #expect(model.isFormPage)
        #expect(model.canGoBack)
        #expect(model.currentActions.first?.title == "保存")

        model.performPrimary()
        try? await Task.sleep(for: .milliseconds(30))

        #expect(form.submitCount == 1)
        #expect(!model.canGoBack)
    }

    @Test("Streaming updates keep the user's manual selection instead of jumping back to row 0")
    func streamingPreservesManualSelection() async {
        let usage = UsageStore(defaults: makeIsolatedDefaults())
        let root = StreamingListDataSource()
        root.emissionDelay = .milliseconds(50)
        let rowA = ResultItem(id: "a", title: "A", icon: .symbol("a.circle"), actions: [])
        let rowB = ResultItem(id: "b", title: "B", icon: .symbol("b.circle"), actions: [])
        let rowNew = ResultItem(id: "new", title: "New Top", icon: .symbol("sparkles"), actions: [])

        root.snapshots = [
            ListSnapshot(sections: [ResultSection(id: "r", title: nil, items: [rowA, rowB])], isLoading: true),
            ListSnapshot(sections: [ResultSection(id: "r", title: nil, items: [rowNew, rowA, rowB])], isLoading: false),
        ]

        let model = LauncherViewModel(root: root, usage: usage)
        model.prepareForPresentation(resetToRoot: true)

        // Wait for first emission, then manually select row B before second emission arrives.
        try? await Task.sleep(for: .milliseconds(15))
        #expect(model.current.selectedID == "a")
        model.moveSelection(by: 1)
        #expect(model.current.selectedID == "b")

        // Wait for second streaming emission.
        try? await Task.sleep(for: .milliseconds(80))
        #expect(model.isLoading == false)
        #expect(model.items.map(\.id) == ["new", "a", "b"])
        #expect(model.current.selectedID == "b")
    }

    @Test("Destructive actions require confirmation before executing and Pop-to-Root preserves state when requested")
    func confirmationAndPopToRoot() async {
        let usage = UsageStore(defaults: makeIsolatedDefaults())
        let root = StreamingListDataSource()
        let host = SpyExtensionHost()
        let model = LauncherViewModel(root: root, usage: usage)
        model.host = host

        var ran = false
        let destructive = ItemAction(
            "清空",
            style: .destructive,
            confirmation: .init(title: "确认清空？", message: nil, confirmTitle: "清空")
        ) { _ in
            ran = true
            return .dismiss
        }

        model.perform(destructive)
        #expect(model.pendingConfirmation != nil)
        #expect(!ran)

        model.cancelPending()
        #expect(model.pendingConfirmation == nil)
        #expect(!ran)

        model.perform(destructive)
        model.confirmPending()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(ran)
        #expect(host.hideLauncherCount == 1)

        // Pop-to-Root preservation vs reset
        await model.open(.detail(DetailPage(title: "Detail", icon: .symbol("doc")) { EmptyView() }), animated: false)
        #expect(model.canGoBack)
        model.prepareForPresentation(resetToRoot: false)
        #expect(model.canGoBack)
        model.prepareForPresentation(resetToRoot: true)
        #expect(!model.canGoBack)
    }
}

@MainActor
private final class FakeLaunchAtLoginService: LaunchAtLoginService {
    var status: SMAppService.Status = .notRegistered
    var registerResult: SMAppService.Status = .enabled
    var nextError: Error?
    private(set) var registerCount = 0
    private(set) var unregisterCount = 0
    private(set) var openSettingsCount = 0

    func register() throws {
        registerCount += 1
        if let nextError { throw nextError }
        status = registerResult
    }

    func unregister() throws {
        unregisterCount += 1
        if let nextError { throw nextError }
        status = .notRegistered
    }

    func openSystemSettings() {
        openSettingsCount += 1
    }
}

@MainActor
struct LaunchAtLoginSettingsTests {
    @Test("Toggling launch at login registers, unregisters, and reflects external System Settings changes")
    func toggleAndRefresh() {
        let service = FakeLaunchAtLoginService()
        let settings = AppSettings(defaults: makeIsolatedDefaults(), loginService: service)
        #expect(!settings.launchAtLogin)

        settings.setLaunchAtLogin(true)
        #expect(service.registerCount == 1)
        #expect(settings.launchAtLogin)
        #expect(!settings.launchAtLoginRequiresApproval)
        #expect(settings.launchAtLoginError == nil)

        settings.setLaunchAtLogin(false)
        #expect(service.unregisterCount == 1)
        #expect(!settings.launchAtLogin)

        // Reflect changes toggled directly in System Settings.
        service.status = .enabled
        settings.refreshLaunchAtLogin()
        #expect(settings.launchAtLogin)
    }

    @Test("When macOS requires approval, settings opens Login Items and clears once approved")
    func requiresApprovalOpensSystemSettings() {
        let service = FakeLaunchAtLoginService()
        service.registerResult = .requiresApproval
        let settings = AppSettings(defaults: makeIsolatedDefaults(), loginService: service)

        settings.setLaunchAtLogin(true)
        #expect(!settings.launchAtLogin)
        #expect(settings.launchAtLoginRequiresApproval)
        #expect(service.openSettingsCount == 1)

        service.status = .enabled
        settings.refreshLaunchAtLogin()
        #expect(settings.launchAtLogin)
        #expect(!settings.launchAtLoginRequiresApproval)
    }

    @Test("Registration errors surface a message instead of silently snapping back")
    func registrationErrorIsReported() {
        let service = FakeLaunchAtLoginService()
        service.nextError = NSError(domain: "LaunchAtLoginTest", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "注册登录项失败",
        ])
        let settings = AppSettings(defaults: makeIsolatedDefaults(), loginService: service)

        settings.setLaunchAtLogin(true)
        #expect(!settings.launchAtLogin)
        #expect(settings.launchAtLoginError == "注册登录项失败")

        service.nextError = nil
        settings.setLaunchAtLogin(true)
        #expect(settings.launchAtLogin)
        #expect(settings.launchAtLoginError == nil)
    }
}
