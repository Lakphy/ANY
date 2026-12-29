import Foundation

/// Match complete currency markers only. Region-qualified symbols are unambiguous
/// even when the price uses separators from a different region.
nonisolated enum CurrencyMarkers {
    private static let symbols = [
        "US$": "USD", "USD$": "USD", "US $": "USD", "CA$": "CAD", "CAN$": "CAD",
        "AU$": "AUD", "A$": "AUD", "NZ$": "NZD", "HK$": "HKD", "NT$": "TWD", "TW$": "TWD",
        "SG$": "SGD", "S$": "SGD", "MX$": "MXN", "R$": "BRL", "AR$": "ARS", "CL$": "CLP",
        "CO$": "COP", "EC$": "XCD", "RD$": "DOP", "TT$": "TTD", "J$": "JMD", "BZD$": "BZD",
        "MOP$": "MOP", "WS$": "WST", "T$": "TOP", "GH₵": "GHS", "₮": "MNT", "⃁": "SAR",
        "BM$": "BMD", "BR$": "BRL", "BS$": "BSD", "BZ$": "BZD", "BDS$": "BBD", "FJ$": "FJD",
        "JM$": "JMD", "SI$": "SBD", "UY$": "UYU", "BN$": "BND", "NA$": "NAD", "SB$": "SBD", "SR$": "SRD",
        "CN¥": "CNY", "CNY¥": "CNY", "RMB¥": "CNY", "JP¥": "JPY", "JPY¥": "JPY",
        "€": "EUR", "GB£": "GBP", "UK£": "GBP", "E£": "EGP", "EG£": "EGP", "₩": "KRW", "₹": "INR",
        "£FK": "FKP", "£GI": "GIP", "£LB": "LBP", "DKR": "DKK", "IKR": "ISK", "NKR": "NOK", "SKR": "SEK",
        "₽": "RUB", "₺": "TRY", "₴": "UAH", "₸": "KZT", "₼": "AZN", "₾": "GEL", "֏": "AMD",
        "₪": "ILS", "฿": "THB", "₫": "VND", "₱": "PHP", "₦": "NGN", "₵": "GHS", "৳": "BDT",
        "₭": "LAK", "៛": "KHR", "؋": "AFN", "₡": "CRC", "₲": "PYG",
        "ZŁ": "PLN", "KČ": "CZK", "РУБ.": "RUB", "ГРН": "UAH", "ГРН.": "UAH",
        "RP": "IDR", "RP.": "IDR", "RM": "MYR", "INR₹": "INR", "د.إ": "AED", "د.إ.": "AED",
        "ر.س": "SAR", "ر.س.": "SAR", "ج.م": "EGP", "ج.م.": "EGP", "د.ك": "KWD", "د.ك.": "KWD",
        "ر.ق": "QAR", "ر.ق.": "QAR", "د.ب": "BHD", "د.ب.": "BHD", "د.م.": "MAD", "د.ت": "TND",
        "د.ت.": "TND", "د.ج.": "DZD", "د.أ.": "JOD", "د.ع.": "IQD", "ر.ع.": "OMR", "ریال": "IRR",
        "KSH": "KES", "TSH": "TZS", "USH": "UGX", "F CFA": "XOF", "FCFP": "XPF", "CFP F": "XPF",
    ]

    private static let dollars: Set<String> = [
        "USD", "CAD", "AUD", "NZD", "HKD", "TWD", "SGD", "MXN", "ARS", "CLP", "COP", "BND", "BZD", "BMD",
        "BBD", "BSD", "CUP", "DOP", "FJD", "GYD", "JMD", "KYD", "LRD", "NAD", "SBD", "SRD", "TTD", "UYU", "XCD",
    ]
    private static let rupees: Set<String> = ["INR", "PKR", "LKR", "NPR", "MUR", "SCR"]
    private static let sharedSymbols: [String: Set<String>] = [
        "$": dollars, "¥": ["JPY", "CNY"], "KR": ["SEK", "NOK", "DKK", "ISK"],
        "KR.": ["DKK", "ISK"], "£": ["GBP", "GIP", "FKP", "SHP", "SSP"], "C$": ["CAD", "NIO"],
        "RS": rupees, "RS.": rupees, "₨": rupees,
    ]

    // Conventional short names missing from localized ISO names. Keep ambiguous units
    // (pounds, feet, etc.) out of this list.
    private static let aliases: [String: String] = {
        let names: [String: [String]] = [
            "CNY": ["RMB", "元", "人民币", "人民幣", "人民币元", "人民幣元", "人民元", "中国元", "人民币￥", "renminbi", "yuan", "위안", "위안화", "юань", "юаня", "юаней"],
            "JPY": ["日元", "日圆", "日圓", "日币", "日幣", "円", "日本円", "yen", "yens", "엔", "엔화", "เยน"],
            "KRW": ["원", "韩元", "韓元", "韩币", "韓幣", "ウォン", "won", "Korean won"],
            "USD": ["美元", "美金", "美圆", "美圓", "美刀", "米ドル", "ドル", "달러", "US dollar", "US dollars",
                    "U.S. dollar", "U.S. dollars", "American dollar", "American dollars", "dólar", "dólares", "dólar americano",
                    "dollars américains", "dollar américain", "доллар", "доллара", "долларов", "دولار", "डॉलर"],
            "EUR": ["欧元", "歐元", "欧圆", "歐圓", "欧币", "歐幣", "euro", "euros", "ユーロ", "유로", "евро", "يورو"],
            "GBP": ["英镑", "英鎊", "英ポンド", "ポンド", "파운드", "pound sterling", "pounds sterling", "sterling", "фунтов стерлингов"],
            "HKD": ["港元", "港币", "港幣", "香港元", "香港ドル", "Hong Kong dollars"],
            "TWD": ["台币", "台幣", "臺幣", "新台币", "新台幣", "新臺幣", "台湾ドル", "Taiwan dollars"],
            "MOP": ["澳门元", "澳門元", "澳门币", "澳門幣"],
            "AUD": ["澳元", "澳币", "澳幣", "澳洲元", "豪ドル", "Australian dollars"],
            "CAD": ["加元", "加币", "加幣", "加拿大元", "カナダドル", "Canadian dollars"],
            "NZD": ["纽元", "紐元", "纽币", "紐幣", "新西兰元", "紐西蘭元"],
            "SGD": ["新元", "新币", "新幣", "新加坡元", "新加坡币", "新加坡幣", "Singapore dollars"],
            "THB": ["泰铢", "泰銖", "泰币", "泰幣", "บาท", "baht", "バーツ", "바트"],
            "INR": ["卢比", "盧比", "rupee", "rupees", "रुपया", "रुपये", "रुपए", "ルピー"],
            "VND": ["越南盾", "越南幣", "越南币", "đồng", "đồng Việt Nam", "베트남 동"],
            "IDR": ["印尼盾", "印尼卢比", "印尼盧比", "rupiah"], "MYR": ["马币", "馬幣", "令吉", "林吉特", "ringgit"],
            "PHP": ["菲律宾比索", "菲律賓披索", "菲币", "菲幣"], "CHF": ["瑞郎", "瑞士法郎", "Swiss francs"],
            "RUB": ["卢布", "盧布", "руб", "рубль", "рубля", "рублей", "roubles", "rubles", "ruble"],
            "BRL": ["雷亚尔", "雷亞爾", "reais"], "TRY": ["土耳其里拉", "Türk lirası", "TL"],
            "PLN": ["złoty", "złote", "złotych"], "UAH": ["гривня", "гривні", "гривень"],
            "ILS": ["שקל", "שקלים", "ש״ח", "ש\"ח"], "ZAR": ["南非兰特", "南非蘭特", "rand"],
        ]
        var result: [String: String] = [:]
        for (code, tokens) in names {
            for token in tokens { result[key(token)] = code }
        }
        return result
    }()

    // These ISO codes also occur as English words, names or measurement units.
    private static let caseSensitiveCodes: Set<String> = [
        "ALL", "AMD", "BAM", "BOB", "BSD", "COP", "CUP", "GEL", "KGS", "MAD", "MOP", "PEN", "PHP", "RUB", "SOS", "TOP", "TRY",
    ]

    static func isDottedSymbol(_ text: String, locale: Locale) -> Bool {
        guard text.last == "." else { return false }
        let token = key(text)
        return symbols[token] != nil || sharedSymbols[token] != nil || text == locale.currencySymbol.map(normalized)
    }

    static func source(prefix: String, suffix: String, price: String, locale: Locale, inPair: Bool) -> String? {
        // A symbol plus a name/code is allowed only when they agree. A specific code
        // can disambiguate a shared glyph independently of the device region.
        if !prefix.isEmpty, !suffix.isEmpty {
            let left = key(prefix)
            let right = key(suffix)
            guard (symbols[left] != nil || sharedSymbols[left] != nil) !=
                  (symbols[right] != nil || sharedSymbols[right] != nil) else { return nil }
            if let code = code(for: suffix, locale: locale), matches(symbol: prefix, code: code) { return code }
            if let code = code(for: prefix, locale: locale), matches(symbol: suffix, code: code) { return code }
            return nil
        }
        let marker = prefix.isEmpty ? suffix : prefix
        if marker == "¥" {
            if price.contains("税込") || price.contains("税抜") || price.contains("税別") { return "JPY" }
            if price.contains("含税") || price.contains("含稅") { return "CNY" }
        }
        // Compact two-letter prefixes with a short integer are often flight numbers.
        if !prefix.isEmpty, prefix != locale.currencySymbol, price.wholeMatch(of: /[a-zA-Z]{2}[0-9]{2,4}/) != nil { return nil }
        if !prefix.isEmpty, prefix.lowercased() == "won" { return nil }
        // Many local symbols overlap ordinary words or units (Ft, KM, G). Require the
        // exact local spelling and a formatter's space for those ambiguous abbreviations.
        if let symbol = locale.currencySymbol, let local = locale.currency?.identifier,
           CurrencyQuery.knownCodes.contains(local), !marker.isEmpty, marker == normalized(symbol),
           marker != "\u{200B}", !CurrencyQuery.knownCodes.contains(marker) {
            if ["Ft", "KM", "КМ", "G", "S", "L", "K", "E", "P", "D", "Q", "R"].contains(marker) {
                let spaces = ["\u{00A0}", "\u{202F}"]
                guard spaces.contains(where: { price.contains(prefix.isEmpty ? $0 + marker : marker + $0) }) else { return nil }
            }
            return local
        }
        return code(for: marker, locale: locale, inPair: inPair)
    }

    private static func matches(symbol: String, code: String) -> Bool {
        let token = key(symbol)
        return symbols[token] == code || sharedSymbols[token]?.contains(code) == true
    }

    static func code(for text: String, locale: Locale, inPair: Bool = false) -> String? {
        guard !text.isEmpty else { return nil }
        let token = key(text)
        if CurrencyQuery.knownCodes.contains(token) {
            return inPair || text == token || !caseSensitiveCodes.contains(token) ? token : nil
        }
        if let family = sharedSymbols[token] {
            if let local = locale.currency?.identifier, family.contains(local) { return local }
            switch token {
            case "$": return "USD"
            case "¥": return "JPY"
            case "KR", "KR.": return nil
            case "£": return "GBP"
            case "C$": return "CAD"
            default: return "INR"
            }
        }
        if token == "DOLLAR" || token == "DOLLARS" {
            let local = locale.currency?.identifier ?? ""
            return ["USD", "CAD", "AUD", "NZD", "HKD", "SGD", "TWD"].contains(local) ? local : "USD"
        }
        if let code = symbols[token] ?? aliases[token] { return code }
        // French and Persian prices often put the region after the glyph ($US, ¥CN).
        if let glyph = token.first, "$£¥".contains(glyph), token.count == 3 {
            return symbols[String(token.dropFirst()) + String(glyph)]
        }
        return localizedNames[token]
    }

    static func normalized(_ text: String) -> String {
        text.folding(options: .widthInsensitive, locale: nil)
            .filter { $0 != "\u{200E}" && $0 != "\u{200F}" && $0 != "\u{061C}" }
    }

    private static func key(_ text: String) -> String {
        normalized(text)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ").uppercased()
    }

    // Build once, using the system's localized names for the currencies we actually quote.
    // Do not guess when the same name is used for two different currencies.
    private static let localizedNames: [String: String] = {
        let languages = """
            zh_CN zh_TW zh_HK ja_JP ko_KR en_US fr_FR es_ES de_DE ru_RU it_IT pt_BR pt_PT nl_NL sv_SE da_DK nb_NO
            fi_FI ar_SA th_TH hi_IN id_ID vi_VN ms_MY pl_PL tr_TR cs_CZ hu_HU he_IL el_GR ro_RO uk_UA fa_IR bn_BD
            ta_IN te_IN ur_PK fil_PH ca_ES sk_SK hr_HR sr_RS bg_BG lt_LT lv_LV et_EE sl_SI sw_KE is_IS km_KH my_MM ne_NP ka_GE
            """.split(whereSeparator: \.isWhitespace).map(String.init)
        let plurals: Set<String> = ["en_US", "fr_FR", "es_ES", "it_IT", "de_DE", "pt_BR", "nl_NL", "ru_RU", "pl_PL", "uk_UA"]
        var names: [String: String] = [:]
        var conflicts = Set<String>()
        func add(_ name: String, code: String) {
            let token = key(name)
            guard !token.isEmpty, !CurrencyQuery.knownCodes.contains(token),
                  !["REAL", "SOL", "DRAM"].contains(token) else { return }
            if let other = names[token], other != code { conflicts.insert(token) }
            names[token] = code
        }
        for id in Set(languages + [Locale.current.identifier]) {
            let locale = Locale(identifier: id)
            for code in CurrencyQuery.codes {
                if let name = locale.localizedString(forCurrencyCode: code) { add(name, code: code) }
                if plurals.contains(id) {
                    let style = Decimal.FormatStyle.Currency(code: code, locale: locale)
                        .presentation(.fullName).precision(.fractionLength(0))
                    for count in ["ru_RU", "pl_PL", "uk_UA"].contains(id) ? [2, 5] : [2] {
                        let name = Decimal(count).formatted(style)
                        if name.first?.isNumber == true { add(String(name.dropFirst()), code: code) }
                    }
                }
            }
        }
        for token in conflicts { names.removeValue(forKey: token) }
        return names
    }()
}
