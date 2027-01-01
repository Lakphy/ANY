import Foundation
import os
import SwiftUI
@testable import ANY

/// Thread-safe in-memory `SecretStore` so tests never touch the user's macOS login Keychain.
nonisolated final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let values = OSAllocatedUnfairLock<[String: String]>(initialState: [:])

    func string(forAccount account: String) -> String? {
        values.withLock { $0[account] }
    }

    func set(_ value: String?, forAccount account: String) {
        values.withLock { dict in
            if let value, !value.isEmpty {
                dict[account] = value
            } else {
                dict.removeValue(forKey: account)
            }
        }
    }
}

/// Ephemeral UserDefaults suite isolated per test case.
@MainActor
func makeIsolatedDefaults() -> UserDefaults {
    let suite = "com.lakphy.any.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return defaults
}

@MainActor
func makeIsolatedServices() -> ServiceContainer {
    ServiceContainer(
        defaults: makeIsolatedDefaults(),
        secretStore: InMemorySecretStore(),
        supportDirectory: URL.temporaryDirectory.appending(path: "ANYTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    )
}

@MainActor
final class SpyExtensionHost: ExtensionHost {
    var showLauncherCount = 0
    var hideLauncherCount = 0
    var lastHideAnimated: Bool?
    var openedPages: [LauncherPage] = []
    var openedSources: [(source: any ListDataSource, selecting: String?)] = []
    var openedSettingsPageIDs: [String?] = []
    var invokedCommands: [(commandID: String, argument: String?)] = []
    var suppressesLauncherHotKey = false
    var toasts: [Toast] = []
    var permissionsGranted = true
    var confirmPermissionsCount = 0

    func showLauncher() {
        showLauncherCount += 1
    }

    func hideLauncher(animated: Bool) {
        lastHideAnimated = animated
        hideLauncherCount += 1
    }

    func open(_ page: LauncherPage) {
        openedPages.append(page)
    }

    func open(_ source: any ListDataSource, selecting itemID: String?) {
        openedSources.append((source, itemID))
    }

    func openSettings(pageID: String?) {
        openedSettingsPageIDs.append(pageID)
    }

    func invoke(commandID: String, argument: String?) {
        invokedCommands.append((commandID, argument))
    }

    func beginScreenSelection() -> Bool {
        guard !suppressesLauncherHotKey else { return false }
        suppressesLauncherHotKey = true
        return true
    }

    func endScreenSelection() {
        suppressesLauncherHotKey = false
    }

    func showToast(_ toast: Toast) {
        toasts.append(toast)
    }

    func confirmPermissions() async -> Bool {
        confirmPermissionsCount += 1
        return permissionsGranted
    }
}

@MainActor
final class MockExtension: ANYExtension {
    let manifest: ExtensionManifest
    var activateCount = 0
    var deactivateCount = 0
    var onActivate: ((ExtensionContext) -> Void)?

    init(
        id: String,
        title: String = "Mock",
        subtitle: String = "Test extension",
        isEnabledByDefault: Bool = true,
        canBeDisabled: Bool = true,
        onActivate: ((ExtensionContext) -> Void)? = nil
    ) {
        self.manifest = ExtensionManifest(
            id: id,
            title: title,
            subtitle: subtitle,
            icon: .symbol("puzzlepiece"),
            isEnabledByDefault: isEnabledByDefault,
            canBeDisabled: canBeDisabled
        )
        self.onActivate = onActivate
    }

    func activate(context: ExtensionContext) {
        activateCount += 1
        onActivate?(context)
    }

    func deactivate() {
        deactivateCount += 1
    }
}

@MainActor
final class StubSelectionSession: SelectionSession {
    var content: AnyView { AnyView(EmptyView()) }
    var actions: [ItemAction] { [] }
    func expandedPage() -> LauncherPage {
        .detail(DetailPage(title: "Test", icon: .symbol("doc")) { EmptyView() })
    }
}
