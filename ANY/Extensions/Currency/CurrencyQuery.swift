import Foundation

nonisolated struct CurrencyQuery: Hashable, Sendable {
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
    static let knownCodes = Set(codes)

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

    // The first lookup may build the multilingual name index. Keep it off the UI thread.
    @concurrent static func recognize(_ text: String) async -> Self? {
        parse(text)
    }

    static func parse(_ text: String, locale: Locale = .autoupdatingCurrent) -> Self? {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, input.utf8.count <= 256, !input.contains(where: \.isNewline) else { return nil }
        // Currency formatters add direction marks around Arabic amounts. Do not strip arbitrary
        // punctuation or whitespace between digits: it must still pass the grouping checks.
        var normalized = CurrencyMarkers.normalized(input)
            .replacingOccurrences(of: "−", with: "-")
        if normalized.hasSuffix("-"), locale.identifier == "fy_NL" {
            normalized = "-" + normalized.dropLast()
        }
        // These currency symbols contain the same slash used for a conversion target.
        let signPrefix = normalized.prefix(while: { $0 == "-" || $0 == "+" })
        let unsigned = normalized.dropFirst(signPrefix.count)
        for (symbol, code) in [("S/.", "PEN"), ("S/", "PEN"), ("B/.", "PAB")] where unsigned.hasPrefix(symbol) {
            let rest = unsigned.dropFirst(symbol.count)
            guard let next = rest.first, next.isWhitespace || isDigit(next) else { return nil }
            normalized = String(signPrefix) + code + rest
            break
        }
        let hasSlashEnding = normalized.hasSuffix("/-")
        if hasSlashEnding {
            normalized.removeLast(2)
            guard !normalized.contains("/"), normalized.last.map(isDigit) == true else { return nil }
        }
        let parts = normalized.components(separatedBy: "/").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count <= 2 else { return nil }
        // The slash makes ISO intent explicit even for codes such as RUB and TRY.
        let target = parts.count == 2 ? CurrencyMarkers.code(for: parts[1], locale: locale, inPair: true) : nil
        guard parts.count == 1 || target != nil else { return nil }

        let expression = parts[0]
        guard expression.contains(where: isDigit) else {
            guard let target, let source = CurrencyMarkers.code(for: expression, locale: locale, inPair: true) else { return nil }
            return Self(amount: 1, source: source, target: target, isUnitRate: true)
        }

        let price = PriceTaxLabel.stripping(from: expression)
        guard let first = price.firstIndex(where: isDigit), let last = price.lastIndex(where: isDigit) else { return nil }
        var prefix = price[..<first].trimmingCharacters(in: .whitespaces)
        var suffix = price[price.index(after: last)...].trimmingCharacters(in: .whitespaces)
        var number = String(price[first...last])

        // Accounting negatives and signed amounts may have only one sign, before the
        // currency marker or directly before the number (e.g. -€12, €-12, or (€12)).
        var sign: Character?
        if prefix.first == "(", suffix.last == ")" {
            sign = "-"
            prefix = prefix.dropFirst().trimmingCharacters(in: .whitespaces)
            suffix = suffix.dropLast().trimmingCharacters(in: .whitespaces)
        }
        if let mark = prefix.first, mark == "-" || mark == "+" {
            guard sign == nil else { return nil }
            sign = mark
            prefix = prefix.dropFirst().trimmingCharacters(in: .whitespaces)
        }
        if let mark = prefix.last, ".,٫".contains(mark), !CurrencyMarkers.isDottedSymbol(prefix, locale: locale) {
            guard price[..<first].last == mark else { return nil }
            number.insert(mark, at: number.startIndex)
            prefix.removeLast()
        }
        if let mark = prefix.last, mark == "-" || mark == "+" {
            guard sign == nil else { return nil }
            sign = mark
            prefix = prefix.dropLast().trimmingCharacters(in: .whitespaces)
        }

        let hasZeroFraction = [".–", ".-", ",–", ",-"].contains(where: suffix.hasPrefix)
        if hasZeroFraction, let mark = suffix.first {
            guard !hasSlashEnding, !number.contains(mark) else { return nil }
            suffix = suffix.dropFirst(2).trimmingCharacters(in: .whitespaces)
        }
        // Cabo Verde's formatter uses a zero-width prefix and a dollar sign as the
        // decimal mark. Require the local currency and exactly two centavo digits.
        if number.contains("$"), locale.currency?.identifier == "CVE", prefix.isEmpty, suffix.isEmpty {
            prefix = "CVE"
        }
        guard let source = CurrencyMarkers.source(prefix: prefix, suffix: suffix, price: expression, locale: locale,
                                                 inPair: target != nil),
              let amount = LocalizedPriceNumber.parse(number, currency: source, locale: locale,
                                                      integerOnly: hasZeroFraction || hasSlashEnding) else { return nil }
        return Self(amount: sign == "-" ? -amount : amount, source: source, target: target, isUnitRate: false)
    }

    private static func isDigit(_ character: Character) -> Bool {
        character.unicodeScalars.first?.properties.numericType == .decimal
    }
}
