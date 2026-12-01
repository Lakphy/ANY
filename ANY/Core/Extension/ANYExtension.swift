import SwiftUI

/// Static description of a built-in extension, shown in Settings and used for namespacing.
struct ExtensionManifest {
    let id: String
    let title: String
    let subtitle: String
    let icon: ItemIcon
    var isEnabledByDefault = true
    var canBeDisabled = true
}

/// A first-party feature module. Every capability in ANY (apps, calculator, clipboard, translate, ...)
/// is an extension registered in `ExtensionRegistry`. During `activate(context:)`, extensions register
/// the specific capabilities they provide (commands, search providers, instant answers, fallbacks,
/// root sections, selection tools, menu bar items, URL routes) into `context.capabilities`.
protocol ANYExtension: AnyObject {
    var manifest: ExtensionManifest { get }

    /// Called when the extension is enabled (at launch or when toggled on in Settings).
    func activate(context: ExtensionContext)
    /// Called when the extension is disabled or the app terminates.
    /// Registered capabilities are automatically cleaned up by `ExtensionRegistry`.
    func deactivate()
    /// Called right before the launcher panel becomes visible.
    func launcherWillAppear()

    /// Extension-specific `Section`s for its page in Settings, shown below the enable switch
    /// and the framework-managed Commands section. Return nil when there's nothing extra to configure.
    func makeSettingsView(context: SettingsContext) -> AnyView?
}

extension ANYExtension {
    var storage: ExtensionStorage { ExtensionStorage(extensionID: manifest.id) }

    func activate(context: ExtensionContext) {}
    func deactivate() {}
    func launcherWillAppear() {}
    func makeSettingsView(context: SettingsContext) -> AnyView? { nil }
}

nonisolated struct SearchQuery: Equatable, Sendable {
    let raw: String

    var text: String { raw.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isEmpty: Bool { text.isEmpty }
}
