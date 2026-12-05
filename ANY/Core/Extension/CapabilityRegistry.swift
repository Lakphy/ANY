import Foundation
import Observation

/// Central registry of all capabilities contributed by active extensions.
/// Every registration is tagged with its owning `extensionID` so disabling an extension
/// cleanly tears down all of its commands, search providers, widgets, tools, and routes.
@Observable
final class CapabilityRegistry {
    struct RegisteredCommand: Identifiable {
        let extensionID: String
        let qualifiedID: String
        let descriptor: CommandDescriptor
        var id: String { qualifiedID }
    }

    struct RegisteredSearchProvider: Identifiable {
        let extensionID: String
        let qualifiedID: String
        let provider: SearchProvider
        var id: String { qualifiedID }
    }

    struct RegisteredInstantProvider: Identifiable {
        let extensionID: String
        let qualifiedID: String
        let provider: InstantAnswerProvider
        var id: String { qualifiedID }
    }

    struct RegisteredFallbackProvider: Identifiable {
        let extensionID: String
        let qualifiedID: String
        let provider: FallbackProvider
        var id: String { qualifiedID }
    }

    struct RegisteredRootSectionProvider: Identifiable {
        let extensionID: String
        let qualifiedID: String
        let provider: RootSectionProvider
        var id: String { qualifiedID }
    }

    struct RegisteredSelectionTool: Identifiable {
        let extensionID: String
        let qualifiedID: String
        let tool: SelectionTool
        var id: String { qualifiedID }
    }

    struct RegisteredURLRoute: Identifiable {
        let extensionID: String
        let qualifiedID: String
        let handler: URLRouteHandler
        var id: String { qualifiedID }
    }

    struct RegisteredMenuBarItem: Identifiable {
        let extensionID: String
        let qualifiedID: String
        let item: MenuBarContribution
        var id: String { qualifiedID }
    }

    private(set) var commands: [RegisteredCommand] = []
    private(set) var searchProviders: [RegisteredSearchProvider] = []
    private(set) var instantProviders: [RegisteredInstantProvider] = []
    private(set) var fallbackProviders: [RegisteredFallbackProvider] = []
    private(set) var rootSectionProviders: [RegisteredRootSectionProvider] = []
    private(set) var selectionTools: [RegisteredSelectionTool] = []
    private(set) var urlRoutes: [RegisteredURLRoute] = []
    private(set) var menuBarItems: [RegisteredMenuBarItem] = []

    // MARK: - Registration

    func register(command: CommandDescriptor, for extensionID: String) {
        let qualifiedID = "\(extensionID)/\(command.id)"
        commands.removeAll { $0.qualifiedID == qualifiedID }
        commands.append(RegisteredCommand(extensionID: extensionID, qualifiedID: qualifiedID, descriptor: command))
    }

    func register(searchProvider: SearchProvider, for extensionID: String) {
        let qualifiedID = "\(extensionID)/\(searchProvider.id)"
        searchProviders.removeAll { $0.qualifiedID == qualifiedID }
        searchProviders.append(RegisteredSearchProvider(extensionID: extensionID, qualifiedID: qualifiedID, provider: searchProvider))
    }

    func register(instantProvider: InstantAnswerProvider, for extensionID: String) {
        let qualifiedID = "\(extensionID)/\(instantProvider.id)"
        instantProviders.removeAll { $0.qualifiedID == qualifiedID }
        instantProviders.append(RegisteredInstantProvider(extensionID: extensionID, qualifiedID: qualifiedID, provider: instantProvider))
    }

    func register(fallbackProvider: FallbackProvider, for extensionID: String) {
        let qualifiedID = "\(extensionID)/\(fallbackProvider.id)"
        fallbackProviders.removeAll { $0.qualifiedID == qualifiedID }
        fallbackProviders.append(RegisteredFallbackProvider(extensionID: extensionID, qualifiedID: qualifiedID, provider: fallbackProvider))
    }

    func register(rootSectionProvider: RootSectionProvider, for extensionID: String) {
        let qualifiedID = "\(extensionID)/\(rootSectionProvider.id)"
        rootSectionProviders.removeAll { $0.qualifiedID == qualifiedID }
        rootSectionProviders.append(RegisteredRootSectionProvider(extensionID: extensionID, qualifiedID: qualifiedID, provider: rootSectionProvider))
        rootSectionProviders.sort { $0.provider.priority > $1.provider.priority }
    }

    func register(selectionTool: SelectionTool, for extensionID: String) {
        let qualifiedID = "\(extensionID)/\(selectionTool.id)"
        selectionTools.removeAll { $0.qualifiedID == qualifiedID }
        selectionTools.append(RegisteredSelectionTool(extensionID: extensionID, qualifiedID: qualifiedID, tool: selectionTool))
    }

    func register(urlRoute: URLRouteHandler, for extensionID: String) {
        let qualifiedID = "\(extensionID)/\(urlRoute.id)"
        urlRoutes.removeAll { $0.qualifiedID == qualifiedID }
        urlRoutes.append(RegisteredURLRoute(extensionID: extensionID, qualifiedID: qualifiedID, handler: urlRoute))
    }

    func register(menuBarItem: MenuBarContribution, for extensionID: String) {
        let qualifiedID = "\(extensionID)/\(menuBarItem.id)"
        menuBarItems.removeAll { $0.qualifiedID == qualifiedID }
        menuBarItems.append(RegisteredMenuBarItem(extensionID: extensionID, qualifiedID: qualifiedID, item: menuBarItem))
        menuBarItems.sort { $0.item.order < $1.item.order }
    }

    func unregisterAll(for extensionID: String) {
        commands.removeAll { $0.extensionID == extensionID }
        searchProviders.removeAll { $0.extensionID == extensionID }
        instantProviders.removeAll { $0.extensionID == extensionID }
        fallbackProviders.removeAll { $0.extensionID == extensionID }
        rootSectionProviders.removeAll { $0.extensionID == extensionID }
        selectionTools.removeAll { $0.extensionID == extensionID }
        urlRoutes.removeAll { $0.extensionID == extensionID }
        menuBarItems.removeAll { $0.extensionID == extensionID }
    }

    // MARK: - Queries

    func commands(for extensionID: String) -> [RegisteredCommand] {
        commands.filter { $0.extensionID == extensionID }
    }

    func command(qualifiedID: String) -> RegisteredCommand? {
        commands.first { $0.qualifiedID == qualifiedID }
    }

    func matchingSelectionTools(for selection: TextSelection) async -> [SelectionTool.Match] {
        var matches: [SelectionTool.Match] = []
        for registered in selectionTools {
            guard !Task.isCancelled else { return [] }
            if let match = await registered.tool.match(registered.qualifiedID, selection) {
                matches.append(match)
            }
        }
        return matches.sorted { $0.score > $1.score }
    }

    /// Routes `any://commands/<extID>/<cmdID>` and `any://extensions/<extID>/<path>` URLs.
    @discardableResult
    func route(url: URL, host: any ExtensionHost) -> Bool {
        guard url.scheme?.lowercased() == "any" else { return false }
        let components = url.pathComponents.filter { $0 != "/" }

        switch url.host?.lowercased() {
        case "commands":
            guard components.count >= 2 else { return false }
            let qualifiedID = "\(components[0])/\(components[1])"
            guard command(qualifiedID: qualifiedID) != nil else { return false }
            let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            let argument = queryItems?.first(where: { $0.name == "text" || $0.name == "q" || $0.name == "arg" })?.value
            host.invoke(commandID: qualifiedID, argument: argument)
            return true
        case "extensions":
            guard let extensionID = components.first else { return false }
            let subPath = components.dropFirst().joined(separator: "/")
            for registered in urlRoutes where registered.extensionID == extensionID {
                if registered.handler.pathPrefix.isEmpty || subPath.hasPrefix(registered.handler.pathPrefix) {
                    if registered.handler.handle(url, host) {
                        return true
                    }
                }
            }
            return false
        default:
            return false
        }
    }
}

/// Scoped registrar handed to an extension in `ExtensionContext.capabilities`.
struct ExtensionCapabilityRegistrar {
    let extensionID: String
    private let registry: CapabilityRegistry

    init(extensionID: String, registry: CapabilityRegistry) {
        self.extensionID = extensionID
        self.registry = registry
    }

    func register(command: CommandDescriptor) {
        registry.register(command: command, for: extensionID)
    }

    func registerQueryCommand(manifest: ExtensionManifest, keywords: [String], placeholder: String,
                              examples: [String], results: @escaping (SearchQuery) async -> [ResultItem]) {
        register(command: CommandDescriptor(
            id: "open", title: manifest.title, subtitle: manifest.subtitle, icon: manifest.icon, keywords: keywords
        ) { _ in
            .push(.list(QueryExamplesPage(manifest: manifest, placeholder: placeholder, examples: examples, results: results)))
        })
    }

    func register(commands: [CommandDescriptor]) {
        commands.forEach { registry.register(command: $0, for: extensionID) }
    }

    func register(searchProvider: SearchProvider) {
        registry.register(searchProvider: searchProvider, for: extensionID)
    }

    func register(instantProvider: InstantAnswerProvider) {
        registry.register(instantProvider: instantProvider, for: extensionID)
    }

    /// Registers a locally recognized answer for both root search and the selection popup.
    func registerCardProvider(
        id: String, manifest: ExtensionManifest, selectionScore: Double = 1,
        canHandle: (@MainActor (SearchQuery) -> Bool)? = nil,
        items: @escaping @MainActor (SearchQuery) async -> [ResultItem]
    ) {
        register(instantProvider: InstantAnswerProvider(id: id, mode: .fast, canHandle: canHandle, items: items))
        register(selectionTool: SelectionTool(id: id, manifest: manifest, score: selectionScore,
                                             canHandle: canHandle, items: items))
    }

    func register(fallbackProvider: FallbackProvider) {
        registry.register(fallbackProvider: fallbackProvider, for: extensionID)
    }

    func register(rootSectionProvider: RootSectionProvider) {
        registry.register(rootSectionProvider: rootSectionProvider, for: extensionID)
    }

    func register(selectionTool: SelectionTool) {
        registry.register(selectionTool: selectionTool, for: extensionID)
    }

    func register(urlRoute: URLRouteHandler) {
        registry.register(urlRoute: urlRoute, for: extensionID)
    }

    func register(menuBarItem: MenuBarContribution) {
        registry.register(menuBarItem: menuBarItem, for: extensionID)
    }
}
