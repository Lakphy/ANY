import SwiftUI

/// Describes an optional inline argument accepted by a command (e.g. `tr <text>`).
struct CommandArgument: Identifiable, Hashable {
    let id: String
    let placeholder: String
    var isRequired = false

    init(id: String = "input", placeholder: String, isRequired: Bool = false) {
        self.id = id
        self.placeholder = placeholder
        self.isRequired = isRequired
    }
}

/// Passed to a command's handler when invoked from root search, a global hotkey, a URL route,
/// or another extension.
struct CommandInvocation {
    /// Inline argument text when triggered with a prefix/alias (e.g. `"hello"` from `"tr hello"`),
    /// or nil when invoked directly.
    let argument: String?
    let query: String
    let host: any ExtensionHost
}

/// A first-class command registered by an extension.
/// Commands are managed uniformly by ANY: users can toggle visibility, assign custom aliases,
/// and bind system-wide hotkeys in Settings without each extension re-implementing that plumbing.
struct CommandDescriptor: Identifiable {
    let id: String
    var title: String
    var subtitle: String?
    var icon: ItemIcon
    var keywords: [String]
    /// Exact lowercase queries omitted from fuzzy command matches. Explicit aliases still take priority.
    var excludedSearchTerms: Set<String>
    /// Built-in shorthand alias (e.g. `"tr"`, `"cb"`), overridable by the user in Settings.
    var defaultAlias: String?
    /// Additional non-editable trigger keywords (e.g. `"fy"`, `"翻译"`).
    var extraAliases: [String]
    var argument: CommandArgument?
    var canBeDisabled: Bool
    var confirmation: ItemAction.Confirmation?
    var isDestructive: Bool
    var actionTitle: String?
    var actionSymbol: String?
    var run: @MainActor (CommandInvocation) async -> ActionOutcome

    init(
        id: String,
        title: String,
        subtitle: String? = nil,
        icon: ItemIcon,
        keywords: [String] = [],
        excludedSearchTerms: Set<String> = [],
        defaultAlias: String? = nil,
        extraAliases: [String] = [],
        argument: CommandArgument? = nil,
        canBeDisabled: Bool = true,
        confirmation: ItemAction.Confirmation? = nil,
        isDestructive: Bool = false,
        actionTitle: String? = nil,
        actionSymbol: String? = nil,
        run: @escaping @MainActor (CommandInvocation) async -> ActionOutcome
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.keywords = keywords
        self.excludedSearchTerms = excludedSearchTerms
        self.defaultAlias = defaultAlias
        self.extraAliases = extraAliases
        self.argument = argument
        self.canBeDisabled = canBeDisabled
        self.confirmation = confirmation
        self.isDestructive = isDestructive
        self.actionTitle = actionTitle
        self.actionSymbol = actionSymbol
        self.run = run
    }
}

/// Controls how `SearchEngine` schedules a search or instant-answer provider.
/// - `.fast`: runs immediately on every keystroke so local results paint on the first frame.
/// - `.async`: runs concurrently in a detached task group after fast results are already on screen.
enum SearchExecutionMode: Equatable, Sendable {
    case fast
    case async
}

/// Supplies searchable `.application` or `.command` candidates for fuzzy ranking.
struct SearchProvider: Identifiable {
    let id: String
    var mode: SearchExecutionMode
    /// Optional fast synchronous guard; return false to skip launching an async task for irrelevant queries.
    let canHandle: (@MainActor (SearchQuery) -> Bool)?
    let items: @MainActor (SearchQuery) async -> [ResultItem]

    init(
        id: String = "default",
        mode: SearchExecutionMode = .fast,
        canHandle: (@MainActor (SearchQuery) -> Bool)? = nil,
        items: @escaping @MainActor (SearchQuery) async -> [ResultItem]
    ) {
        self.id = id
        self.mode = mode
        self.canHandle = canHandle
        self.items = items
    }
}

/// Computes direct answers for a query (calculator, URL detector, clipboard match, prefix translate).
/// Supports either a single async fetch or a multi-emission `AsyncStream` for progressive updates.
struct InstantAnswerProvider: Identifiable {
    let id: String
    var mode: SearchExecutionMode
    /// Optional fast synchronous guard; return false so irrelevant queries avoid async task scheduling
    /// and loading-spinner flicker.
    let canHandle: (@MainActor (SearchQuery) -> Bool)?
    let stream: @MainActor (SearchQuery) -> AsyncStream<[ResultItem]>

    init(
        id: String = "instant",
        mode: SearchExecutionMode = .fast,
        canHandle: (@MainActor (SearchQuery) -> Bool)? = nil,
        items: @escaping @MainActor (SearchQuery) async -> [ResultItem]
    ) {
        self.id = id
        self.mode = mode
        self.canHandle = canHandle
        self.stream = { query in
            AsyncStream { continuation in
                let task = Task {
                    let result = await items(query)
                    if !Task.isCancelled {
                        continuation.yield(result)
                    }
                    continuation.finish()
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
    }

    init(
        id: String = "instant",
        mode: SearchExecutionMode = .async,
        canHandle: (@MainActor (SearchQuery) -> Bool)? = nil,
        stream: @escaping @MainActor (SearchQuery) -> AsyncStream<[ResultItem]>
    ) {
        self.id = id
        self.mode = mode
        self.canHandle = canHandle
        self.stream = stream
    }
}

/// Supplies fallback actions shown at the bottom of root search ("使用 “…” 进行…").
struct FallbackProvider: Identifiable {
    let id: String
    let items: @MainActor (SearchQuery) -> [ResultItem]

    init(
        id: String = "fallback",
        items: @escaping @MainActor (SearchQuery) -> [ResultItem]
    ) {
        self.id = id
        self.items = items
    }
}

/// Contributes a custom section (e.g. pinned shortcuts, dashboard cards, widgets) to the
/// launcher's root empty state. Higher `priority` sections appear closer to the top.
struct RootSectionProvider: Identifiable {
    let id: String
    var priority: Int
    let section: @MainActor () async -> ResultSection?

    init(
        id: String,
        priority: Int = 0,
        section: @escaping @MainActor () async -> ResultSection?
    ) {
        self.id = id
        self.priority = priority
        self.section = section
    }
}

/// Handles deep links routed to `any://extensions/<extensionID>/<path>`.
struct URLRouteHandler: Identifiable {
    let id: String
    /// Path prefix relative to `/extensions/<extensionID>/`, e.g. `"translate"` or `""` for all paths.
    let pathPrefix: String
    let handle: @MainActor (URL, any ExtensionHost) -> Bool

    init(
        id: String = "route",
        pathPrefix: String = "",
        handle: @escaping @MainActor (URL, any ExtensionHost) -> Bool
    ) {
        self.id = id
        self.pathPrefix = pathPrefix
        self.handle = handle
    }
}

/// Contributes an item to ANY's menu bar dropdown.
struct MenuBarContribution: Identifiable {
    let id: String
    var title: String
    var systemImage: String?
    var order: Int
    let action: @MainActor (any ExtensionHost) -> Void

    init(
        id: String,
        title: String,
        systemImage: String? = nil,
        order: Int = 0,
        action: @escaping @MainActor (any ExtensionHost) -> Void
    ) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.order = order
        self.action = action
    }
}
