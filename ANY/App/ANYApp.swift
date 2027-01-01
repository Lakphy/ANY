import SwiftUI

@main
enum ANYMain {
    static let launchSpan = RuntimeLog.Span()

    static func main() {
        if let mode = ScreenCaptureWorker.Mode(rawValue: CommandLine.arguments.dropFirst().first ?? "") {
            ScreenCaptureWorker.serve(mode)
        }
        RuntimeLog.record("app.launch", .started, span: launchSpan)
        ANYApp.main()
    }
}

struct ANYApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            if let coordinator = appDelegate.coordinator {
                MenuBarContent(coordinator: coordinator)
            }
        } label: {
            Label("ANY", image: "ANYCompass")
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    // Constructing the coordinator already loads API keys, before the launch callback runs.
    let coordinator = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil ? AppCoordinator() : nil

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let coordinator else { return }
        coordinator.start()
        RuntimeLog.record("app.launch.ready", span: ANYMain.launchSpan)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        coordinator?.declinesPermissionRestart() == true ? .terminateCancel : .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator?.stop()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let coordinator else { return }
        for url in urls {
            coordinator.handleURL(url)
        }
    }
}

private struct MenuBarContent: View {
    let coordinator: AppCoordinator

    var body: some View {
        Button("打开 ANY") {
            coordinator.performWhenReady(reason: "menubar") { coordinator.showLauncher() }
        }
        .keyboardShortcut(coordinator.settings.hotKey.keyboardShortcut)

        let contributedItems = coordinator.services.capabilities.menuBarItems
        if !contributedItems.isEmpty {
            Divider()
            ForEach(contributedItems) { entry in
                Button {
                    coordinator.performWhenReady(reason: "menubar") { entry.item.action(coordinator) }
                } label: {
                    if let symbol = entry.item.systemImage {
                        Label(entry.item.title, systemImage: symbol)
                    } else {
                        Text(entry.item.title)
                    }
                }
            }
        }

        Divider()

        Button("设置…") {
            coordinator.performWhenReady(reason: "menubar") { coordinator.openSettings() }
        }
        .keyboardShortcut(",")

        Divider()

        Button("退出 ANY") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}
