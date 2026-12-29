import Foundation
import Testing
@testable import ANY

@MainActor
struct BuiltinExtensionsContractTests {
    @Test("The test host skips production services and built-in extensions use isolated storage")
    func testHostIsolation() throws {
        #expect(AppDelegate().coordinator == nil)
        let services = makeIsolatedServices()
        #expect(services.storage(for: "clipboard").dataDirectory.path.hasPrefix(URL.temporaryDirectory.path))
        services.storage(for: "translate").setSecret("fixture-key", forKey: "deepLAPIKey")
        let extensions = BuiltinExtensions.all(services: services)
        let translate = try #require(extensions.first { $0.manifest.id == "translate" } as? TranslateExtension)
        #expect(translate.preferences.deepLAPIKey == "fixture-key")
    }

    @Test("All built-in extensions have unique manifest IDs and activate cleanly in isolation")
    func allBuiltinExtensionsActivateCleanly() async {
        let services = makeIsolatedServices()
        let registry = ExtensionRegistry(services: services)
        let host = SpyExtensionHost()

        let extensions = BuiltinExtensions.all(services: services)
        let ids = extensions.map(\.manifest.id)
        #expect(Set(ids).count == ids.count)

        extensions.forEach(registry.register)
        registry.activateEnabled(host: host)

        let engine = SearchEngine(capabilities: services.capabilities, commands: services.commands,
                                  usage: UsageStore(defaults: services.defaults))
        let home = await engine.sections(for: SearchQuery(raw: "")).flatMap(\.items)
        let visibleExtensions = Set(home.compactMap { $0.id.split(separator: "/").first.map(String.init) })
        #expect(visibleExtensions == Set(registry.enabledExtensions.map(\.manifest.id)))

        #expect(services.capabilities.command(qualifiedID: "any/settings") != nil)
        #expect(services.capabilities.command(qualifiedID: "system/lock-screen") != nil)
        let systemIDs = [
            "clean-keyboard", "lock-screen", "sleep", "toggle-appearance", "screen-saver", "empty-trash", "restart", "shut-down",
            "toggle-mute", "volume-up", "volume-down", "set-volume",
            "volume-0", "volume-25", "volume-50", "volume-75", "volume-100",
            "play-pause", "next-track", "previous-track", "toggle-bluetooth", "toggle-wifi",
        ]
        for id in systemIDs {
            #expect(services.capabilities.command(qualifiedID: "system/\(id)") != nil)
        }
        let setVolume = services.capabilities.command(qualifiedID: "system/set-volume")
        #expect(setVolume?.descriptor.defaultAlias == "vol")
        #expect(setVolume?.descriptor.argument != nil)
        for id in ["toggle-mute", "volume-up", "volume-down", "set-volume", "play-pause", "next-track", "previous-track", "toggle-bluetooth", "toggle-wifi"] {
            let command = services.capabilities.command(qualifiedID: "system/\(id)")
            #expect(command?.descriptor.confirmation == nil)
            #expect(command?.descriptor.isDestructive == false)
        }
        #expect(services.capabilities.command(qualifiedID: "mac-information/open") != nil)
        #expect(services.capabilities.command(qualifiedID: "fan-control/open") != nil)
        #expect(services.capabilities.command(qualifiedID: "color-picker/pick") != nil)
        #expect(services.capabilities.command(qualifiedID: "screen-measure/measure") != nil)
        #expect(services.capabilities.command(qualifiedID: "clipboard/history") != nil)
        #expect(services.capabilities.command(qualifiedID: "translate/open") != nil)
        #expect(services.capabilities.command(qualifiedID: "emoji/search") != nil)

        // Destructive system commands must declare confirmation prompts.
        for destructiveID in ["system/empty-trash", "system/restart", "system/shut-down"] {
            let cmd = services.capabilities.command(qualifiedID: destructiveID)
            #expect(cmd?.descriptor.confirmation != nil)
            #expect(cmd?.descriptor.isDestructive == true)
        }

        registry.deactivateAll()
        #expect(services.capabilities.commands.isEmpty)
        #expect(services.capabilities.selectionTools.isEmpty)
    }

    @Test("The five browse commands open usable pages from an empty launcher")
    func browseCommands() async throws {
        let services = makeIsolatedServices()
        let registry = ExtensionRegistry(services: services)
        let host = SpyExtensionHost()
        let apps = ApplicationsExtension()
        let web = WebSearchExtension(storage: services.storage(for: "web-search"))
        web.setEngine("bing", enabled: false)
        let extensions: [any ANYExtension] = [
            apps, CalculatorExtension(storage: services.storage(for: "calculator")),
            ColorConversionExtension(), CityExtension(), web,
        ]
        extensions.forEach(registry.register)
        registry.activateEnabled(host: host)
        defer { registry.deactivateAll() }

        let engine = SearchEngine(capabilities: services.capabilities, commands: services.commands,
                                  usage: UsageStore(defaults: services.defaults))
        let empty = SearchQuery(raw: "")
        let home = await engine.sections(for: empty).flatMap(\.items)
        let context = ActionContext(query: "", host: host)
        for ext in extensions {
            let id = ext.manifest.id
            let action = try #require(home.first { $0.id == "\(id)/open" }?.actions.first)
            guard case .push(.list(let page)) = await action.handler(context) else {
                Issue.record("Expected \(id) to open a browse page")
                continue
            }
            let rows = await page.sections(for: empty).flatMap(\.items)
            if id == apps.manifest.id {
                #expect(rows.count == apps.indexedCount)
                let app = try #require(rows.first)
                let matches = await page.sections(for: SearchQuery(raw: app.title)).flatMap(\.items)
                #expect(matches.contains { $0.id == app.id })
                #expect(app.actions.first?.title == "打开应用")
                let selection = TextSelection(text: app.title, bounds: nil)
                let tools = await services.capabilities.matchingSelectionTools(for: selection)
                let match = try #require(tools.first { $0.id == "\(id)/app" })
                let session = match.makeSession(SelectionContext(selection: selection, host: host))
                defer { session.end() }
                guard case .list(let expanded) = session.expandedPage() else {
                    Issue.record("Expected the applications list")
                    continue
                }
                #expect(expanded.initialSelectionID == app.id)
                #expect(await expanded.sections(for: empty).flatMap(\.items).count == apps.indexedCount)
                continue
            }
            #expect(!rows.isEmpty)
            for row in rows {
                let example = try #require(row.actions.first)
                guard case .setQuery(let query) = await example.handler(context) else {
                    Issue.record("Expected \(id) example to fill the search field")
                    continue
                }
                let results = await page.sections(for: SearchQuery(raw: query)).flatMap(\.items)
                if id == web.manifest.id {
                    let ids = results.map(\.id)
                    #expect(ids.contains("google"))
                    #expect(!ids.contains("bing"))
                    #expect(ids.contains("open-url") == (query == "github.com"))
                } else {
                    #expect(results.first?.card != nil)
                }
            }
        }
    }

    @Test("Selection cards rank specific answers ahead of translation and follow enabled extensions")
    func selectionCardRouting() async throws {
        let services = makeIsolatedServices()
        let registry = ExtensionRegistry(services: services)
        let host = SpyExtensionHost()
        let modules: [any ANYExtension] = [
            CurrencyExtension(storage: services.storage(for: "currency")), FlightExtension(),
            WeatherExtension(storage: services.storage(for: "weather")), CityExtension(), WorldClockExtension(),
            ColorConversionExtension(), CalculatorExtension(storage: services.storage(for: "calculator")),
            EmojiExtension(storage: services.storage(for: "emoji")),
            TranslateExtension(storage: services.storage(for: "translate")),
            WebSearchExtension(storage: services.storage(for: "web-search")),
        ]
        modules.forEach(registry.register)
        registry.activateEnabled(host: host)
        defer { registry.deactivateAll() }

        func matches(_ text: String) async -> [SelectionTool.Match] {
            await services.capabilities.matchingSelectionTools(for: TextSelection(text: text, bounds: nil))
        }
        for (text, id) in [
            (" 100USD ", "currency/convert"), ("USD/CNY", "currency/convert"), ("₩30,000", "currency/convert"),
            ("13,200日元", "currency/convert"), ("13,200日元（含税）", "currency/convert"),
            ("13.200,00 € (incl. VAT)", "currency/convert"), ("US$1,234.50", "currency/convert"),
            ("13,200원(부가세 포함)", "currency/convert"), ("1,23,456.78 INR", "currency/convert"),
            ("1 234,50 euros", "currency/convert"), ("١٢٬٣٤٥٫٦٧ ر.س.‏", "currency/convert"),
            ("#FF6363", "color-conversion/convert"), ("BA1444", "flight/status"),
            ("北京天气", "weather/forecast"), ("北京", "city/overview"),
            ("UTC+05:45", "world-clock/time"), ("sin(x)", "calculator/plot"),
            ("10ft in m", "calculator/calculator"), ("👍🏽", "emoji/glyph"),
            ("github.com", "web-search/url"),
        ] {
            let ids = await matches(text).map(\.id)
            #expect(ids.first == id)
            #expect(ids.contains("translate/translate"))
        }

        let prose = "The total is 100USD including delivery."
        let general = await matches(prose)
        #expect(general.map(\.id) == ["translate/translate", "web-search/engines"])
        let web = try #require(general.last)
        let session = web.makeSession(SelectionContext(selection: TextSelection(text: prose, bounds: nil), host: host))
        #expect(session.actions.first?.title == "在 Google 中搜索")
        #expect(session.moveSelection(by: 1))
        #expect(session.actions.first?.title == "在 Bing 中搜索")
        let usage = UsageStore(defaults: services.defaults)
        let engine = SearchEngine(capabilities: services.capabilities, commands: services.commands, usage: usage)
        let launcher = LauncherViewModel(root: engine, usage: usage)
        await launcher.open(session.expandedPage(), animated: false)
        session.end()
        let deadline = ContinuousClock.now + .seconds(3)
        while !launcher.current.hasLoaded, ContinuousClock.now < deadline { await Task.yield() }
        #expect(launcher.query == prose)
        #expect(launcher.current.selectedID == "bing")
        launcher.query = "a new search"
        while launcher.selectedItem?.subtitle != "“a new search”", ContinuousClock.now < deadline { await Task.yield() }
        #expect(launcher.current.selectedID == "bing")
        #expect(launcher.selectedItem?.subtitle == "“a new search”")

        registry.setEnabled(false, for: "currency")
        #expect(await matches("100USD").first?.id == "translate/translate")
        registry.setEnabled(false, for: "city")
        #expect(await matches("北京").first?.id == "world-clock/time")
        registry.setEnabled(true, for: "currency")
        #expect(await matches("100USD").first?.id == "currency/convert")
    }

    @Test("Each selection opens its own editable tool without falling back to root search")
    func expandedSelectionTools() async throws {
        let services = makeIsolatedServices()
        let registry = ExtensionRegistry(services: services)
        let host = SpyExtensionHost()
        let modules: [any ANYExtension] = [
            FlightExtension(), WeatherExtension(storage: services.storage(for: "weather")), CityExtension(),
            WorldClockExtension(), ColorConversionExtension(), CalculatorExtension(storage: services.storage(for: "calculator")),
            EmojiExtension(storage: services.storage(for: "emoji")), WebSearchExtension(storage: services.storage(for: "web-search")),
        ]
        modules.forEach(registry.register)
        registry.activateEnabled(host: host)
        defer { registry.deactivateAll() }

        func expanded(_ text: String) async throws -> LauncherPage {
            let selection = TextSelection(text: text, bounds: nil)
            let match = try #require(await services.capabilities.matchingSelectionTools(for: selection).first)
            let session = match.makeSession(SelectionContext(selection: selection, host: host))
            defer { session.end() }
            return session.expandedPage()
        }
        for (text, edit) in [("BA1444", "AY068"), ("北京天气", "伦敦天气"), ("北京", "纽约"),
                             ("UTC+05:45", "UTC+8"), ("sin(x)", "2+3"), ("10ft in m", "20ft in m"),
                             ("github.com", "example.com")] {
            guard case .list(let source) = try await expanded(text) else {
                Issue.record("Expected an editable list for \(text)")
                continue
            }
            #expect(source.initialQuery == text)
            let initial = await source.sections(for: SearchQuery(raw: text)).flatMap(\.items)
            #expect(initial.contains { $0.id == source.initialSelectionID })
            if text == "10ft in m" {
                #expect(initial.first?.actions.contains { $0.title == "对调单位" } == true)
            }
            let edited = await source.sections(for: SearchQuery(raw: edit)).flatMap(\.items)
            #expect(!edited.isEmpty, "\(text) → \(edit)")
        }
        guard case .grid(let emoji) = try await expanded("👍🏽") else {
            Issue.record("Expected the emoji grid")
            return
        }
        let glyph = try #require(await emoji.sections(for: SearchQuery(raw: emoji.initialQuery)).first?.items.first)
        if case .emoji(let value) = glyph.icon {
            #expect(value == "👍🏽")
        } else {
            Issue.record("Expected the original skin tone")
        }
    }

    @Test("CalculatorExtension evaluates expressions, plots functions, and only claims math selections")
    func calculatorCapabilities() async {
        let services = makeIsolatedServices()
        let host = SpyExtensionHost()
        let calc = CalculatorExtension(storage: services.storage(for: "calculator"))
        let context = ExtensionContext(extensionID: calc.manifest.id, services: services, host: host)
        calc.activate(context: context)

        let engine = SearchEngine(capabilities: services.capabilities, commands: services.commands, usage: UsageStore(defaults: services.defaults))

        let arithmetic = await engine.sections(for: SearchQuery(raw: "2 + 3 * 4"))
        #expect(arithmetic.first?.items.first?.title == "14")

        let plot = await engine.sections(for: SearchQuery(raw: "sin(x)"))
        #expect(plot.first?.items.first?.id == "calculator/plot")

        // Selection relevance: matches math, ignores plain words
        let mathMatch = await services.capabilities.matchingSelectionTools(for: TextSelection(text: "128 * 64", bounds: nil))
        #expect(mathMatch.count == 1 && mathMatch[0].score > 0.5)

        let textMatch = await services.capabilities.matchingSelectionTools(for: TextSelection(text: "hello world", bounds: nil))
        #expect(textMatch.isEmpty)
    }

    @Test("WebSearchExtension detects direct URLs and respects disabled engines")
    func webSearchCapabilities() async {
        let services = makeIsolatedServices()
        let host = SpyExtensionHost()
        let web = WebSearchExtension(storage: services.storage(for: "web-search"))
        web.setEngine("bing", enabled: false)

        let context = ExtensionContext(extensionID: web.manifest.id, services: services, host: host)
        web.activate(context: context)

        let engine = SearchEngine(capabilities: services.capabilities, commands: services.commands, usage: UsageStore(defaults: services.defaults))

        let urlSections = await engine.sections(for: SearchQuery(raw: "github.com"))
        #expect(urlSections.first?.items.first?.id == "web-search/open-url")

        let fallbacks = urlSections.first(where: { $0.id == "fallback" })?.items.map(\.id) ?? []
        #expect(fallbacks.contains("web-search/google"))
        #expect(!fallbacks.contains("web-search/bing"))
    }

    @Test("TranslateExtension consumes shared platform AIService and routes deep links")
    func translateSharedAIAndDeepLink() {
        let services = makeIsolatedServices()
        let host = SpyExtensionHost()
        let translate = TranslateExtension(storage: services.storage(for: "translate"))
        let context = ExtensionContext(extensionID: translate.manifest.id, services: services, host: host)
        translate.activate(context: context)

        // Dynamically tracks platform AIService configuration
        #expect(translate.aiConfiguration == nil)
        services.ai.apiKey = "sk-test"
        services.ai.model = "gpt-4o"
        #expect(translate.aiConfiguration?.model == "gpt-4o")

        // Deep link `any://extensions/translate?text=hello` opens TranslateDataSource with initialQuery
        let url = URL(string: "any://extensions/translate?text=hello")!
        #expect(services.capabilities.route(url: url, host: host))
        #expect(host.openedSources.count == 1)
        #expect(host.openedSources[0].source.initialQuery == "hello")

        // Prefix async provider does not trigger on non-prefix queries
        let provider = services.capabilities.instantProviders.first { $0.qualifiedID == "translate/prefix" }?.provider
        #expect(provider?.canHandle?(SearchQuery(raw: "safari")) == false)
        #expect(provider?.canHandle?(SearchQuery(raw: "tr hello")) == true)
    }

    @Test("ExtensionStorage and Preference isolate keys and secrets per extension namespace")
    func storageNamespaceIsolation() {
        let defaults = makeIsolatedDefaults()
        let secrets = InMemorySecretStore()

        let storageA = ExtensionStorage(extensionID: "extA", defaults: defaults, secretStore: secrets)
        let storageB = ExtensionStorage(extensionID: "extB", defaults: defaults, secretStore: secrets)

        let prefA = storageA.preference("limit", default: 10)
        let prefB = storageB.preference("limit", default: 10)
        prefA.value = 99
        #expect(prefB.value == 10)
        #expect(storageA.value(Int.self, forKey: "limit") == 99)
        #expect(storageB.value(Int.self, forKey: "limit") == nil)

        let secretA = storageA.secretPreference("apiKey")
        let secretB = storageB.secretPreference("apiKey")
        secretA.value = "  secret-a  "
        #expect(secretB.value == "")
        #expect(storageA.secret(forKey: "apiKey") == "secret-a")
        #expect(storageB.secret(forKey: "apiKey") == nil)
    }
}
