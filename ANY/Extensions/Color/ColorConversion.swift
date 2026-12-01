import Darwin
import Foundation

/// A color typed in root search, kept as unclamped sRGB so Lab and OKLab round-trip.
/// Hex, RGB, HSL, and HWB text clip each channel into 0...1, the same clip the swatch draws.
struct ColorValue: Equatable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double
    /// The notation the query used. The card highlights this row.
    var format: ColorFormat

    var showsAlpha: Bool { alpha < 1 - 1e-8 }

    func string(as format: ColorFormat) -> String {
        let red = clipped(self.red)
        let green = clipped(self.green)
        let blue = clipped(self.blue)
        switch format {
        case .hex:
            return hexString()
        case .rgb:
            return functional("rgb", channels: [scaledByte(red), scaledByte(green), scaledByte(blue)], commas: true)
        case .hsl:
            let hsl = ColorConversion.rgbToHSL(red: red, green: green, blue: blue)
            return functional("hsl", channels: [ColorConversion.formatHue(hsl.h), ColorConversion.formatPercent(hsl.s), ColorConversion.formatPercent(hsl.l)], commas: true)
        case .hwb:
            let hwb = ColorConversion.rgbToHWB(red: red, green: green, blue: blue)
            return functional("hwb", channels: [ColorConversion.formatHue(hwb.h), ColorConversion.formatPercent(hwb.w), ColorConversion.formatPercent(hwb.b)], commas: false)
        case .lab:
            let lab = self.lab
            return functional(
                "lab",
                channels: [ColorConversion.formatSigned(lab.l, digits: 4) + "%", ColorConversion.formatSigned(lab.a, digits: 4), ColorConversion.formatSigned(lab.b, digits: 4)],
                commas: false
            )
        case .lch:
            let lch = self.lch
            return functional(
                "lch",
                channels: [ColorConversion.formatSigned(lch.l, digits: 4) + "%", ColorConversion.formatSigned(lch.c, digits: 4), ColorConversion.formatHue(lch.h)],
                commas: false
            )
        case .oklab:
            let oklab = self.oklab
            return functional("oklab", channels: [ColorConversion.formatSigned(oklab.l, digits: 5), ColorConversion.formatSigned(oklab.a, digits: 5), ColorConversion.formatSigned(oklab.b, digits: 5)], commas: false)
        case .oklch:
            let oklch = self.oklch
            return functional("oklch", channels: [ColorConversion.formatSigned(oklch.l, digits: 5), ColorConversion.formatSigned(oklch.c, digits: 5), ColorConversion.formatHue(oklch.h)], commas: false)
        }
    }

    var lines: [ColorFormatLine] {
        ColorFormat.allCases.map { ColorFormatLine(format: $0, text: string(as: $0)) }
    }

    var lab: (l: Double, a: Double, b: Double) { ColorConversion.lab(from: self) }
    var lch: (l: Double, c: Double, h: Double) { ColorConversion.lch(from: lab) }
    var oklab: (l: Double, a: Double, b: Double) { ColorConversion.oklab(from: self) }
    var oklch: (l: Double, c: Double, h: Double) { ColorConversion.oklch(from: oklab) }

    private func clipped(_ channel: Double) -> Double { min(1, max(0, channel)) }

    private func hexString() -> String {
        func byte(_ channel: Double) -> UInt32 {
            UInt32((clipped(channel) * 255).rounded())
        }
        var text = String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
        if showsAlpha { text += String(format: "%02X", byte(alpha)) }
        return text
    }

    /// Channels that land on an 8-bit value stay integers. Anything in between keeps a decimal.
    private func scaledByte(_ channel: Double) -> String {
        let scaled = channel * 255
        if abs(scaled - scaled.rounded()) < 0.05 {
            return ColorConversion.formatSigned(scaled.rounded(), digits: 0)
        }
        return ColorConversion.formatSigned(scaled, digits: 2)
    }

    /// Comma-separated RGB and HSL are legal only without alpha. A slash alpha needs the
    /// modern space form, `rgb(255 0 0 / 50%)`, which is what CSS actually accepts.
    private func functional(_ name: String, channels: [String], commas: Bool) -> String {
        let joined = channels.joined(separator: commas && !showsAlpha ? ", " : " ")
        guard showsAlpha else { return "\(name)(\(joined))" }
        return "\(name)(\(joined) / \(ColorConversion.formatAlpha(alpha)))"
    }
}

enum ColorFormat: String, CaseIterable, Identifiable {
    case hex, rgb, hsl, hwb, lab, lch, oklab, oklch

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hex: "HEX"
        case .rgb: "RGB"
        case .hsl: "HSL"
        case .hwb: "HWB"
        case .lab: "Lab"
        case .lch: "LCH"
        case .oklab: "OKLab"
        case .oklch: "OKLCH"
        }
    }
}

struct ColorFormatLine: Identifiable {
    let format: ColorFormat
    let text: String
    var id: ColorFormat { format }
}

/// Parses the color notations root search previews, and converts them with the CSS Color 4 matrices.
enum ColorConversion {
    static func canHandle(_ query: SearchQuery) -> Bool {
        let text = query.text
        guard (4...180).contains(text.count) else { return false }
        if text.first == "#" { return true }
        let prefix = text.prefix(6).lowercased()
        return prefix.hasPrefix("rgb") || prefix.hasPrefix("hsl") || prefix.hasPrefix("hwb")
            || prefix.hasPrefix("lab") || prefix.hasPrefix("lch") || prefix.hasPrefix("okl")
    }

    static func parse(_ text: String) -> ColorValue? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (4...180).contains(trimmed.count) else { return nil }
        var parser = Parser(characters: Array(trimmed))
        guard let color = parser.parseColor(), parser.isAtEnd else { return nil }
        guard [color.red, color.green, color.blue, color.alpha].allSatisfy(\.isFinite) else { return nil }
        return color
    }
}

// MARK: - Parsing

fileprivate extension ColorConversion {
    struct RawComponent {
        var number: Double
        var percent: Bool
    }

    enum Syntax {
        case rgb, hsl, hwb, lab, lch, oklab, oklch

        var allowsComma: Bool {
            switch self {
            case .rgb, .hsl, .hwb: true
            case .lab, .lch, .oklab, .oklch: false
            }
        }

        var hueIndex: Int? {
            switch self {
            case .hsl, .hwb: 0
            case .lch, .oklch: 2
            case .rgb, .lab, .oklab: nil
            }
        }

        var format: ColorFormat {
            switch self {
            case .rgb: .rgb
            case .hsl: .hsl
            case .hwb: .hwb
            case .lab: .lab
            case .lch: .lch
            case .oklab: .oklab
            case .oklch: .oklch
            }
        }
    }

    struct Parser {
        let characters: [Character]
        var index = 0

        var isAtEnd: Bool { index >= characters.count }
        var peek: Character? { isAtEnd ? nil : characters[index] }

        mutating func parseColor() -> ColorValue? {
            if peek == "#" { return parseHex() }
            guard let name = readIdent()?.lowercased() else { return nil }
            skipSpace()
            guard eat("("), let syntax = syntax(named: name) else { return nil }
            guard let color = parseFunction(syntax) else { return nil }
            skipSpace()
            guard eat(")") else { return nil }
            skipSpace()
            return color
        }

        private func syntax(named name: String) -> Syntax? {
            switch name {
            case "rgb", "rgba": .rgb
            case "hsl", "hsla": .hsl
            case "hwb": .hwb
            case "lab": .lab
            case "lch": .lch
            case "oklab": .oklab
            case "oklch": .oklch
            default: nil
            }
        }

        private mutating func parseHex() -> ColorValue? {
            guard eat("#") else { return nil }
            let start = index
            while peek?.isHexDigit == true { index += 1 }
            let hex = characters[start..<index]
            guard [3, 4, 6, 8].contains(hex.count), isAtEnd else { return nil }
            var digits: [Character] = []
            if hex.count <= 4 {
                for character in hex {
                    digits.append(character)
                    digits.append(character)
                }
            } else {
                digits = Array(hex)
            }
            func channel(_ byte: Int) -> Double? {
                let pair = String(digits[byte * 2..<(byte * 2 + 2)])
                guard let value = Int(pair, radix: 16) else { return nil }
                return Double(value) / 255
            }
            guard let red = channel(0), let green = channel(1), let blue = channel(2) else { return nil }
            let alpha = digits.count == 8 ? channel(3) : 1
            guard let alpha else { return nil }
            return ColorValue(red: red, green: green, blue: blue, alpha: alpha, format: .hex)
        }

        private mutating func parseFunction(_ syntax: Syntax) -> ColorValue? {
            enum Separator { case comma, space }
            var components: [RawComponent] = []
            var separator: Separator?
            skipSpace()
            guard let first = parseComponent(hue: syntax.hueIndex == 0) else { return nil }
            components.append(first)

            var slashAlpha: RawComponent?
            while !isAtEnd {
                skipSpace()
                if eat("/") {
                    skipSpace()
                    guard let alpha = parseComponent(hue: false) else { return nil }
                    slashAlpha = alpha
                    break
                }
                if peek == ")" { break }
                if eat(",") {
                    guard syntax.allowsComma, separator != .space else { return nil }
                    separator = .comma
                    skipSpace()
                } else {
                    guard separator != .comma else { return nil }
                    separator = .space
                }
                guard components.count < 4, let next = parseComponent(hue: syntax.hueIndex == components.count) else { return nil }
                components.append(next)
            }

            let alpha: RawComponent?
            if let slashAlpha {
                guard components.count == 3 else { return nil }
                alpha = slashAlpha
            } else if components.count == 4 {
                alpha = components.removeLast()
            } else if components.count == 3 {
                alpha = nil
            } else {
                return nil
            }
            return ColorConversion.makeColor(syntax, components: components, alpha: alpha)
        }

        private mutating func parseComponent(hue: Bool) -> RawComponent? {
            guard let number = readNumber() else { return nil }
            skipSpace()
            if eat("%") {
                guard !hue else { return nil }
                return RawComponent(number: number, percent: true)
            }
            if hue {
                if let degrees = consumeHueUnit(appliedTo: number) {
                    return RawComponent(number: degrees, percent: false)
                }
                guard peek?.isLetter != true else { return nil }
            } else if peek?.isLetter == true {
                return nil
            }
            return RawComponent(number: number, percent: false)
        }

        /// Reads `deg`, `rad`, `grad`, or `turn` and returns degrees. Rewinds when the letters are not a unit.
        private mutating func consumeHueUnit(appliedTo number: Double) -> Double? {
            let saved = index
            guard let ident = readIdent()?.lowercased() else { return nil }
            switch ident {
            case "deg": return number
            case "rad": return number * 180 / .pi
            case "grad": return number * 0.9
            case "turn": return number * 360
            default:
                index = saved
                return nil
            }
        }

        private mutating func readNumber() -> Double? {
            let start = index
            if peek == "+" || peek == "-" { index += 1 }
            var sawDigit = false
            while peek?.isNumber == true {
                index += 1
                sawDigit = true
            }
            if peek == "." {
                index += 1
                while peek?.isNumber == true {
                    index += 1
                    sawDigit = true
                }
            }
            guard sawDigit, let value = Double(String(characters[start..<index])) else {
                index = start
                return nil
            }
            return value
        }

        private mutating func readIdent() -> String? {
            let start = index
            while let character = peek, character.isLetter { index += 1 }
            guard index > start else { return nil }
            return String(characters[start..<index])
        }

        private mutating func skipSpace() {
            while let character = peek, character == " " || character == "\t" || character == "\n" || character == "\r" {
                index += 1
            }
        }

        private mutating func eat(_ target: Character) -> Bool {
            guard peek == target else { return false }
            index += 1
            return true
        }
    }

    static func makeColor(_ syntax: Syntax, components: [RawComponent], alpha: RawComponent?) -> ColorValue? {
        let resolvedAlpha = resolveAlpha(alpha)
        switch syntax {
        case .rgb:
            let percents = components.map(\.percent)
            guard percents.allSatisfy({ $0 }) || percents.allSatisfy({ !$0 }) else { return nil }
            let scale = components[0].percent ? 100.0 : 255.0
            return ColorValue(
                red: components[0].number / scale,
                green: components[1].number / scale,
                blue: components[2].number / scale,
                alpha: resolvedAlpha,
                format: .rgb
            )
        case .hsl:
            guard components[1].percent, components[2].percent else { return nil }
            let rgb = hslToRGB(h: components[0].number, s: components[1].number / 100, l: components[2].number / 100)
            return ColorValue(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: resolvedAlpha, format: .hsl)
        case .hwb:
            guard components[1].percent, components[2].percent else { return nil }
            let rgb = hwbToRGB(h: components[0].number, w: components[1].number / 100, b: components[2].number / 100)
            return ColorValue(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: resolvedAlpha, format: .hwb)
        case .lab:
            let lab = (
                l: scaled(components[0], reference: 100),
                a: scaled(components[1], reference: 125),
                b: scaled(components[2], reference: 125)
            )
            let rgb = sRGB(fromLab: lab)
            return ColorValue(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: resolvedAlpha, format: .lab)
        case .lch:
            let lch = (
                l: scaled(components[0], reference: 100),
                c: max(0, scaled(components[1], reference: 150)),
                h: components[2].number
            )
            let rgb = sRGB(fromLab: lab(from: lch))
            return ColorValue(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: resolvedAlpha, format: .lch)
        case .oklab:
            let oklab = (
                l: scaled(components[0], reference: 1),
                a: scaled(components[1], reference: 0.4),
                b: scaled(components[2], reference: 0.4)
            )
            let rgb = sRGB(fromOKLab: oklab)
            return ColorValue(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: resolvedAlpha, format: .oklab)
        case .oklch:
            let oklch = (
                l: scaled(components[0], reference: 1),
                c: max(0, scaled(components[1], reference: 0.4)),
                h: components[2].number
            )
            let rgb = sRGB(fromOKLab: oklab(from: oklch))
            return ColorValue(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: resolvedAlpha, format: .oklch)
        }
    }

    static func scaled(_ component: RawComponent, reference: Double) -> Double {
        component.percent ? component.number / 100 * reference : component.number
    }

    static func resolveAlpha(_ alpha: RawComponent?) -> Double {
        guard let alpha else { return 1 }
        let value = alpha.percent ? alpha.number / 100 : alpha.number
        return min(1, max(0, value))
    }
}

// MARK: - CSS Color 4 conversions

/// Matrices and transfer functions are the sample code in CSS Color Module Level 4.
/// Lab and LCH are D50; OKLab and OKLCH are D65. Hex, RGB, HSL, and HWB stay in sRGB.
fileprivate extension ColorConversion {
    struct Vec3 {
        var x, y, z: Double
    }

    struct Mat3 {
        var r0, r1, r2: Vec3

        func applied(to vector: Vec3) -> Vec3 {
            Vec3(
                x: r0.x * vector.x + r0.y * vector.y + r0.z * vector.z,
                y: r1.x * vector.x + r1.y * vector.y + r1.z * vector.z,
                z: r2.x * vector.x + r2.y * vector.y + r2.z * vector.z
            )
        }
    }

    static let d50 = Vec3(x: 0.3457 / 0.3585, y: 1, z: (1 - 0.3457 - 0.3585) / 0.3585)
    static let labEpsilon = 216.0 / 24389.0
    static let labKappa = 24389.0 / 27.0
    static let lchHueEpsilon = 0.0015
    static let oklchHueEpsilon = 0.000004

    static let linearSRGBToXYZ = Mat3(
        r0: Vec3(x: 506752 / 1228815, y: 87881 / 245763, z: 12673 / 70218),
        r1: Vec3(x: 87098 / 409605, y: 175762 / 245763, z: 12673 / 175545),
        r2: Vec3(x: 7918 / 409605, y: 87881 / 737289, z: 1001167 / 1053270)
    )
    static let xyzToLinearSRGB = Mat3(
        r0: Vec3(x: 12831 / 3959, y: -329 / 214, z: -1974 / 3959),
        r1: Vec3(x: -851781 / 878810, y: 1648619 / 878810, z: 36519 / 878810),
        r2: Vec3(x: 705 / 12673, y: -2585 / 12673, z: 705 / 667)
    )
    static let d65ToD50 = Mat3(
        r0: Vec3(x: 1.0479297925449969, y: 0.022946870601609652, z: -0.05019226628920524),
        r1: Vec3(x: 0.02962780877005599, y: 0.9904344267538799, z: -0.017073799063418826),
        r2: Vec3(x: -0.009243040646204504, y: 0.015055191490298152, z: 0.7518742814281371)
    )
    static let d50ToD65 = Mat3(
        r0: Vec3(x: 0.955473421488075, y: -0.02309845494876471, z: 0.06325924320057072),
        r1: Vec3(x: -0.0283697093338637, y: 1.0099953980813041, z: 0.021041441191917323),
        r2: Vec3(x: 0.012314014864481998, y: -0.020507649298898964, z: 1.330365926242124)
    )
    static let xyzToLMS = Mat3(
        r0: Vec3(x: 0.8190224379967030, y: 0.3619062600528904, z: -0.1288737815209879),
        r1: Vec3(x: 0.0329836539323885, y: 0.9292868615863434, z: 0.0361446663506424),
        r2: Vec3(x: 0.0481771893596242, y: 0.2642395317527308, z: 0.6335478284694309)
    )
    static let lmsToOKLab = Mat3(
        r0: Vec3(x: 0.2104542683093140, y: 0.7936177747023054, z: -0.0040720430116193),
        r1: Vec3(x: 1.9779985324311684, y: -2.4285922420485799, z: 0.4505937096174110),
        r2: Vec3(x: 0.0259040424655478, y: 0.7827717124575296, z: -0.8086757549230774)
    )
    static let oklabToLMS = Mat3(
        r0: Vec3(x: 1, y: 0.3963377773761749, z: 0.2158037573099136),
        r1: Vec3(x: 1, y: -0.1055613458156586, z: -0.0638541728258133),
        r2: Vec3(x: 1, y: -0.0894841775298119, z: -1.2914855480194092)
    )
    static let lmsToXYZ = Mat3(
        r0: Vec3(x: 1.2268798758459243, y: -0.5578149944602171, z: 0.2813910456659647),
        r1: Vec3(x: -0.0405757452148008, y: 1.1122868032803170, z: -0.0717110580655164),
        r2: Vec3(x: -0.0763729366746601, y: -0.4214933324022432, z: 1.5869240198367816)
    )

    static func linearize(_ channel: Double) -> Double {
        let absolute = abs(channel)
        guard absolute > 0.04045 else { return channel / 12.92 }
        let sign: Double = channel < 0 ? -1 : 1
        return sign * pow((absolute + 0.055) / 1.055, 2.4)
    }

    static func encode(_ channel: Double) -> Double {
        let absolute = abs(channel)
        guard absolute > 0.0031308 else { return 12.92 * channel }
        let sign: Double = channel < 0 ? -1 : 1
        return sign * (1.055 * pow(absolute, 1 / 2.4) - 0.055)
    }

    static func lab(from color: ColorValue) -> (l: Double, a: Double, b: Double) {
        let linear = Vec3(x: linearize(color.red), y: linearize(color.green), z: linearize(color.blue))
        let xyz = d65ToD50.applied(to: linearSRGBToXYZ.applied(to: linear))
        let relative = Vec3(x: xyz.x / d50.x, y: xyz.y / d50.y, z: xyz.z / d50.z)
        let f = Vec3(x: labF(relative.x), y: labF(relative.y), z: labF(relative.z))
        return ((116 * f.y) - 16, 500 * (f.x - f.y), 200 * (f.y - f.z))
    }

    static func labF(_ value: Double) -> Double {
        value > labEpsilon ? Darwin.cbrt(value) : (labKappa * value + 16) / 116
    }

    static func sRGB(fromLab lab: (l: Double, a: Double, b: Double)) -> (Double, Double, Double) {
        let lightness116 = lab.l / 116
        let a500 = lab.a / 500
        let b200 = lab.b / 200
        let fy = lightness116 + 16 / 116
        let fx = fy + a500
        let fz = fy - b200
        let xyz = Vec3(
            x: cube(fx) > labEpsilon ? cube(fx) : (lightness116 + a500) * (116 / labKappa),
            y: lab.l > labKappa * labEpsilon ? cube((lab.l + 16) / 116) : lab.l / labKappa,
            z: cube(fz) > labEpsilon ? cube(fz) : (lightness116 - b200) * (116 / labKappa)
        )
        let d65 = d50ToD65.applied(to: Vec3(x: xyz.x * d50.x, y: xyz.y * d50.y, z: xyz.z * d50.z))
        let linear = xyzToLinearSRGB.applied(to: d65)
        return (encode(linear.x), encode(linear.y), encode(linear.z))
    }

    static func lch(from lab: (l: Double, a: Double, b: Double)) -> (l: Double, c: Double, h: Double) {
        let polar = polar(a: lab.a, b: lab.b, epsilon: lchHueEpsilon)
        return (lab.l, polar.c, polar.h)
    }

    static func lab(from lch: (l: Double, c: Double, h: Double)) -> (l: Double, a: Double, b: Double) {
        let radians = lch.h * .pi / 180
        return (lch.l, lch.c * Darwin.cos(radians), lch.c * Darwin.sin(radians))
    }

    static func oklab(from color: ColorValue) -> (l: Double, a: Double, b: Double) {
        let linear = Vec3(x: linearize(color.red), y: linearize(color.green), z: linearize(color.blue))
        let lms = xyzToLMS.applied(to: linearSRGBToXYZ.applied(to: linear))
        let ok = lmsToOKLab.applied(to: Vec3(x: Darwin.cbrt(lms.x), y: Darwin.cbrt(lms.y), z: Darwin.cbrt(lms.z)))
        return (ok.x, ok.y, ok.z)
    }

    static func sRGB(fromOKLab oklab: (l: Double, a: Double, b: Double)) -> (Double, Double, Double) {
        let lms = oklabToLMS.applied(to: Vec3(x: oklab.l, y: oklab.a, z: oklab.b))
        let xyz = lmsToXYZ.applied(to: Vec3(x: cube(lms.x), y: cube(lms.y), z: cube(lms.z)))
        let linear = xyzToLinearSRGB.applied(to: xyz)
        return (encode(linear.x), encode(linear.y), encode(linear.z))
    }

    static func oklch(from oklab: (l: Double, a: Double, b: Double)) -> (l: Double, c: Double, h: Double) {
        let polar = polar(a: oklab.a, b: oklab.b, epsilon: oklchHueEpsilon)
        return (oklab.l, polar.c, polar.h)
    }

    static func oklab(from oklch: (l: Double, c: Double, h: Double)) -> (l: Double, a: Double, b: Double) {
        let radians = oklch.h * .pi / 180
        return (oklch.l, oklch.c * Darwin.cos(radians), oklch.c * Darwin.sin(radians))
    }

    static func polar(a: Double, b: Double, epsilon: Double) -> (c: Double, h: Double) {
        let chroma = Darwin.hypot(a, b)
        guard chroma > epsilon else { return (chroma, 0) }
        return (chroma, normalizeHue(Darwin.atan2(b, a) * 180 / .pi))
    }

    static func cube(_ value: Double) -> Double { value * value * value }

    static func hslToRGB(h: Double, s: Double, l: Double) -> (Double, Double, Double) {
        let hue = normalizeHue(h)
        func channel(_ n: Double) -> Double {
            let k = (n + hue / 30).truncatingRemainder(dividingBy: 12)
            let amount = s * min(l, 1 - l)
            return l - amount * max(-1, min(k - 3, min(9 - k, 1)))
        }
        return (channel(0), channel(8), channel(4))
    }

    static func rgbToHSL(red: Double, green: Double, blue: Double) -> (h: Double, s: Double, l: Double) {
        let maxChannel = max(red, green, blue)
        let minChannel = min(red, green, blue)
        let lightness = (maxChannel + minChannel) / 2
        let delta = maxChannel - minChannel
        guard delta > 0 else { return (0, 0, lightness) }
        let denominator = 1 - abs(2 * lightness - 1)
        let saturation = denominator == 0 ? 0 : delta / denominator
        let sector: Double
        if maxChannel == red {
            sector = (green - blue) / delta + (green < blue ? 6 : 0)
        } else if maxChannel == green {
            sector = (blue - red) / delta + 2
        } else {
            sector = (red - green) / delta + 4
        }
        return (normalizeHue(sector * 60), saturation, lightness)
    }

    static func hwbToRGB(h: Double, w: Double, b: Double) -> (Double, Double, Double) {
        if w + b >= 1 {
            let gray = w + b == 0 ? 0 : w / (w + b)
            return (gray, gray, gray)
        }
        let base = hslToRGB(h: h, s: 1, l: 0.5)
        let scale = 1 - w - b
        return (base.0 * scale + w, base.1 * scale + w, base.2 * scale + w)
    }

    static func rgbToHWB(red: Double, green: Double, blue: Double) -> (h: Double, w: Double, b: Double) {
        let hsl = rgbToHSL(red: red, green: green, blue: blue)
        return (hsl.h, min(red, green, blue), 1 - max(red, green, blue))
    }

    static func normalizeHue(_ degrees: Double) -> Double {
        guard degrees.isFinite else { return 0 }
        let wrapped = degrees.truncatingRemainder(dividingBy: 360)
        let positive = wrapped < 0 ? wrapped + 360 : wrapped
        return positive.magnitude == 0 ? 0 : positive
    }
}

// MARK: - Formatting

fileprivate extension ColorConversion {
    static func formatPercent(_ unit: Double) -> String {
        formatSigned(unit * 100, digits: 2) + "%"
    }

    static func formatHue(_ degrees: Double) -> String {
        formatSigned(normalizeHue(degrees), digits: 2)
    }

    static func formatAlpha(_ alpha: Double) -> String {
        let percent = alpha * 100
        if abs(percent - percent.rounded(.toNearestOrAwayFromZero)) < 0.001 {
            return formatSigned(percent, digits: 0) + "%"
        }
        return formatSigned(alpha, digits: 4)
    }

    static func formatSigned(_ value: Double, digits: Int) -> String {
        guard value.isFinite, value.magnitude != 0 else { return "0" }
        if digits == 0 {
            let rounded = value.rounded(.toNearestOrAwayFromZero)
            guard rounded.magnitude != 0, rounded.magnitude <= Double(Int.max) else { return "0" }
            return "\(Int(rounded))"
        }
        let scale = Int(pow(10, Double(digits)))
        let scaled = (value.magnitude * Double(scale)).rounded(.toNearestOrAwayFromZero)
        guard scaled > 0, scaled <= Double(Int.max) else { return "0" }
        let whole = Int(scaled) / scale
        var fraction = String(format: "%0\(digits)d", Int(scaled) % scale)
        while fraction.hasSuffix("0") { fraction.removeLast() }
        let body = fraction.isEmpty ? "\(whole)" : "\(whole).\(fraction)"
        return value < 0 ? "-" + body : body
    }
}
