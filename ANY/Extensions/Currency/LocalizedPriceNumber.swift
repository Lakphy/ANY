import Foundation

/// Parses the whole unsigned amount. Validate separators before joining groups so
/// a malformed price cannot silently become a different amount.
nonisolated enum LocalizedPriceNumber {
    // A single comma in a yen or won price is a grouping mark, so ₩30,00 is incomplete.
    private static let wholeUnitCodes: Set<String> = [
        "BIF", "CLP", "DJF", "GNF", "ISK", "JPY", "KMF", "KRW", "PYG", "RWF", "UGX", "VND", "VUV", "XAF", "XOF", "XPF",
    ]
    private static let threeFractionCodes: Set<String> = ["BHD", "JOD", "KWD", "LYD", "OMR", "TND"]

    static func parse(_ text: String, currency: String, locale: Locale, integerOnly: Bool, editing: Bool = false) -> Decimal? {
        var groups: [String] = []
        var separators: [Character] = []
        var digits = ""
        var digitZero: UInt32?
        for scalar in text.unicodeScalars {
            if scalar.properties.numericType == .decimal, let digit = Character(scalar).wholeNumberValue {
                let zero = scalar.value - UInt32(digit)
                guard digitZero == nil || digitZero == zero else { return nil }
                digitZero = zero
                digits += String(digit)
                continue
            }
            switch scalar {
            case ".", ",", "٫", "٬", "⹁", "،": separators.append(Character(scalar))
            case "$" where currency == "CVE": separators.append("$")
            case " ", "\u{00A0}", "\u{2007}", "\u{2009}", "\u{202F}", "\u{3000}": separators.append(" ")
            case "'", "’": separators.append("'")
            default: return nil
            }
            groups.append(digits)
            digits = ""
        }
        groups.append(digits)
        let count = groups.reduce(0) { $0 + $1.count }
        guard (1...38).contains(count), !digits.isEmpty else { return nil }

        var fraction = ""
        if !integerOnly, let last = separators.last {
            let decimal: Bool
            if separators.contains("$") {
                guard last == "$", digits.count == 2, separators.dropLast().allSatisfy({ $0 == " " }) else { return nil }
                decimal = true
            } else if separators.contains("٫") || separators.contains("٬") {
                // Sindhi formatters pair Arabic thousands separators with an ASCII point.
                if last == ".", locale.groupingSeparator == "٬", locale.decimalSeparator == "." {
                    guard separators.dropLast().allSatisfy({ $0 == "٬" }) else { return nil }
                    decimal = true
                } else {
                    guard separators.allSatisfy({ $0 == "٫" || $0 == "٬" }) else { return nil }
                    decimal = last == "٫"
                }
            } else if separators.count > 1 {
                // In 1,234.56 and 1.234,56 the final distinct mark starts the fraction.
                decimal = (last == "." || last == ",") && last != separators.first
            } else {
                // Preserve 13,200 as a grouped price. A single point defaults to decimal
                // unless the locale groups with points and the shape fits that convention.
                let canGroup = digits.count == 3 && (1...3).contains(groups[0].count) && groups[0].first != "0"
                if editing, String(last) == locale.decimalSeparator {
                    // Manual input uses the user's decimal key, even for fractions
                    // of whole-unit currencies or a rate with three decimal places.
                    decimal = true
                } else if last == "," {
                    decimal = !wholeUnitCodes.contains(currency) && (digits.count < 3 || groups[0].first == "0" ||
                        (locale.decimalSeparator == "," && (!canGroup || threeFractionCodes.contains(currency))))
                } else {
                    let groupsWithPoints = locale.groupingSeparator == "." || ["IDR", "VND", "CLP", "PYG"].contains(currency)
                    decimal = last == "." && !(canGroup && groupsWithPoints && !threeFractionCodes.contains(currency))
                }
            }
            if decimal {
                fraction = "." + groups.removeLast()
                separators.removeLast()
            }
        }
        if let separator = separators.first {
            guard separator != "٫", separator != "$", separators.allSatisfy({ $0 == separator }),
                  groups.last?.count == 3 else { return nil }
            // Indian grouping uses two digits before the final three, e.g. 12,34,567.
            let width = separator == "," && groups.count > 2 && groups[1].count == 2 ? 2 : 3
            guard (1...width).contains(groups[0].count), groups[0].first != "0",
                  groups.dropFirst().dropLast().allSatisfy({ $0.count == width }) else { return nil }
        }
        return Decimal(string: groups.joined() + fraction, locale: Locale(identifier: "en_US_POSIX"))
    }
}
