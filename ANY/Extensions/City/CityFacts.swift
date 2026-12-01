import Foundation

/// Continent, language, and a few landmarks that the city catalog does not store.
nonisolated enum CityFacts {
    private struct Country {
        var continent: String
        var language: String
    }

    private static let countries: [String: Country] = loadCountries()

    static var countryCodes: Set<String> { Set(countries.keys) }

    static func continent(for countryCode: String) -> String? {
        countries[countryCode]?.continent
    }

    /// One distinctive fact: a known landmark, otherwise the capital role, otherwise the main language.
    static func fact(id: String, isCapital: Bool, countryCode: String) -> String? {
        if let landmark = landmarks[id] { return landmark }
        if isCapital { return "首都" }
        if let language = countries[countryCode]?.language { return "主要语言：\(language)" }
        return nil
    }

    static func populationText(_ population: Int) -> String? {
        guard population > 0 else { return nil }
        let number: String
        if population >= 100_000_000 {
            number = scaled(Double(population) / 100_000_000, decimals: 2) + "亿"
        } else if population >= 10_000 {
            let wan = Double(population) / 10_000
            number = scaled(wan, decimals: wan >= 100 ? 0 : 1) + "万"
        } else {
            number = String(population)
        }
        return "人口 " + number
    }

    static func ambiguity(_ others: [(english: String, country: String)]) -> String? {
        let labeled = others.filter { !$0.english.isEmpty }
        guard !labeled.isEmpty else { return nil }
        let shown = labeled.prefix(3).map { "\($0.english)（\($0.country)）" }.joined(separator: "、")
        if labeled.count > 3 {
            return "另有同名城市：\(shown)等 \(labeled.count) 座"
        }
        return "另有同名城市：\(shown)"
    }

    private static func scaled(_ value: Double, decimals: Int) -> String {
        let factor = pow(10.0, Double(decimals))
        let scaled = Int((value * factor).rounded())
        let divisor = Int(factor)
        let whole = scaled / divisor
        var fraction = String(abs(scaled) % divisor)
        guard decimals > 0, fraction != "0" else { return String(whole) }
        if fraction.count < decimals {
            fraction = String(repeating: "0", count: decimals - fraction.count) + fraction
        }
        while fraction.last == "0" { fraction.removeLast() }
        return fraction.isEmpty ? String(whole) : "\(whole).\(fraction)"
    }

    private static func loadCountries() -> [String: Country] {
        guard let url = Bundle.main.url(forResource: "country-facts", withExtension: "tsv"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var countries: [String: Country] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard !line.hasPrefix("#") else { continue }
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 3, !fields[1].isEmpty, !fields[2].isEmpty else { continue }
            countries[fields[0]] = Country(continent: fields[1], language: fields[2])
        }
        return countries
    }

    /// GeoNames ids. Used only when the place is better known for the landmark than for its role.
    private static let landmarks: [String: String] = [
        "1816670": "故宫", // Beijing
        "1796236": "外滩", // Shanghai
        "1809858": "广州塔", // Guangzhou
        "1815286": "大熊猫基地", // Chengdu
        "1808926": "西湖", // Hangzhou
        "1790630": "兵马俑", // Xi'an
        "1799962": "中山陵", // Nanjing
        "1791247": "黄鹤楼", // Wuhan
        "1814906": "洪崖洞", // Chongqing
        "1795565": "平安金融中心", // Shenzhen
        "1819729": "维多利亚港", // Hong Kong
        "1821274": "大三巴牌坊", // Macau
        "1668341": "台北101", // Taipei
        "1850147": "东京塔", // Tokyo
        "1853909": "大阪城", // Osaka
        "1857910": "金阁寺", // Kyoto
        "1835848": "景福宫", // Seoul
        "5128581": "自由女神像", // New York
        "5368361": "好莱坞", // Los Angeles
        "5391959": "金门大桥", // San Francisco
        "4887398": "云门", // Chicago
        "5809844": "太空针塔", // Seattle
        "2147714": "歌剧院", // Sydney
        "2193733": "天空塔", // Auckland
        "3451190": "基督像", // Rio de Janeiro
        "745044": "圣索菲亚大教堂", // Istanbul
        "292223": "哈利法塔", // Dubai
        "1275339": "孟买门户", // Mumbai
        "1273294": "红堡", // Delhi
        "1261481": "印度门", // New Delhi
        "1279259": "泰姬陵", // Agra
        "3128760": "圣家堂", // Barcelona
        "3173435": "米兰大教堂", // Milan
        "3176959": "圣母百花大教堂", // Florence
        "2643743": "大本钟", // London
        "2988507": "埃菲尔铁塔", // Paris
        "2950159": "勃兰登堡门", // Berlin
        "2759794": "运河环城", // Amsterdam
        "1880252": "鱼尾狮", // Singapore
        "1609350": "大皇宫", // Bangkok
        "360630": "金字塔", // Cairo
        "524901": "红场", // Moscow
        "3169070": "斗兽场", // Rome
        "3530597": "独立天使", // Mexico City
        "1735161": "双子塔", // Kuala Lumpur
        "281184": "哭墙", // Jerusalem
        "6167865": "加拿大国家电视塔", // Toronto
        "1642911": "国家纪念碑", // Jakarta
        "2158177": "弗林德斯街车站", // Melbourne
    ]
}
