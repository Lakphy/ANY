import Foundation

struct CurrencyQuery: Hashable {
    let amount: Decimal
    let source: String
    let target: String?
    let isUnitRate: Bool

    // Fiat currencies quoted by the feeds. Keep search recognition local so ordinary
    // words and incomplete expressions never trigger network requests.
    static let codes = """
        AED AFN ALL AMD AOA ARS AUD AWG AZN BAM BBD BDT BHD BIF BMD BND BOB BRL BSD BTN BWP BYN BZD \
        CAD CDF CHF CLP CNH CNY COP CRC CUP CVE CZK DJF DKK DOP DZD EGP ERN ETB EUR FJD FKP GBP GEL \
        GHS GIP GMD GNF GTQ GYD HKD HNL HTG HUF IDR ILS INR IQD IRR ISK JMD JOD JPY KES KGS KHR \
        KMF KPW KRW KWD KYD KZT LAK LBP LKR LRD LSL LYD MAD MDL MGA MKD MMK MNT MOP MRU MUR MVR \
        MWK MXN MYR MZN NAD NGN NIO NOK NPR NZD OMR PAB PEN PGK PHP PKR PLN PYG QAR RON RSD RUB \
        RWF SAR SBD SCR SDG SEK SGD SHP SLE SOS SRD SSP STN SYP SZL THB TJS TMT TND TOP TRY TTD \
        TWD TZS UAH UGX USD UYU UZS VES VND VUV WST XAF XCD XCG XOF XPF YER ZAR ZMW ZWG
        """.split(separator: " ").map(String.init)
    private static let knownCodes = Set(codes)

    enum Resolution: Equatable {
        case code(String)
        /// The device locale has a currency, and it is not one of the quoted codes.
        case unsupportedDevice(String)
    }

    /// An explicit query target wins, then a saved preference, then the device currency.
    /// A device currency outside the allowlist is not rewritten to USD.
    static func resolve(explicit: String?, preference: String, locale: Locale = .autoupdatingCurrent) -> Resolution {
        if let explicit, knownCodes.contains(explicit) { return .code(explicit) }
        if knownCodes.contains(preference) { return .code(preference) }
        if let code = locale.currency?.identifier {
            return knownCodes.contains(code) ? .code(code) : .unsupportedDevice(code)
        }
        return .code("USD")
    }

    static func defaultTarget(preference: String, locale: Locale = .autoupdatingCurrent) -> String? {
        if case .code(let code) = resolve(explicit: nil, preference: preference, locale: locale) { return code }
        return nil
    }

    /// Unit-rate pairs such as USD/CNY show recent movement. An amount query stays a conversion.
    func includesTrend(to target: String) -> Bool {
        isUnitRate && source != target
    }

    static func unsupportedMessage(for code: String) -> String {
        "设备地区货币 \(code) 暂不支持，未换算为美元"
    }

    static func followDeviceLabel(locale: Locale = .autoupdatingCurrent) -> String {
        switch resolve(explicit: nil, preference: "", locale: locale) {
        case .code(let code): "跟随设备地区（\(code)）"
        case .unsupportedDevice(let code): "跟随设备地区（\(code) 暂不支持）"
        }
    }

    private static let currencyNames = [
        "₩": "KRW", "원": "KRW", "韩元": "KRW", "韓元": "KRW", "韩币": "KRW", "韓幣": "KRW",
        "€": "EUR", "£": "GBP", "₹": "INR",
    ]

    private static func currencyCode(for token: String) -> String? {
        let code = token.uppercased()
        return knownCodes.contains(code) ? code : currencyNames[token]
    }

    static func parse(_ text: String) -> Self? {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, input.utf8.count <= 80 else { return nil }
        let parts = input.folding(options: .widthInsensitive, locale: nil)
            .components(separatedBy: "/").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count <= 2 else { return nil }
        let target = parts.count == 2 ? currencyCode(for: parts[1]) : nil
        guard parts.count == 1 || target != nil else { return nil }
        let expression = parts[0]
        if let source = currencyCode(for: expression), target != nil {
            return Self(amount: 1, source: source, target: target, isUnitRate: true)
        }

        // Validate grouping before stripping commas. Any unconsumed text must be exactly one currency.
        guard let match = expression.firstMatch(of: /[+-]?(?:(?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\.[0-9]+)?|\.[0-9]+)/)
        else { return nil }
        var prefix = expression[..<match.range.lowerBound].trimmingCharacters(in: .whitespaces)
        let suffix = expression[match.range.upperBound...].trimmingCharacters(in: .whitespaces)
        var digits = match.output.replacingOccurrences(of: ",", with: "")
        // The sign may precede the currency marker, as in -₩30,000.
        if let sign = prefix.first, sign == "-" || sign == "+" {
            guard digits.first != "-", digits.first != "+" else { return nil }
            prefix.removeFirst()
            digits.insert(sign, at: digits.startIndex)
        }
        guard prefix.isEmpty != suffix.isEmpty, let source = currencyCode(for: prefix.isEmpty ? suffix : prefix),
              digits.filter(\.isNumber).count <= 38,
              let amount = Decimal(string: digits, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        return Self(amount: amount, source: source, target: target, isUnitRate: false)
    }
}
