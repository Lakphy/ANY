import Foundation
import Testing
@testable import ANY

@MainActor
struct CalculatorNaturalLanguageTests {
    private let zone = TimeZone(secondsFromGMT: 0)!

    private var context: NaturalContext {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 15))!
        return NaturalContext(
            now: now, timeZone: zone, maximumFractionDigits: 10,
            usesGroupingSeparator: false, pixelsPerRem: 16
        )
    }

    private func answer(_ query: String, _ context: NaturalContext? = nil) -> NaturalAnswer? {
        NaturalCalculator.evaluate(query, context: context ?? self.context)
    }

    @Test func unitConversionsMatchTheRaycastManual() {
        #expect(answer("10ft in m")?.title == "3.048 m")
        #expect(answer("10ft in m")?.swapQuery == "3.048 m in ft")
        #expect(answer("1 chain in yards")?.title == "22 yards")
        #expect(answer("491.67 rankine in celsius")?.title == "0 °C")
        #expect(answer("30 dBm in watts")?.title == "1 W")
        #expect(answer("1 US legal cup in milliliters")?.title == "240 mL")
        #expect(answer("1 nibble in bits")?.title == "4 bits")
        #expect(answer("6′2″ to m")?.title == "1.8796 m")
        #expect(answer("6 ft 2 in to m")?.title == "1.8796 m")
        #expect(answer("2 inches in px at 72 ppi")?.title == "144 px")
        #expect(answer("2 inches in px at 72 ppi")?.swapQuery == "144 px in inches at 72 ppi")
        #expect(answer("2rem in px")?.title == "32 px")
        #expect(answer("32px in rem")?.title == "2 rem")
        #expect(answer("1 fortnight in days")?.title == "14 days")
        #expect(answer("3 kg * 2 m")?.title == "6 kg*m")
        #expect(answer("5 N in kg*m/s^2")?.title == "5 kg*m/s^2")
        #expect(answer("32 f in c")?.title == "0 °C")
        #expect(answer("10 inches in cm")?.title == "25.4 cm")
        #expect(answer("10 in m")?.title == "0.254 m")
        #expect(answer("10 in m")?.swapQuery == "0.254 m in inches")
        #expect(answer("2 in px at 72 ppi")?.title == "144 px")
        #expect(answer("52% of 900 m")?.title == "468 m")

        let pace = answer("13:24 min/mile in mph")
        #expect(abs((pace?.value ?? 0) - 4.477611940298507) < 1e-9)
        #expect(pace?.title.hasSuffix(" mph") == true)

        let note = answer("c4 to hz")
        #expect(abs((note?.value ?? 0) - 261.6255653005986) < 1e-6)
        #expect(note?.title.hasSuffix(" Hz") == true)

        let light = answer("1 astronomical unit / speed of light in minutes")
        #expect(abs((light?.value ?? 0) - 8.316746397269274) < 1e-6)
        #expect(light?.title.hasSuffix(" minutes") == true)

        let flow = answer("1 L/s in gpm")
        #expect(abs((flow?.value ?? 0) - 15.850323141488904) < 1e-6)
        #expect(flow?.title.hasSuffix(" gpm") == true)
    }

    @Test func percentagesTipsTaxAndCompoundInterest() {
        #expect(answer("52% of 900")?.title == "468")
        #expect(answer("3% of $123")?.title == "$3.69")
        #expect(answer("20% off 80")?.title == "64")
        #expect(answer("25% off $60 split 3")?.title == "$15.00")
        #expect(answer("15% decrease from 813")?.title == "691.05")
        #expect(answer("15% increase from 200")?.title == "230")
        #expect(answer("1/8 is what %")?.title == "12.5%")
        #expect(answer("1/8 is what percent")?.title == "12.5%")
        #expect(answer("750 m as % of 3 km")?.title == "25%")
        #expect(answer("15% tip on $80")?.title == "$92.00")
        #expect(answer("20% vat in 120")?.title == "20")
        #expect(answer("20% tax in 120")?.title == "20")
        #expect(answer("20% tax on 100")?.title == "20")
        #expect(answer("20% vat in $120")?.title == "$20.00")
        #expect(answer("$1000 at 5% for 10 years compounded annually")?.title == "$1628.89")
        #expect(answer("$1000 at 5% for 10 years compounded monthly")?.title == "$1647.01")
        #expect(answer("$1000 at 5% for 10 years compounded continuously")?.title == "$1648.72")
        #expect(answer("1000 at 5% for 10 years")?.title == "1628.89")

        var grouped = context
        grouped.usesGroupingSeparator = true
        #expect(answer("$1000 at 5% for 10 years compounded annually", grouped)?.title == "$1,628.89")
        #expect(answer("$1000 at 5% for 10 years compounded annually", grouped)?.copyText == "$1628.89")
    }

    @Test func datesAndDurationsUseTheSuppliedClock() {
        #expect(answer("now")?.title == "3:00 PM")
        #expect(answer("time")?.title == "3:00 PM")
        #expect(answer("today")?.title == "Dec 1, 2026")
        #expect(answer("tomorrow")?.title == "Dec 2, 2026")
        #expect(answer("yesterday")?.title == "Nov 30, 2026")
        #expect(answer("monday in 3 weeks")?.title == "Dec 28, 2026")
        #expect(answer("days until 31 Mar")?.title == "120 days")
        #expect(answer("days since march")?.title == "275 days")
        #expect(answer("days until december")?.title == "0 days")
        #expect(answer("days left in this month")?.title == "30 days")
        #expect(answer("workdays left in this month")?.title == "22 workdays")
        #expect(answer("hours left in today")?.title == "9 hours")
        #expect(answer("week 44 2026")?.title == "Oct 26 – Nov 1, 2026")
        #expect(answer("workhours in 2023")?.title == "2080 hours")
        #expect(answer("55h in workdays")?.title == "6.875 workdays")
        #expect(answer("145 mins to timespan")?.title == "2 hours 25 min")
        #expect(answer("90 seconds to mixed")?.title == "1 min 30 s")
        #expect(answer("200 min to timespan")?.title == "3 hours 20 min")
        #expect(answer("100 months in years and months")?.title == "8 years 4 months")
        #expect(answer("10pm to 2am")?.title == "4 hours")
        #expect(answer("9am to 5pm")?.title == "8 hours")
        #expect(answer("from 1700000000 to 1700003600")?.title == "1 hour")
        #expect(answer("August 5 + 5")?.title == "Aug 10, 2026")
        #expect(answer("3:45pm + 5")?.title == "8:45 PM")
        #expect(answer("yesterday + 2 weeks")?.title == "Dec 14, 2026")
        #expect(answer("time in 4 hours")?.title == "7:00 PM")
        #expect(answer("2024-03-15T14:30:00Z")?.title == "2024-03-15 14:30 UTC")
        #expect(answer("2024-03-15T14:30:00Z + 5 days")?.title == "2024-03-20 14:30 UTC")
        #expect(answer("2 hours 30 min in min")?.title == "150 minutes")
        #expect(answer("transfer 1 TB at 100 Mbps")?.title == "22 hours 13 min 20 s")

        var wider = context
        wider.pixelsPerRem = 10
        #expect(answer("2rem in px", wider)?.title == "20 px")
    }

    @Test func leavesMathPlotsCurrencyTimeZonesAndExcludedQueriesAlone() {
        for query in [
            "2 + 3 * 4", "2 + 3", "2+3", "10 + 5", "9 to 5", "10 to 2", "10 to 10",
            "sin(x)", "y = x^2", "12/3", "hello", "10",
            "123USD", "USD/CNY", "time in tokyo", "5pm ldn in sf",
            "weather in london", "weather here", "BA1444", "flight ba 1444",
            "time from paris to lyon", "walking time to paris",
        ] where answer(query) != nil {
            Issue.record("Unexpected natural answer for \(query)")
        }
    }

    @Test func rootSearchKeepsMathPlotsAndAddsConversions() async {
        let services = makeIsolatedServices()
        let host = SpyExtensionHost()
        let calc = CalculatorExtension(storage: services.storage(for: "calculator"))
        let extensionContext = ExtensionContext(extensionID: calc.manifest.id, services: services, host: host)
        calc.activate(context: extensionContext)
        let engine = SearchEngine(
            capabilities: services.capabilities, commands: services.commands,
            usage: UsageStore(defaults: services.defaults)
        )

        let arithmetic = await engine.sections(for: SearchQuery(raw: "2 + 3 * 4"))
        #expect(arithmetic.first?.items.first?.title == "14")
        #expect(arithmetic.first?.items.first?.id == "calculator/result")

        let addition = await engine.sections(for: SearchQuery(raw: "2 + 3"))
        #expect(addition.first?.items.first?.title == "5")
        #expect(addition.first?.items.first?.id == "calculator/result")

        let plot = await engine.sections(for: SearchQuery(raw: "sin(x)"))
        #expect(plot.first?.items.first?.id == "calculator/plot")

        let converted = await engine.sections(for: SearchQuery(raw: "10ft in m"))
        #expect(converted.first?.items.first?.id == "calculator/result")
        #expect(converted.first?.items.first?.title == "3.048 m")

        let tip = await engine.sections(for: SearchQuery(raw: "15% tip on $80"))
        #expect(tip.first?.items.first?.title == "$92.00")

        let css = await engine.sections(for: SearchQuery(raw: "2rem in px"))
        #expect(css.first?.items.first?.title == "32 px")

        let weather = await engine.sections(for: SearchQuery(raw: "weather in london")).flatMap(\.items).map(\.id)
        #expect(!weather.contains("calculator/result"))

        let flight = await engine.sections(for: SearchQuery(raw: "BA1444")).flatMap(\.items).map(\.id)
        #expect(!flight.contains("calculator/result"))

        let travel = await engine.sections(for: SearchQuery(raw: "time from paris to lyon")).flatMap(\.items).map(\.id)
        #expect(!travel.contains("calculator/result"))

        let selection = await services.capabilities.matchingSelectionTools(for: TextSelection(text: "10ft in m", bounds: nil))
        #expect(selection.count == 1 && selection[0].score > 0.5)
        let words = await services.capabilities.matchingSelectionTools(for: TextSelection(text: "hello world", bounds: nil))
        #expect(words.isEmpty)

        for word in ["today", "now", "time", "tomorrow", "yesterday"] {
            let match = await services.capabilities.matchingSelectionTools(for: TextSelection(text: word, bounds: nil))
            #expect(match.count == 1 && match[0].score <= 0.5)
        }
        let workday = await services.capabilities.matchingSelectionTools(for: TextSelection(text: "9 to 5", bounds: nil))
        #expect(workday.isEmpty)
    }
}
