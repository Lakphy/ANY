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

    static func defaultTarget(preference: String, locale: Locale = .autoupdatingCurrent) -> String {
        if knownCodes.contains(preference) { return preference }
        if let code = locale.currency?.identifier, knownCodes.contains(code) { return code }
        return "USD"
    }

    static func parse(_ text: String) -> Self? {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard input.utf8.count <= 80,
              let match = input.wholeMatch(of: /(?:([+-]?(?:[0-9]+(?:\.[0-9]+)?|\.[0-9]+))\h*)?([a-zA-Z]{3})(?:\h*\/\h*([a-zA-Z]{3}))?/) else { return nil }
        let source = match.2.uppercased()
        let target = match.3?.uppercased()
        guard knownCodes.contains(source), target.map(knownCodes.contains) ?? true,
              match.1 != nil || target != nil else { return nil }
        let digits = match.1.map(String.init) ?? "1"
        guard digits.filter(\.isNumber).count <= 38,
              let amount = Decimal(string: digits, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        return Self(amount: amount, source: source, target: target, isUnitRate: match.1 == nil)
    }
}
