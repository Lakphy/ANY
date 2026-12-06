import Foundation
import Observation

@Observable
final class ExtensionRegistry {
    private(set) var extensions: [any ANYExtension] = []
    private var enabledOverrides: [String: Bool]

    let services: ServiceContainer

    @ObservationIgnored var onCapabilitiesChanged: (() -> Void)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var contexts: [String: ExtensionContext] = [:]
    @ObservationIgnored private weak var host: (any ExtensionHost)?

    private static let overridesKey = "registry.enabledOverrides"

    init(services: ServiceContainer = ServiceContainer(), defaults: UserDefaults? = nil) {
        let resolvedDefaults = defaults ?? services.defaults
        self.services = services
        self.defaults = resolvedDefaults
        self.enabledOverrides = resolvedDefaults.dictionary(forKey: Self.overridesKey) as? [String: Bool] ?? [:]
    }

    func register(_ ext: any ANYExtension) {
        precondition(
            !extensions.contains { $0.manifest.id == ext.manifest.id },
            "Duplicate extension id: \(ext.manifest.id)"
        )
        extensions.append(ext)
    }

    var enabledExtensions: [any ANYExtension] {
        extensions.filter { isEnabled($0.manifest.id) }
    }

    func isEnabled(_ id: String) -> Bool {
        guard let ext = extensions.first(where: { $0.manifest.id == id }) else { return false }
        guard ext.manifest.canBeDisabled else { return true }
        return enabledOverrides[id] ?? ext.manifest.isEnabledByDefault
    }

    func setEnabled(_ enabled: Bool, for id: String) {
        guard let ext = extensions.first(where: { $0.manifest.id == id }),
              ext.manifest.canBeDisabled,
              isEnabled(id) != enabled
        else { return }

        enabledOverrides[id] = enabled
        defaults.set(enabledOverrides, forKey: Self.overridesKey)
        enabled ? activate(ext) : deactivate(ext)
        onCapabilitiesChanged?()
    }

    func activateEnabled(host: any ExtensionHost) {
        self.host = host
        enabledExtensions.forEach(activate)
        onCapabilitiesChanged?()
    }

    func deactivateAll() {
        extensions.forEach(deactivate)
        onCapabilitiesChanged?()
    }

    func settingsContext(for ext: any ANYExtension) -> SettingsContext {
        SettingsContext(
            extensionID: ext.manifest.id,
            storage: services.storage(for: ext.manifest.id),
            services: services,
            host: host
        )
    }

    private func activate(_ ext: any ANYExtension) {
        let id = ext.manifest.id
        guard contexts[id] == nil, let host else { return }
        let context = ExtensionContext(extensionID: id, services: services, host: host)
        contexts[id] = context
        let span = RuntimeLog.Span()
        ext.activate(context: context)
        RuntimeLog.record("extension.activate", component: id, span: span)
    }

    private func deactivate(_ ext: any ANYExtension) {
        let id = ext.manifest.id
        guard contexts.removeValue(forKey: id) != nil else { return }
        services.capabilities.unregisterAll(for: id)
        ext.deactivate()
        RuntimeLog.record("extension.deactivate", component: id)
    }
}
