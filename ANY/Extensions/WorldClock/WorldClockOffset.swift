import Foundation

nonisolated enum WorldClockOffset {
    static func label(seconds: Int) -> String {
        let minutes = abs(seconds) / 60
        return String(format: "UTC%@%02d:%02d", seconds < 0 ? "-" : "+", minutes / 60, minutes % 60)
    }

    /// Accept civil offsets from UTC−12 to UTC+14, including compact and fractional forms.
    static func minutes(in query: String) -> Int? {
        var value = query.trimmingCharacters(in: .whitespaces).uppercased()
            .replacingOccurrences(of: "−", with: "-")
        let hasPrefix = value.hasPrefix("UTC") || value.hasPrefix("GMT")
        if hasPrefix {
            value = String(value.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            if value.isEmpty { return 0 }
        }
        guard let match = value.wholeMatch(of: /([+-]?)([0-9]{1,2})(?:(:?)([0-9]{2})|\.(0|00|25|5|50|75))?/),
              let hours = Int(match.2) else { return nil }
        var minutes = 0
        if let digits = match.4 {
            // A bare year or other multi-digit number should stay out of global search.
            guard hasPrefix || !match.1.isEmpty || match.3 == ":", let m = Int(digits), m < 60 else { return nil }
            minutes = m
        } else if let fraction = match.5 {
            minutes = (Int(fraction.count == 1 ? "\(fraction)0" : String(fraction)) ?? 0) * 60 / 100
        }
        let total = (hours * 60 + minutes) * (match.1 == "-" ? -1 : 1)
        return (-720...840).contains(total) ? total : nil
    }

    /// Global search only pins a clock for an explicit UTC/GMT offset. Bare hours (`8`),
    /// decimals (`5.5`), and clock times (`8:30`) stay out of that path.
    static func isPrefixedOffset(_ query: String) -> Bool {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "−", with: "-")
            .uppercased()
        return value.hasPrefix("UTC") || value.hasPrefix("GMT")
    }

    /// These are fixed offsets. Looking up PST in July must still show UTC−08:00.
    static let abbreviations: [String: [(name: String, minutes: Int)]] = [
        "CST": [("中国标准时间", 480), ("北美中部标准时间", -360), ("古巴标准时间", -300)],
        "IST": [("印度标准时间", 330), ("爱尔兰标准时间", 60), ("以色列标准时间", 120)],
        "PST": [("北美太平洋标准时间", -480)], "PDT": [("北美太平洋夏令时间", -420)],
        "EST": [("北美东部标准时间", -300)], "EDT": [("北美东部夏令时间", -240)],
        "MST": [("北美山地标准时间", -420)], "MDT": [("北美山地夏令时间", -360)],
        "CDT": [("北美中部夏令时间", -300), ("古巴夏令时间", -240)],
        "CET": [("中欧时间", 60)], "CEST": [("中欧夏令时间", 120)],
        "EET": [("东欧时间", 120)], "EEST": [("东欧夏令时间", 180)],
        "BST": [("英国夏令时间", 60), ("孟加拉国标准时间", 360)],
        "JST": [("日本标准时间", 540)], "KST": [("韩国标准时间", 540)],
        "HKT": [("香港时间", 480)], "SGT": [("新加坡时间", 480)],
        "AEST": [("澳大利亚东部标准时间", 600)], "AEDT": [("澳大利亚东部夏令时间", 660)],
        "NZST": [("新西兰标准时间", 720)], "NZDT": [("新西兰夏令时间", 780)],
    ]
}
