import Testing
@testable import ANY

@MainActor
struct ColorConversionTests {
    @Test("Root search previews every supported notation and leaves screen sampling in place")
    func rootSearchPreviewsColors() async throws {
        let services = makeIsolatedServices()
        let host = SpyExtensionHost()
        let registry = ExtensionRegistry(services: services)
        registry.register(ColorPickerExtension())
        registry.register(ColorConversionExtension())
        registry.register(CalculatorExtension(storage: services.storage(for: "calculator")))
        registry.activateEnabled(host: host)
        let engine = SearchEngine(
            capabilities: services.capabilities,
            commands: services.commands,
            usage: UsageStore(defaults: services.defaults)
        )

        let notations = [
            "#ff6363", "rgb(255, 99, 99)", "hsl(0 100% 69%)", "hwb(0 39% 0%)",
            "lab(50% 20 10)", "lch(50% 20 10)", "oklab(0.6 0.1 -0.1)", "oklch(0.7 0.15 40)",
        ]
        for text in notations {
            let item = await engine.sections(for: SearchQuery(raw: text)).first?.items.first
            #expect(item?.id == "color-conversion/preview", "\(text)")
            #expect(item?.card != nil)
            #expect(item?.allowsTextSelection == true)
            #expect(item?.isInteractive == false)
        }

        let red = try #require(await engine.sections(for: SearchQuery(raw: "  #ff0000  ")).first?.items.first)
        #expect(red.title == "#FF0000")
        guard case .detail(let editor) = red.expandedPage?() else {
            Issue.record("Expanding a color should open the inline color editor")
            return
        }
        #expect(editor.actions.map(\.title) == ["复制当前色值", "粘贴到当前应用"])
        #expect(red.actions.map(\.title) == [
            "复制 HEX", "粘贴到当前应用", "复制 RGB", "复制 HSL", "复制 HWB",
            "复制 Lab", "复制 LCH", "复制 OKLab", "复制 OKLCH",
        ])

        let arithmetic = await engine.sections(for: SearchQuery(raw: "2 + 2")).first?.items.first
        #expect(arithmetic?.id == "calculator/result")
        for text in ["red", "safari", "laboratory", "#ff", "lab(1, 2, 3)"] {
            let ids = await engine.sections(for: SearchQuery(raw: text)).flatMap(\.items).map(\.id)
            #expect(!ids.contains("color-conversion/preview"), "\(text)")
        }

        #expect(services.capabilities.command(qualifiedID: "color-picker/pick") != nil)
        registry.setEnabled(false, for: "color-conversion")
        let hidden = await engine.sections(for: SearchQuery(raw: "#00FF00")).flatMap(\.items).map(\.id)
        #expect(!hidden.contains("color-conversion/preview"))
        #expect(services.capabilities.command(qualifiedID: "color-picker/pick") != nil)
        registry.setEnabled(true, for: "color-conversion")
        let restored = await engine.sections(for: SearchQuery(raw: "#00FF00")).first?.items.first
        #expect(restored?.id == "color-conversion/preview")
    }

    @Test("Expanded color changes notation without clipping, edits RGBA live and rejects incomplete input")
    func editSelectedColor() async throws {
        let original = "lab(50% 120 0)"
        let color = try #require(ColorConversion.parse(original))
        let editor = ColorConversionEditor(original: original, color: color)
        let actions = editor.actions
        #expect(editor.input == original)
        editor.select(.hex)
        #expect(editor.input == color.string(as: .hex))
        editor.select(.lab)
        #expect(editor.color == color)

        editor.edit("#f00")
        #expect(editor.input == "#f00")
        editor.adjust(\.green, to: 1)
        editor.adjust(\.alpha, to: 0.5)
        #expect(editor.output == "#FFFF0080")
        editor.select(.rgb)
        #expect(editor.output == "rgb(255 255 0 / 50%)")
        editor.adjust(\.blue, to: 1)
        editor.adjust(\.red, to: 0)
        #expect(editor.color.string(as: .hex) == "#00FFFF80")

        editor.edit("#12")
        #expect(editor.output == nil)
        let host = SpyExtensionHost()
        for action in actions {
            let outcome = await action.handler(ActionContext(query: "", host: host))
            guard case .keepOpen = outcome else {
                Issue.record("Invalid inputs should not copy or paste an old color")
                return
            }
        }
        #expect(host.hideLauncherCount == 0)
        editor.edit(editor.original)
        #expect(editor.color == color)
        #expect(editor.isValid)
    }

    @Test("The same red is recognized from hex, rgb, hsl, and hwb, including alpha")
    func equivalentRedSyntaxes() throws {
        let expected = ["#FF0000", "rgb(255, 0, 0)", "hsl(0, 100%, 50%)", "hwb(0 0% 0%)"]
        let inputs = [
            "#f00", "#FF0000", "rgb(255, 0, 0)", "rgb(255 0 0)", "rgba(255, 0, 0)",
            "rgb(100%, 0%, 0%)", "hsl(0, 100%, 50%)", "hsl(0 100% 50%)", "hsla(0deg 100% 50%)",
            "hwb(0 0% 0%)", "hwb(0, 0%, 0%)", "  RGB( 255, 0, 0 )  ",
        ]
        for text in inputs {
            let color = try #require(ColorConversion.parse(text), "\(text)")
            #expect(color.string(as: .hex) == "#FF0000")
            #expect(color.string(as: .rgb) == "rgb(255, 0, 0)")
            #expect(color.string(as: .hsl) == "hsl(0, 100%, 50%)")
            #expect(color.string(as: .hwb) == "hwb(0 0% 0%)")
            #expect(color.lines.map(\.text).starts(with: expected))
            #expect(abs(color.alpha - 1) < 1e-12)
        }

        let half = try #require(ColorConversion.parse("rgb(255 0 0 / 50%)"))
        #expect(half.alpha == 0.5)
        #expect(half.string(as: .hex) == "#FF000080")
        #expect(half.string(as: .rgb) == "rgb(255 0 0 / 50%)")
        #expect(half.string(as: .hsl) == "hsl(0 100% 50% / 50%)")
        #expect(ColorConversion.parse("rgba(255, 0, 0, 0.5)")?.string(as: .hsl) == "hsl(0 100% 50% / 50%)")
        #expect(ColorConversion.parse("hsla(0, 100%, 50%, 0.5)")?.string(as: .rgb) == "rgb(255 0 0 / 50%)")
        #expect(ColorConversion.parse("#FF000080")?.string(as: .rgb) == "rgb(255 0 0 / 0.502)")
        #expect(ColorConversion.parse("#f008")?.string(as: .hex) == "#FF000088")
        #expect(ColorConversion.parse("rgb(255, 0, 0, 1.5)")?.alpha == 1)
        #expect(ColorConversion.parse("hsl(-120 100% 50%)")?.string(as: .hex) == "#0000FF")
        #expect(ColorConversion.parse("hsl(120deg 100% 50%)")?.string(as: .hex) == "#00FF00")
        #expect(ColorConversion.parse("hsl(0.333333333333turn 100% 50%)")?.string(as: .hex) == "#00FF00")
        let cyan = try #require(ColorConversion.parse("hsl(3.141592653589793rad 100% 50%)"))
        #expect(abs(cyan.red - 0) < 1e-9 && abs(cyan.green - 1) < 1e-9 && abs(cyan.blue - 1) < 1e-9)
    }

    @Test("RGB, HSL, and HWB text use the same 0...1 clip as the swatch")
    func sRGBTextMatchesClampedSwatch() throws {
        let hot = try #require(ColorConversion.parse("rgb(300, 0, 0)"))
        #expect(hot.red > 1)
        #expect(hot.string(as: .hex) == "#FF0000")
        #expect(hot.string(as: .rgb) == "rgb(255, 0, 0)")
        #expect(hot.string(as: .hsl) == "hsl(0, 100%, 50%)")
        #expect(hot.string(as: .hwb) == "hwb(0 0% 0%)")

        let mixed = try #require(ColorConversion.parse("rgb(300, -20, 400)"))
        #expect(mixed.string(as: .hex) == "#FF00FF")
        #expect(mixed.string(as: .rgb) == "rgb(255, 0, 255)")
        #expect(mixed.string(as: .hsl) == "hsl(300, 100%, 50%)")
        #expect(mixed.string(as: .hwb) == "hwb(300 0% 0%)")

        let transparent = try #require(ColorConversion.parse("rgb(300 0 0 / 50%)"))
        #expect(transparent.string(as: .rgb) == "rgb(255 0 0 / 50%)")
        #expect(transparent.string(as: .hsl) == "hsl(0 100% 50% / 50%)")
        #expect(transparent.string(as: .hwb) == "hwb(0 0% 0% / 50%)")

        let wide = try #require(ColorConversion.parse("lab(50% 120 0)"))
        #expect(wide.red > 1 || wide.green < 0 || wide.blue < 0)
        for format in [ColorFormat.rgb, .hsl, .hwb] {
            let shown = try #require(ColorConversion.parse(wide.string(as: format)), "\(format)")
            #expect((0...1).contains(shown.red), "\(format) red")
            #expect((0...1).contains(shown.green), "\(format) green")
            #expect((0...1).contains(shown.blue), "\(format) blue")
            #expect(abs(shown.red - min(1, max(0, wide.red))) < 1.0 / 255, "\(format) red")
            #expect(abs(shown.green - min(1, max(0, wide.green))) < 1.0 / 255, "\(format) green")
            #expect(abs(shown.blue - min(1, max(0, wide.blue))) < 1.0 / 255, "\(format) blue")
        }
        let labAgain = try #require(ColorConversion.parse(wide.string(as: .lab)))
        #expect(labAgain.red > 1 || labAgain.green < 0 || labAgain.blue < 0)
    }

    @Test("White, black, gray, and the Raycast sample convert across all eight formats")
    func namedChannelsAndSample() throws {
        let white = try #require(ColorConversion.parse("#FFFFFF"))
        #expect(white.lines.map(\.text) == [
            "#FFFFFF", "rgb(255, 255, 255)", "hsl(0, 0%, 100%)", "hwb(0 100% 0%)",
            "lab(100% 0 0)", "lch(100% 0 0)", "oklab(1 0 0)", "oklch(1 0 0)",
        ])
        let black = try #require(ColorConversion.parse("#000000"))
        #expect(black.lines.map(\.text) == [
            "#000000", "rgb(0, 0, 0)", "hsl(0, 0%, 0%)", "hwb(0 0% 100%)",
            "lab(0% 0 0)", "lch(0% 0 0)", "oklab(0 0 0)", "oklch(0 0 0)",
        ])
        let gray = try #require(ColorConversion.parse("#808080"))
        #expect(gray.string(as: .hsl) == "hsl(0, 0%, 50.2%)")
        #expect(gray.string(as: .hwb) == "hwb(0 50.2% 49.8%)")

        let sample = try #require(ColorConversion.parse("#FF6363"))
        #expect(sample.format == .hex)
        #expect(sample.string(as: .rgb) == "rgb(255, 99, 99)")
        #expect(sample.string(as: .hsl) == "hsl(0, 100%, 69.41%)")
        #expect(sample.string(as: .hwb) == "hwb(0 38.82% 0%)")
        let red = try #require(ColorConversion.parse("#FF0000"))
        #expect(red.string(as: .lab) == "lab(54.2905% 80.8049 69.891)")
        #expect(red.string(as: .lch) == "lch(54.2905% 106.8372 40.86)")
        #expect(red.string(as: .oklab) == "oklab(0.62796 0.22486 0.12585)")
        #expect(red.string(as: .oklch) == "oklch(0.62796 0.25768 29.23)")
    }

    @Test("Lab and OKLab follow the CSS Color 4 examples and percentage ranges")
    func deviceIndependentColors() throws {
        let blue = try #require(ColorConversion.parse("#0000FF"))
        #expect(abs(blue.lab.l - 29.568302) < 0.0001)
        #expect(abs(blue.lab.a - 68.287365) < 0.0001)
        #expect(abs(blue.lab.b - (-112.02971)) < 0.0001)
        #expect(abs(blue.lab.l - 29.567) < 0.01)
        #expect(abs(blue.lab.a - 68.298) < 0.02)
        #expect(abs(blue.oklch.l - 0.452) < 0.001)
        #expect(abs(blue.oklch.c - 0.313) < 0.001)
        #expect(abs(blue.oklch.h - 264.1) < 0.05)

        let yellow = try #require(ColorConversion.parse("#FFFF00"))
        #expect(abs(yellow.lab.l - 97.607) < 0.01)
        #expect(abs(yellow.lab.a - (-15.753)) < 0.01)
        #expect(abs(yellow.lab.b - 93.388) < 0.01)
        #expect(abs(yellow.oklch.l - 0.968) < 0.001)
        #expect(abs(yellow.oklch.c - 0.211) < 0.001)
        #expect(abs(yellow.oklch.h - 109.8) < 0.05)

        try expectSameColor("lab(50% 40% -20%)", "lab(50 50 -25)")
        try expectSameColor("lch(50% 50% 90)", "lch(50 75 90)")
        try expectSameColor("oklab(100% 50% -25%)", "oklab(1 0.2 -0.1)")
        try expectSameColor("oklch(50% 25% 90)", "oklch(0.5 0.1 90)")
        try expectSameColor("lch(50% -10 90)", "lch(50% 0 0)")

        let wide = try #require(ColorConversion.parse("lab(50% 120 0)"))
        #expect(wide.red > 1 || wide.green < 0 || wide.blue < 0)
        #expect(wide.string(as: .hex).wholeMatch(of: /#[0-9A-F]{6}/) != nil)
        let again = try #require(ColorConversion.parse(wide.string(as: .lab)))
        #expect(abs(again.lab.l - wide.lab.l) < 0.001)
        #expect(abs(again.lab.a - wide.lab.a) < 0.001)
    }

    @Test("In-gamut colors survive a trip through each format, and other text is left alone")
    func roundTripAndRejections() throws {
        let samples = [
            "#123456", "#FF6363", "#00FF00", "rgb(12, 34, 56)", "hsl(200 40% 30%)",
            "hwb(210 10% 20%)", "lab(40% 10 -20)", "lch(60% 30 120)",
            "oklab(0.55 -0.02 0.04)", "oklch(0.65 0.08 250)", "rgb(255 128 0 / 40%)",
        ]
        for sample in samples {
            guard let color = ColorConversion.parse(sample) else {
                Issue.record("Did not parse \(sample)")
                continue
            }
            let inside = [color.red, color.green, color.blue].allSatisfy { (0...1).contains($0) }
            let formats: [ColorFormat] = inside ? ColorFormat.allCases : [.lab, .lch, .oklab, .oklch]
            for format in formats {
                let text = color.string(as: format)
                guard let parsed = ColorConversion.parse(text) else {
                    Issue.record("\(sample) did not round-trip through \(text)")
                    continue
                }
                #expect(abs(parsed.red - color.red) < 1.0 / 255, "\(sample) \(format) red")
                #expect(abs(parsed.green - color.green) < 1.0 / 255, "\(sample) \(format) green")
                #expect(abs(parsed.blue - color.blue) < 1.0 / 255, "\(sample) \(format) blue")
                #expect(abs(parsed.alpha - color.alpha) < 0.002, "\(sample) \(format) alpha")
            }
        }

        for text in ["", "red", "tomato", "#ff", "#gg0000", "#12345", "rgb(255, 0)", "rgb(255, 50%, 0)",
                     "hsl(0 100 50)", "lab(50, 20, 10)", "oklab(1, 0, 0)", "#FF0000 extra", "rgb(255, 0, 0) extra"] {
            #expect(ColorConversion.parse(text) == nil, "\(text)")
            #expect(!ColorConversion.canHandle(SearchQuery(raw: text)) || ColorConversion.parse(text) == nil)
        }
        #expect(ColorConversion.canHandle(SearchQuery(raw: "#fff")))
        #expect(ColorConversion.canHandle(SearchQuery(raw: "oklch(0.7 0.1 30)")))
        #expect(!ColorConversion.canHandle(SearchQuery(raw: "red")))
    }

    private func expectSameColor(_ lhs: String, _ rhs: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let left = try #require(ColorConversion.parse(lhs), sourceLocation: sourceLocation)
        let right = try #require(ColorConversion.parse(rhs), sourceLocation: sourceLocation)
        #expect(abs(left.red - right.red) < 1e-9, sourceLocation: sourceLocation)
        #expect(abs(left.green - right.green) < 1e-9, sourceLocation: sourceLocation)
        #expect(abs(left.blue - right.blue) < 1e-9, sourceLocation: sourceLocation)
        #expect(abs(left.alpha - right.alpha) < 1e-9, sourceLocation: sourceLocation)
    }
}
