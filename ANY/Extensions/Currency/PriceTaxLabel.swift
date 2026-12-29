import Foundation

/// A tax label describes the quoted price. It never changes the amount or starts a tax calculation.
nonisolated enum PriceTaxLabel {
    // These labels can directly follow a currency marker. Prefer 不含税 to its shorter suffix 含税.
    private static let attached = [
        "含税", "含稅", "不含税", "不含稅", "未含税", "未含稅", "已含税", "已含稅", "未税", "未稅",
        "税込", "税込み", "消費税込", "消費税込み", "税別", "税抜", "税抜き",
    ].sorted { $0.count > $1.count }

    private static let labels = Set(attached + [
        "부가세 포함", "부가세포함", "부가세 별도", "부가세별도", "부가세 미포함", "부가세 제외",
        "부가가치세 포함", "부가가치세 별도", "세금 포함", "세금 별도", "vat 포함", "vat 별도",
        "tax included", "tax excluded", "taxes included", "taxes excluded", "including tax", "excluding tax",
        "incl. tax", "incl tax", "excl. tax", "excl tax", "tax incl.", "tax excl.", "including taxes", "excluding taxes",
        "incl. vat", "incl.vat", "incl vat", "excl. vat", "excl.vat", "excl vat", "vat incl.", "vat excl.",
        "vat included", "vat excluded", "including vat", "excluding vat", "ex vat", "incl. gst", "excl. gst",
        "gst included", "gst excluded", "inclusive of all taxes", "inclusive of gst", "inclusive of vat",
        "ttc", "tva incluse", "tva comprise", "hors taxes", "toutes taxes comprises", "taxes incluses",
        "inkl. mwst.", "inkl.mwst.", "inkl. mwst", "inkl mwst", "zzgl. mwst.", "zzgl. mwst", "inkl. ust.", "inklusive mehrwertsteuer",
        "iva incluido", "iva incluida", "iva incl.", "iva no incluido", "con iva", "sin iva",
        "iva inclusa", "iva esclusa", "iva incluído", "iva incluída", "com iva", "sem iva", "impostos incluídos",
        "incl. btw", "incl btw", "inclusief btw", "excl. btw", "excl btw", "exclusief btw",
        "inkl. moms", "exkl. moms", "ekskl. moms", "inkl. mva", "ekskl. mva", "z vat", "bez vat",
        "с ндс", "без ндс", "включая ндс", "ндс включён", "ндс включен", "kdv dahil", "kdv hariç",
        "شامل الضريبة", "غير شامل الضريبة", "شامل ضريبة القيمة المضافة", "غير شامل ضريبة القيمة المضافة",
        "รวมภาษี", "ไม่รวมภาษี", "đã bao gồm thuế", "chưa bao gồm thuế", "termasuk pajak", "belum termasuk pajak",
    ])
    private static let maxWords = labels.map { $0.split(separator: " ").count }.max() ?? 0

    static func stripping(from text: String) -> String {
        guard text.last?.isNumber != true, !text.contains(where: \.isNewline) else { return text }
        if text.last == ")", let start = text.lastIndex(of: "(") {
            let label = text[start...].dropFirst().dropLast()
            guard accepts(label) else { return text }
            return text[..<start].trimmingCharacters(in: .whitespaces)
        }
        guard !text.contains("("), !text.contains(")") else { return text }
        if let label = attached.first(where: text.hasSuffix) {
            return text.dropLast(label.count).trimmingCharacters(in: .whitespaces)
        }
        // Without parentheses other labels must begin at a word boundary.
        let words = text.split(whereSeparator: \.isWhitespace)
        for word in words.dropFirst().suffix(maxWords) where accepts(text[word.startIndex...]) {
            return text[..<word.startIndex].trimmingCharacters(in: .whitespaces)
        }
        return text
    }

    private static func accepts(_ label: Substring) -> Bool {
        labels.contains(label.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased())
    }
}
