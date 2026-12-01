import Foundation

/// Physical quantities for the calculator: everyday measures plus the conversions named in the
/// Raycast calculator manual (length, mass, volume, time, temperature, power, data, pace, notes).
enum CalculatorQuantities {
    struct Statement: Equatable {
        var value: Double
        var label: String
        var swapQuery: String?
        var isPercent: Bool
    }

    static func statement(in text: String, pixelsPerRem: Double, ppi: Double?) -> Statement? {
        var parser = Parser(text: text, pixelsPerRem: pixelsPerRem, ppi: ppi)
        return parser.parseStatement()
    }

    static func measure(in text: String, pixelsPerRem: Double) -> Measure? {
        var parser = Parser(text: text, pixelsPerRem: pixelsPerRem, ppi: nil)
        guard let measure = parser.parseSum(), parser.isAtEnd() else { return nil }
        return measure
    }

    struct Measure {
        var magnitude: Double
        var dim: Dim
        var kind: Kind
        var symbol: String
        var coefficient: Double?
        var alias: String?
        var word: String?
        var plural: String?
        var hasOperator: Bool
        var hasDivision: Bool

        func labeled(_ value: Double) -> String {
            if hasDivision || symbol.contains("*") || symbol.contains("/") || symbol.contains("^") {
                return symbol
            }
            if let word {
                let many = plural ?? word + "s"
                return abs(value - 1) < 1e-9 ? word : many
            }
            return symbol
        }
    }

    enum Kind: Equatable {
        case linear
        case temperature(TempScale)
        case decibelMilliwatt
    }

    struct TempScale: Equatable {
        var factor: Double
        var offset: Double
        var symbol: String
    }

    struct Dim: Equatable {
        var l = 0
        var m = 0
        var t = 0
        var i = 0
        var p = 0

        static let zero = Dim()
        static let length = Dim(l: 1)
        static let mass = Dim(m: 1)
        static let time = Dim(t: 1)
        static let info = Dim(i: 1)
        static let pixel = Dim(p: 1)
        static let volume = Dim(l: 3)
        static let speed = Dim(l: 1, t: -1)
        static let pace = Dim(l: -1, t: 1)
        static let force = Dim(l: 1, m: 1, t: -2)
        static let power = Dim(l: 2, m: 1, t: -3)
        static let frequency = Dim(t: -1)
        static let flow = Dim(l: 3, t: -1)
        static let dataRate = Dim(i: 1, t: -1)

        static func * (lhs: Dim, rhs: Dim) -> Dim {
            Dim(l: lhs.l + rhs.l, m: lhs.m + rhs.m, t: lhs.t + rhs.t, i: lhs.i + rhs.i, p: lhs.p + rhs.p)
        }

        static func / (lhs: Dim, rhs: Dim) -> Dim {
            Dim(l: lhs.l - rhs.l, m: lhs.m - rhs.m, t: lhs.t - rhs.t, i: lhs.i - rhs.i, p: lhs.p - rhs.p)
        }

        func raised(to n: Int) -> Dim {
            Dim(l: l * n, m: m * n, t: t * n, i: i * n, p: p * n)
        }

        var inverted: Dim { Dim(l: -l, m: -m, t: -t, i: -i, p: -p) }
        var isEmpty: Bool { self == .zero }
    }

    private struct UnitDef {
        var symbol: String
        var word: String?
        var plural: String?
        var si: Double
        var dim: Dim
        var thermal: TempScale?
        var decibel = false
        var rem = false
    }

    private enum Entry {
        case unit(UnitDef)
        case constant(Measure)
    }

    private static let foot = 0.3048
    private static let fiveNinths = 5.0 / 9.0

    private static let entries: [(String, Entry)] = {
        var list: [(String, Entry)] = []
        func add(_ aliases: String, _ def: UnitDef) {
            for alias in aliases.split(separator: "|") {
                list.append((String(alias), .unit(def)))
            }
        }
        let celsius = TempScale(factor: 1, offset: 273.15, symbol: "°C")
        let fahrenheit = TempScale(factor: fiveNinths, offset: 273.15 - 32.0 * fiveNinths, symbol: "°F")
        let kelvin = TempScale(factor: 1, offset: 0, symbol: "K")
        let rankine = TempScale(factor: fiveNinths, offset: 0, symbol: "°R")

        add("meters|meter|metres|metre|m", UnitDef(symbol: "m", si: 1, dim: .length))
        add("kilometers|kilometer|kilometres|kilometre|km", UnitDef(symbol: "km", si: 1000, dim: .length))
        add("centimeters|centimeter|centimetres|centimetre|cm", UnitDef(symbol: "cm", si: 0.01, dim: .length))
        add("millimeters|millimeter|millimetres|millimetre|mm", UnitDef(symbol: "mm", si: 0.001, dim: .length))
        add("inches|inch|in", UnitDef(symbol: "in", si: foot / 12.0, dim: .length))
        add("feet|foot|ft", UnitDef(symbol: "ft", si: foot, dim: .length))
        add("yards|yard|yd", UnitDef(symbol: "yd", word: "yard", plural: "yards", si: 3.0 * foot, dim: .length))
        add("miles|mile|mi", UnitDef(symbol: "mi", word: "mile", plural: "miles", si: 5280.0 * foot, dim: .length))
        add("nautical miles|nautical mile|nmi", UnitDef(symbol: "nmi", si: 1852, dim: .length))
        add("chains|chain", UnitDef(symbol: "chain", word: "chain", plural: "chains", si: 66.0 * foot, dim: .length))
        add("astronomical units|astronomical unit|au", UnitDef(symbol: "au", si: 149_597_870_700, dim: .length))

        add("kilograms|kilogram|kg", UnitDef(symbol: "kg", si: 1, dim: .mass))
        add("grams|gram|g", UnitDef(symbol: "g", si: 0.001, dim: .mass))
        add("milligrams|milligram|mg", UnitDef(symbol: "mg", si: 1e-6, dim: .mass))
        add("pounds|pound|lbs|lb", UnitDef(symbol: "lb", si: 0.45359237, dim: .mass))
        add("ounces|ounce|oz", UnitDef(symbol: "oz", si: 0.028349523125, dim: .mass))
        add("metric tons|metric ton|tonnes|tonne", UnitDef(symbol: "t", si: 1000, dim: .mass))

        add("cubic meters|cubic meter|m3", UnitDef(symbol: "m^3", si: 1, dim: .volume))
        add("liters|liter|litres|litre|l", UnitDef(symbol: "L", si: 0.001, dim: .volume))
        add("milliliters|milliliter|millilitres|millilitre|ml", UnitDef(symbol: "mL", si: 1e-6, dim: .volume))
        add("us gallons|us gallon|gallons|gallon|gal", UnitDef(symbol: "gal", si: 0.003785411784, dim: .volume))
        add("us legal cup|legal cup", UnitDef(symbol: "legal cup", si: 0.00024, dim: .volume))

        add("seconds|second|secs|sec|s", UnitDef(symbol: "s", word: "second", plural: "seconds", si: 1, dim: .time))
        add("milliseconds|millisecond|ms", UnitDef(symbol: "ms", si: 0.001, dim: .time))
        add("minutes|minute|mins|min", UnitDef(symbol: "min", word: "minute", plural: "minutes", si: 60, dim: .time))
        add("hours|hour|hrs|hr|h", UnitDef(symbol: "h", word: "hour", plural: "hours", si: 3600, dim: .time))
        add("days|day", UnitDef(symbol: "day", word: "day", plural: "days", si: 86_400, dim: .time))
        add("weeks|week", UnitDef(symbol: "week", word: "week", plural: "weeks", si: 604_800, dim: .time))
        add("fortnights|fortnight", UnitDef(symbol: "fortnight", word: "fortnight", plural: "fortnights", si: 1_209_600, dim: .time))
        add("years|year", UnitDef(symbol: "year", word: "year", plural: "years", si: 365.25 * 86_400.0, dim: .time))

        add("bits|bit", UnitDef(symbol: "bit", word: "bit", plural: "bits", si: 1, dim: .info))
        add("nibbles|nibble", UnitDef(symbol: "nibble", word: "nibble", plural: "nibbles", si: 4, dim: .info))
        add("bytes|byte", UnitDef(symbol: "B", word: "byte", plural: "bytes", si: 8, dim: .info))
        add("kilobytes|kilobyte|kb", UnitDef(symbol: "kB", si: 8_000, dim: .info))
        add("megabytes|megabyte|mb", UnitDef(symbol: "MB", si: 8_000_000, dim: .info))
        add("gigabytes|gigabyte|gb", UnitDef(symbol: "GB", si: 8_000_000_000, dim: .info))
        add("terabytes|terabyte|tb", UnitDef(symbol: "TB", si: 8_000_000_000_000, dim: .info))
        add("kibibytes|kibibyte|kib", UnitDef(symbol: "KiB", si: 8.0 * 1024.0, dim: .info))
        add("mebibytes|mebibyte|mib", UnitDef(symbol: "MiB", si: 8.0 * 1024.0 * 1024.0, dim: .info))
        add("gibibytes|gibibyte|gib", UnitDef(symbol: "GiB", si: 8.0 * pow(1024.0, 3.0), dim: .info))
        add("tebibytes|tebibyte|tib", UnitDef(symbol: "TiB", si: 8.0 * pow(1024.0, 4.0), dim: .info))
        add("kilobits per second|kbps", UnitDef(symbol: "kbps", si: 1e3, dim: .dataRate))
        add("megabits per second|mbps", UnitDef(symbol: "Mbps", si: 1e6, dim: .dataRate))
        add("gigabits per second|gbps", UnitDef(symbol: "Gbps", si: 1e9, dim: .dataRate))
        add("terabits per second|tbps", UnitDef(symbol: "Tbps", si: 1e12, dim: .dataRate))

        add("celsius|centigrade|°c|c", UnitDef(symbol: "°C", si: 1, dim: .zero, thermal: celsius))
        add("fahrenheit|°f|f", UnitDef(symbol: "°F", si: 1, dim: .zero, thermal: fahrenheit))
        add("kelvin|k", UnitDef(symbol: "K", si: 1, dim: .zero, thermal: kelvin))
        add("rankine", UnitDef(symbol: "°R", si: 1, dim: .zero, thermal: rankine))

        add("watts|watt|w", UnitDef(symbol: "W", si: 1, dim: .power))
        add("kilowatts|kilowatt|kw", UnitDef(symbol: "kW", si: 1000, dim: .power))
        add("dbm", UnitDef(symbol: "dBm", si: 1, dim: .power, decibel: true))
        add("newtons|newton|n", UnitDef(symbol: "N", si: 1, dim: .force))
        add("hertz|hz", UnitDef(symbol: "Hz", si: 1, dim: .frequency))
        add("kilohertz|khz", UnitDef(symbol: "kHz", si: 1e3, dim: .frequency))
        add("megahertz|mhz", UnitDef(symbol: "MHz", si: 1e6, dim: .frequency))
        add("miles per hour|mph", UnitDef(symbol: "mph", si: (5280.0 * foot) / 3600.0, dim: .speed))
        add("kmh|kph", UnitDef(symbol: "km/h", si: 1000.0 / 3600.0, dim: .speed))
        add("knots|knot", UnitDef(symbol: "kn", si: 1852.0 / 3600.0, dim: .speed))
        add("gallons per minute|gallon per minute|gpm", UnitDef(symbol: "gpm", si: 0.003785411784 / 60.0, dim: .flow))
        add("pixels|pixel|px", UnitDef(symbol: "px", si: 1, dim: .pixel))
        add("rem|em", UnitDef(symbol: "rem", si: 16, dim: .pixel, rem: true))

        let light = Measure(
            magnitude: 299_792_458, dim: .speed, kind: .linear, symbol: "c", coefficient: nil,
            alias: "speed of light", word: nil, plural: nil, hasOperator: false, hasDivision: false
        )
        list.append(("speed of light", .constant(light)))
        return list.sorted { $0.0.count > $1.0.count }
    }()

    private struct Parser {
        let text: String
        var index: String.Index
        let pixelsPerRem: Double
        let ppi: Double?

        init(text: String, pixelsPerRem: Double, ppi: Double?) {
            self.text = text
            self.index = text.startIndex
            self.pixelsPerRem = pixelsPerRem
            self.ppi = ppi
        }

        private var peek: Character? { index < text.endIndex ? text[index] : nil }

        private mutating func skipSpace() {
            while let c = peek, c.isWhitespace { index = text.index(after: index) }
        }

        mutating func isAtEnd() -> Bool {
            skipSpace()
            return index >= text.endIndex
        }

        private func isWord(_ c: Character) -> Bool { c.isLetter || c.isNumber }

        mutating func parseStatement() -> Statement? {
            guard let lhs = parseSum() else { return nil }
            if let keyword = consumeKeyword(["into", "in", "to", "as"]) {
                if consumeOperator("%") {
                    guard keyword == "as" || keyword == "in", consumeKeyword(["of"]),
                          let rhs = parseSum(), isAtEnd(),
                          let value = percent(lhs, of: rhs) else { return nil }
                    return Statement(value: value, label: "%", swapQuery: nil, isPercent: true)
                }
                guard let rhs = parseSum(), isAtEnd(), let value = convert(lhs, to: rhs) else { return nil }
                let label = rhs.labeled(value)
                return Statement(value: value, label: label, swapQuery: swap(lhs, rhs, value: value), isPercent: false)
            }
            if let inches = implicitInches(lhs) { return inches }
            guard isAtEnd(), lhs.hasOperator, !lhs.hasDivision, let coefficient = lhs.coefficient, !lhs.symbol.isEmpty else {
                return nil
            }
            return Statement(value: coefficient, label: lhs.symbol, swapQuery: nil, isPercent: false)
        }

        /// `10 in m` uses the inch abbreviation as the conversion word. A second `in` (`10 in in m`)
        /// is already consumed as the keyword above.
        private mutating func implicitInches(_ lhs: Measure) -> Statement? {
            guard lhs.alias == "in", !lhs.hasOperator, !lhs.hasDivision else { return nil }
            let saved = index
            guard let rhs = parseSum(), isAtEnd(),
                  let coefficient = rhs.coefficient, coefficient == 1, rhs.alias != nil,
                  !rhs.hasOperator, !rhs.hasDivision,
                  let value = convert(lhs, to: rhs) else {
                index = saved
                return nil
            }
            var source = lhs
            source.alias = "inches"
            return Statement(value: value, label: rhs.labeled(value), swapQuery: swap(source, rhs, value: value), isPercent: false)
        }

        private func percent(_ lhs: Measure, of rhs: Measure) -> Double? {
            guard lhs.kind == .linear, rhs.kind == .linear, lhs.dim == rhs.dim, rhs.magnitude != 0 else { return nil }
            return lhs.magnitude / rhs.magnitude * 100
        }

        private func convert(_ source: Measure, to target: Measure) -> Double? {
            if case .temperature(let from) = source.kind, case .temperature(let to) = target.kind {
                let kelvin = source.magnitude * from.factor + from.offset
                return (kelvin - to.offset) / to.factor
            }
            if source.kind == .decibelMilliwatt, target.kind == .linear, target.dim == .power, target.magnitude != 0 {
                return pow(10.0, (source.magnitude - 30.0) / 10.0) / target.magnitude
            }
            if target.kind == .decibelMilliwatt, source.kind == .linear, source.dim == .power, source.magnitude > 0 {
                return 10.0 * log10(source.magnitude) + 30.0
            }
            guard source.kind == .linear, target.kind == .linear, target.magnitude != 0 else { return nil }
            if source.dim.isEmpty, target.dim.isEmpty { return nil }
            if source.dim == target.dim { return source.magnitude / target.magnitude }
            if source.dim == target.dim.inverted, source.magnitude != 0 {
                return 1.0 / (source.magnitude * target.magnitude)
            }
            return bridgePixels(source, target)
        }

        private func bridgePixels(_ source: Measure, _ target: Measure) -> Double? {
            guard let ppi, ppi > 0 else { return nil }
            let metersPerPixel = 0.0254 / ppi
            if source.dim == .pixel, target.dim == .length, target.magnitude != 0 {
                return (source.magnitude * metersPerPixel) / target.magnitude
            }
            if source.dim == .length, target.dim == .pixel, target.magnitude != 0 {
                return (source.magnitude / metersPerPixel) / target.magnitude
            }
            return nil
        }

        private func swap(_ lhs: Measure, _ rhs: Measure, value: Double) -> String? {
            guard let sourceAlias = lhs.alias, lhs.coefficient != nil, !lhs.hasOperator, !lhs.hasDivision,
                  let targetAlias = rhs.alias, rhs.coefficient != nil, !rhs.hasOperator, !rhs.hasDivision else { return nil }
            let number = Self.format(value)
            var query = "\(number) \(targetAlias) in \(sourceAlias)"
            if let ppi { query += " at \(Self.format(ppi)) ppi" }
            return query
        }

        private static func format(_ value: Double) -> String {
            let scale = pow(10.0, 10)
            let rounded = (value * scale).rounded() / scale
            let formatter = NumberFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.numberStyle = .decimal
            formatter.maximumFractionDigits = 10
            formatter.minimumFractionDigits = 0
            formatter.usesGroupingSeparator = false
            return formatter.string(from: NSNumber(value: rounded)) ?? String(rounded)
        }

        private mutating func parseSum() -> Measure? {
            guard var lhs = parseProduct() else { return nil }
            while true {
                if consumeOperator("+") {
                    guard let rhs = parseProduct(), let sum = combine(lhs, rhs, adding: true) else { return nil }
                    lhs = sum
                } else if consumeOperator("-") {
                    guard let rhs = parseProduct(), let diff = combine(lhs, rhs, adding: false) else { return nil }
                    lhs = diff
                } else if nextIsNumber() {
                    guard let rhs = parseProduct(), let sum = combine(lhs, rhs, adding: true) else { return nil }
                    lhs = sum
                } else {
                    break
                }
            }
            return lhs
        }

        private func combine(_ lhs: Measure, _ rhs: Measure, adding: Bool) -> Measure? {
            guard lhs.kind == .linear, rhs.kind == .linear, lhs.dim == rhs.dim else { return nil }
            var result = lhs
            result.magnitude = adding ? lhs.magnitude + rhs.magnitude : lhs.magnitude - rhs.magnitude
            result.coefficient = nil
            result.alias = nil
            result.word = nil
            result.hasOperator = true
            return result
        }

        private mutating func parseProduct() -> Measure? {
            guard var lhs = parseUnary() else { return nil }
            while true {
                if consumeOperator("*") {
                    guard let rhs = parseUnary(), let product = multiply(lhs, rhs) else { return nil }
                    lhs = product
                } else if consumeOperator("/") {
                    guard let rhs = parseUnary(), let quotient = divide(lhs, rhs) else { return nil }
                    lhs = quotient
                } else {
                    break
                }
            }
            return lhs
        }

        private func multiply(_ lhs: Measure, _ rhs: Measure) -> Measure? {
            guard lhs.kind == .linear, rhs.kind == .linear else { return nil }
            return Measure(
                magnitude: lhs.magnitude * rhs.magnitude,
                dim: lhs.dim * rhs.dim,
                kind: .linear,
                symbol: join(lhs.symbol, "*", rhs.symbol),
                coefficient: lhs.coefficient.flatMap { left in rhs.coefficient.map { left * $0 } },
                alias: nil, word: nil, plural: nil,
                hasOperator: true,
                hasDivision: lhs.hasDivision || rhs.hasDivision
            )
        }

        private func divide(_ lhs: Measure, _ rhs: Measure) -> Measure? {
            guard lhs.kind == .linear, rhs.kind == .linear, rhs.magnitude != 0 else { return nil }
            return Measure(
                magnitude: lhs.magnitude / rhs.magnitude,
                dim: lhs.dim / rhs.dim,
                kind: .linear,
                symbol: join(lhs.symbol, "/", rhs.symbol),
                coefficient: lhs.coefficient.flatMap { left in rhs.coefficient.map { left / $0 } },
                alias: nil, word: nil, plural: nil,
                hasOperator: true,
                hasDivision: true
            )
        }

        private func join(_ lhs: String, _ op: String, _ rhs: String) -> String {
            if lhs.isEmpty { return rhs }
            if rhs.isEmpty { return lhs }
            if op == "*" { return "\(lhs)*\(rhs)" }
            if rhs.contains("*") || rhs.contains("/") { return "\(lhs)/(\(rhs))" }
            return "\(lhs)/\(rhs)"
        }

        private mutating func parseUnary() -> Measure? {
            if consumeOperator("+") { return parseUnary() }
            if consumeOperator("-") {
                guard var value = parseUnary(), value.kind == .linear else { return nil }
                value.magnitude = -value.magnitude
                if let coefficient = value.coefficient { value.coefficient = -coefficient }
                return value
            }
            guard var atom = parseAtom() else { return nil }
            if consumeOperator("^") {
                guard let exp = readInt(maxDigits: 2), (0...8).contains(exp), let raised = power(atom, exp) else { return nil }
                atom = raised
            }
            return atom
        }

        private func power(_ base: Measure, _ exp: Int) -> Measure? {
            guard base.kind == .linear else { return nil }
            let symbol = (base.symbol.contains("*") || base.symbol.contains("/")) ? "(\(base.symbol))^\(exp)" : "\(base.symbol)^\(exp)"
            return Measure(
                magnitude: pow(base.magnitude, Double(exp)),
                dim: base.dim.raised(to: exp),
                kind: .linear,
                symbol: symbol,
                coefficient: base.coefficient == 1 ? 1 : nil,
                alias: nil, word: nil, plural: nil,
                hasOperator: true,
                hasDivision: base.hasDivision
            )
        }

        private mutating func parseAtom() -> Measure? {
            if consumeOperator("(") {
                guard let inner = parseSum(), consumeOperator(")") else { return nil }
                return inner
            }
            if let numeric = readNumeric() {
                switch numeric {
                case .number(let value):
                    if let unit = parseEntry() { return scale(value, unit) }
                    return number(value)
                case .feetInches(let feet, let inches):
                    return Measure(
                        magnitude: feet * CalculatorQuantities.foot + inches * CalculatorQuantities.foot / 12.0,
                        dim: .length, kind: .linear, symbol: "ft", coefficient: nil, alias: nil,
                        word: nil, plural: nil, hasOperator: true, hasDivision: false
                    )
                case .sexagesimal(let major, let minor, let second):
                    return parsePace(major: major, minor: minor, second: second)
                }
            }
            return parseEntry() ?? parseNote()
        }

        private func number(_ value: Double) -> Measure {
            Measure(
                magnitude: value, dim: .zero, kind: .linear, symbol: "", coefficient: value, alias: nil,
                word: nil, plural: nil, hasOperator: false, hasDivision: false
            )
        }

        private func scale(_ value: Double, _ unit: Measure) -> Measure {
            var scaled = unit
            scaled.magnitude *= value
            if let coefficient = unit.coefficient { scaled.coefficient = coefficient * value }
            return scaled
        }

        private mutating func parsePace(major: Int, minor: Int, second: Int) -> Measure? {
            let saved = index
            guard let time = parseEntry(), time.dim == .time, time.word == "minute",
                  consumeOperator("/"),
                  let length = parseEntry(), length.dim == .length, length.magnitude != 0 else {
                index = saved
                return nil
            }
            let seconds = Double(major * 60 + minor + second)
            return Measure(
                magnitude: seconds / length.magnitude,
                dim: .pace, kind: .linear, symbol: "min/\(length.symbol)", coefficient: nil, alias: nil,
                word: nil, plural: nil, hasOperator: true, hasDivision: true
            )
        }

        private mutating func parseEntry() -> Measure? {
            let saved = index
            skipSpace()
            let rest = text[index...]
            for (alias, entry) in CalculatorQuantities.entries {
                guard rest.hasPrefix(alias) else { continue }
                let after = text.index(index, offsetBy: alias.count)
                if after < text.endIndex, isWord(text[after]) { continue }
                index = after
                switch entry {
                case .unit(let def):
                    return measure(def, alias: alias)
                case .constant(let constant):
                    return constant
                }
            }
            index = saved
            return nil
        }

        private func measure(_ def: UnitDef, alias: String) -> Measure {
            if let thermal = def.thermal {
                return Measure(
                    magnitude: 1, dim: .zero, kind: .temperature(thermal), symbol: thermal.symbol,
                    coefficient: 1, alias: alias, word: nil, plural: nil, hasOperator: false, hasDivision: false
                )
            }
            if def.decibel {
                return Measure(
                    magnitude: 1, dim: .power, kind: .decibelMilliwatt, symbol: "dBm",
                    coefficient: 1, alias: alias, word: nil, plural: nil, hasOperator: false, hasDivision: false
                )
            }
            let si = def.rem ? pixelsPerRem : def.si
            let symbol = def.rem && alias == "em" ? "em" : def.symbol
            return Measure(
                magnitude: si, dim: def.dim, kind: .linear, symbol: symbol, coefficient: 1, alias: alias,
                word: def.word, plural: def.plural, hasOperator: false, hasDivision: false
            )
        }

        private mutating func parseNote() -> Measure? {
            let saved = index
            skipSpace()
            guard let letter = peek, "abcdefg".contains(letter) else { return nil }
            index = text.index(after: index)
            var accidental = 0
            if peek == "#" || peek == "b" {
                accidental = peek == "#" ? 1 : -1
                index = text.index(after: index)
            }
            var sign = 1
            if peek == "-" {
                sign = -1
                index = text.index(after: index)
            }
            var digits = ""
            while let digit = peek, digit.isNumber, digits.count < 2 {
                digits.append(digit)
                index = text.index(after: index)
            }
            guard let octaveAbs = Int(digits) else { index = saved; return nil }
            if let next = peek, isWord(next) { index = saved; return nil }
            let semis = ["c": 0, "d": 2, "e": 4, "f": 5, "g": 7, "a": 9, "b": 11]
            guard let base = semis[String(letter)] else { index = saved; return nil }
            let midi = (sign * octaveAbs + 1) * 12 + base + accidental
            let hz = 440.0 * pow(2.0, Double(midi - 69) / 12.0)
            return Measure(
                magnitude: hz, dim: .frequency, kind: .linear, symbol: "Hz", coefficient: nil, alias: nil,
                word: nil, plural: nil, hasOperator: false, hasDivision: false
            )
        }

        private enum Numeric {
            case number(Double)
            case feetInches(feet: Double, inches: Double)
            case sexagesimal(major: Int, minor: Int, second: Int)
        }

        private mutating func readNumeric() -> Numeric? {
            let saved = index
            skipSpace()
            guard let c = peek, c.isNumber || c == "." else { index = saved; return nil }
            var literal = ""
            while let c = peek, c.isNumber || c == "," || c == "." {
                literal.append(c)
                index = text.index(after: index)
            }
            let plain = literal.replacingOccurrences(of: ",", with: "")
            guard let value = Double(plain) else { index = saved; return nil }

            if peek == "'" {
                index = text.index(after: index)
                skipSpace()
                let inches = readPlainNumber() ?? 0
                skipSpace()
                if peek == "\"" { index = text.index(after: index) }
                return .feetInches(feet: value, inches: inches)
            }

            if peek == ":", plain.allSatisfy(\.isNumber), let major = Int(plain), (0...99).contains(major) {
                let afterColon = index
                index = text.index(after: index)
                guard let minor = readInt(maxDigits: 2), (0...59).contains(minor) else { index = saved; return nil }
                var second = 0
                if peek == ":" {
                    index = text.index(after: index)
                    guard let sec = readInt(maxDigits: 2), (0...59).contains(sec) else { index = saved; return nil }
                    second = sec
                }
                if peek == "a" || peek == "p" {
                    index = saved
                    _ = afterColon
                    return nil
                }
                return .sexagesimal(major: major, minor: minor, second: second)
            }
            return .number(value)
        }

        private mutating func readPlainNumber() -> Double? {
            guard let c = peek, c.isNumber || c == "." else { return nil }
            var literal = ""
            while let c = peek, c.isNumber || c == "." {
                literal.append(c)
                index = text.index(after: index)
            }
            return Double(literal)
        }

        private mutating func readInt(maxDigits: Int) -> Int? {
            var digits = ""
            while let c = peek, c.isNumber, digits.count < maxDigits {
                digits.append(c)
                index = text.index(after: index)
            }
            return Int(digits)
        }

        private mutating func nextIsNumber() -> Bool {
            let saved = index
            skipSpace()
            let isNumber = peek?.isNumber == true
            index = saved
            return isNumber
        }

        @discardableResult
        private mutating func consumeOperator(_ op: Character) -> Bool {
            let saved = index
            skipSpace()
            guard peek == op else { index = saved; return false }
            index = text.index(after: index)
            return true
        }

        private mutating func consumeKeyword(_ options: [String]) -> String? {
            let saved = index
            skipSpace()
            let rest = text[index...]
            for option in options.sorted(by: { $0.count > $1.count }) {
                guard rest.hasPrefix(option) else { continue }
                let after = text.index(index, offsetBy: option.count)
                if after < text.endIndex, isWord(text[after]) { continue }
                index = after
                return option
            }
            index = saved
            return nil
        }
    }
}
