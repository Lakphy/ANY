import SwiftUI

final class CityExtension: ANYExtension {
    /// Qualified id of the root instant provider. The world clock yields city names while this is registered.
    nonisolated static let overviewProviderID = "city/overview"

    let manifest = ExtensionManifest(
        id: "city",
        title: "城市",
        subtitle: "按城市名查看当地时间、天气和概况",
        icon: .symbol("building.2")
    )
    private let weather = CityWeatherService()

    func activate(context: ExtensionContext) {
        let weather = self.weather
        context.capabilities.registerCardProvider(id: "overview", manifest: manifest) { query in
            guard let match = await WorldClockCatalog.shared.value.cityMatches(named: query.text) else { return [] }
            let overview = CityOverview.make(best: match.best, others: match.others)
            return [ResultItem(
                id: "overview/\(overview.geonamesID)",
                title: overview.name,
                decisionTitle: overview.name,
                subtitle: overview.identityLine,
                icon: self.manifest.icon,
                kind: .instant(score: SearchEngine.strongInstantScore + 20),
                actions: [
                    ItemAction("复制城市概览", systemImage: "doc.on.doc") { context in
                        let text = overview.summary(at: .now, weather: weather.cached(id: overview.geonamesID))
                        return await ItemAction.copy(text, title: "复制城市概览").handler(context)
                    },
                    ItemAction("在世界时钟中查看", systemImage: "globe") { _ in
                        .push(.list(WorldClockDataSource(initialQuery: query.text)))
                    },
                ],
                card: AnyView(CityOverviewCard(overview: overview, weather: weather).id(overview.geonamesID)),
                allowsTextSelection: true
            )]
        }
    }
}
