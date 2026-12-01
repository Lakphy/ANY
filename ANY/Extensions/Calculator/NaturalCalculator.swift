import Foundation

/// Natural-language answers for the calculator phrases documented in the Raycast manual:
/// unit conversion, dates and durations, percentages, tips, tax, and compound interest.
/// Weather, flights, travel time, currency exchange, and city time zones are left to other commands.
struct NaturalContext: Equatable {
    var now: Date
    var timeZone: TimeZone
    var maximumFractionDigits: Int
    var usesGroupingSeparator: Bool
    var pixelsPerRem: Double
}

struct NaturalAnswer: Equatable {
    var title: String
    var copyText: String
    var swapQuery: String?
    var value: Double
}

enum NaturalCalculator {
    static func evaluate(_ input: String, context: NaturalContext) -> NaturalAnswer? {
        let text = normalize(input)
        guard !text.isEmpty, text.count <= 180 else { return nil }
        if text.contains("weather") || text == "flight" || text.hasPrefix("flight ") { return nil }
        if text.hasPrefix("time from ") || text.hasPrefix("time between ") || text.hasPrefix("walking ")
            || text.hasPrefix("driving ") || text.contains(" by car") || text.contains("public transport") {
            return nil
        }

        if let answer = interest(text, context) { return answer }
        if let answer = tip(text, context) { return answer }
        if let answer = tax(text, context) { return answer }
        if let answer = percentage(text, context) { return answer }
        if let answer = dates(text, context) { return answer }
        if let answer = transfer(text, context) { return answer }
        if let answer = units(text, context) { return answer }
        return nil
    }

    /// Relevance for a text selection. Bare calendar words stay at the general-tool score so they
    /// do not outrank translation. `nil` means this phrase is not a natural-language answer.
    static func selectionScore(for text: String, context: NaturalContext) -> Double? {
        let word = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["now", "time", "today", "tomorrow", "yesterday"].contains(word) { return 0.5 }
        guard evaluate(text, context: context) != nil else { return nil }
        return 0.95
    }

    // MARK: - Money

    private static func interest(_ text: String, _ context: NaturalContext) -> NaturalAnswer? {
        guard let at = text.range(of: " at "), text.contains("% for ") else { return nil }
        let principalPart = String(text[..<at.lowerBound])
        let afterAt = String(text[at.upperBound...])
        guard let percent = afterAt.range(of: "% for ") else { return nil }
        let ratePart = String(afterAt[..<percent.lowerBound]).trimmingCharacters(in: .whitespaces)
        var rest = String(afterAt[percent.upperBound...])
        var frequency = "annually"
        if let compounded = rest.range(of: " compounded ") {
            frequency = String(rest[compounded.upperBound...]).trimmingCharacters(in: .whitespaces)
            rest = String(rest[..<compounded.lowerBound])
        }
        let pieces = rest.split(separator: " ")
        guard pieces.count == 2, let periods = Double(pieces[0]) else { return nil }
        let unit = String(pieces[1])
        guard unit == "year" || unit == "years" || unit == "month" || unit == "months" else { return nil }
        guard let rate = Double(ratePart), let principal = amount(principalPart) else { return nil }
        let timesPerYear: Double
        switch frequency {
        case "annually", "yearly": timesPerYear = 1
        case "semiannually", "semi-annually": timesPerYear = 2
        case "quarterly": timesPerYear = 4
        case "monthly": timesPerYear = 12
        case "weekly": timesPerYear = 52
        case "daily": timesPerYear = 365
        case "continuously": timesPerYear = 0
        default: return nil
        }
        let years = (unit == "month" || unit == "months") ? periods / 12.0 : periods
        let principalValue = NSDecimalNumber(decimal: principal.value).doubleValue
        let raw: Double
        if timesPerYear == 0.0 {
            raw = principalValue * exp(rate / 100.0 * years)
        } else {
            raw = principalValue * pow(1.0 + rate / 100.0 / timesPerYear, timesPerYear * years)
        }
        let cents = Int((raw * 100.0).rounded())
        let money = Decimal(cents) / Decimal(100)
        return moneyAnswer(money, symbol: principal.symbol, value: Double(cents) / 100.0, context: context, fraction: 2)
    }

    private static func tip(_ text: String, _ context: NaturalContext) -> NaturalAnswer? {
        guard let mark = text.range(of: "% tip on ") else { return nil }
        guard let rate = decimal(String(text[..<mark.lowerBound])),
              let base = amount(String(text[mark.upperBound...])) else { return nil }
        let total = base.value * (100 + rate) / 100
        return moneyAnswer(total, symbol: base.symbol, value: NSDecimalNumber(decimal: total).doubleValue, context: context, fraction: base.symbol.isEmpty ? nil : 2)
    }

    private static func tax(_ text: String, _ context: NaturalContext) -> NaturalAnswer? {
        let included: Bool
        let ratePart: String
        let basePart: String
        if let mark = text.range(of: "% vat in ") ?? text.range(of: "% tax in ") {
            included = true
            ratePart = String(text[..<mark.lowerBound])
            basePart = String(text[mark.upperBound...])
        } else if let mark = text.range(of: "% vat on ") ?? text.range(of: "% tax on ") {
            included = false
            ratePart = String(text[..<mark.lowerBound])
            basePart = String(text[mark.upperBound...])
        } else {
            return nil
        }
        guard let rate = decimal(ratePart), let base = amount(basePart), rate >= 0 else { return nil }
        let result = included ? base.value * rate / (100 + rate) : base.value * rate / 100
        return moneyAnswer(result, symbol: base.symbol, value: NSDecimalNumber(decimal: result).doubleValue, context: context, fraction: base.symbol.isEmpty ? nil : 2)
    }

    private static func percentage(_ text: String, _ context: NaturalContext) -> NaturalAnswer? {
        if let mark = text.range(of: " is what %"), mark.upperBound == text.endIndex {
            let expr = String(text[..<mark.lowerBound])
            guard let value = try? ExpressionEvaluator.evaluate(expr) else { return nil }
            return plain(Decimal(value * 100.0), suffix: "%", space: false, context: context)
        }
        guard let percent = text.range(of: "%") else { return nil }
        let ratePart = String(text[..<percent.lowerBound]).trimmingCharacters(in: .whitespaces)
        guard let rate = decimal(ratePart), !ratePart.contains(where: \.isLetter) else { return nil }
        var rest = String(text[percent.upperBound...]).trimmingCharacters(in: .whitespaces)
        var divisor: Decimal?
        if let split = rest.range(of: " split ") {
            let count = String(rest[split.upperBound...]).replacingOccurrences(of: " ways", with: "")
            guard let n = decimal(count), n != 0 else { return nil }
            divisor = n
            rest = String(rest[..<split.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        let mode: String
        if rest.hasPrefix("of ") { mode = "of"; rest.removeFirst(3) }
        else if rest.hasPrefix("off ") { mode = "off"; rest.removeFirst(4) }
        else if rest.hasPrefix("increase from ") || rest.hasPrefix("increase of ") {
            mode = "increase"
            rest = String(rest.split(separator: " ", maxSplits: 2).last ?? "")
        }
        else if rest.hasPrefix("decrease from ") || rest.hasPrefix("decrease of ") {
            mode = "decrease"
            rest = String(rest.split(separator: " ", maxSplits: 2).last ?? "")
        }
        else { return nil }
        rest = rest.trimmingCharacters(in: .whitespaces)
        guard !rest.isEmpty else { return nil }
        let computed: Decimal
        switch mode {
        case "of": computed = 1
        case "off", "decrease": computed = 100 - rate
        case "increase": computed = 100 + rate
        default: return nil
        }
        if let base = amount(rest), !rest.contains(where: { $0.isLetter && $0 != "k" }) {
            var result = base.value * (mode == "of" ? rate : computed) / 100
            if let divisor { result /= divisor }
            let fraction = base.symbol.isEmpty ? nil : 2
            return moneyAnswer(result, symbol: base.symbol, value: NSDecimalNumber(decimal: result).doubleValue, context: context, fraction: fraction)
        }
        guard let measure = CalculatorQuantities.measure(in: rest, pixelsPerRem: context.pixelsPerRem),
              measure.kind == .linear, let coefficient = measure.coefficient else { return nil }
        let factor = (mode == "of" ? rate : computed) / 100
        var result = Decimal(coefficient) * factor
        if let divisor { result /= divisor }
        let number = NSDecimalNumber(decimal: result).doubleValue
        let label = measure.labeled(number)
        return labeled(number, label: label, context: context, swap: nil)
    }

    // MARK: - Dates and durations

    private static func dates(_ text: String, _ context: NaturalContext) -> NaturalAnswer? {
        let calendar = gregorian(context.timeZone)
        switch text {
        case "now", "time":
            return textAnswer(formatTime(context.now, context), value: context.now.timeIntervalSince1970)
        case "today":
            return textAnswer(formatDay(context.now, context), value: 0)
        case "tomorrow":
            guard let day = calendar.date(byAdding: .day, value: 1, to: context.now) else { return nil }
            return textAnswer(formatDay(day, context), value: 1)
        case "yesterday":
            guard let day = calendar.date(byAdding: .day, value: -1, to: context.now) else { return nil }
            return textAnswer(formatDay(day, context), value: -1)
        case "days left in this month":
            let day = calendar.component(.day, from: context.now)
            let count = (calendar.range(of: .day, in: .month, for: context.now)?.count ?? day) - day
            return textAnswer("\(count) \(count == 1 ? "day" : "days")", value: Double(count))
        case "workdays left in this month":
            let count = workdaysLeft(in: context)
            return textAnswer("\(count) \(count == 1 ? "workday" : "workdays")", value: Double(count))
        case "hours left in today":
            guard let next = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: context.now)) else { return nil }
            return textAnswer(formatTimespan(next.timeIntervalSince(context.now)), value: next.timeIntervalSince(context.now))
        default:
            break
        }

        if let weeks = text.wholeMatch(of: /^([a-z]+)\s+in\s+(\d+)\s+weeks?$/) {
            guard let weekday = weekdays[String(weeks.1)] else { return nil }
            let count = Int(weeks.2) ?? 0
            let today = calendar.startOfDay(for: context.now)
            let current = calendar.component(.weekday, from: today)
            let delta = (weekday - current + 7) % 7 + count * 7
            guard let date = calendar.date(byAdding: .day, value: delta, to: today) else { return nil }
            return textAnswer(formatDay(date, context), value: Double(delta))
        }
        if text.hasPrefix("days until ") {
            guard let date = resolve(String(text.dropFirst("days until ".count)), context: context, direction: .upcoming) else { return nil }
            let days = dayCount(from: context.now, to: date, calendar: calendar)
            return textAnswer("\(days) \(days == 1 ? "day" : "days")", value: Double(days))
        }
        if text.hasPrefix("days since ") {
            guard let date = resolve(String(text.dropFirst("days since ".count)), context: context, direction: .past) else { return nil }
            let days = dayCount(from: date, to: context.now, calendar: calendar)
            return textAnswer("\(days) \(days == 1 ? "day" : "days")", value: Double(days))
        }
        if let week = text.wholeMatch(of: /^week\s+(\d{1,2})(?:\s+(\d{4}))?$/) {
            let number = Int(week.1) ?? 0
            let year = week.2.flatMap { Int($0) } ?? calendar.component(.year, from: context.now)
            guard (1...53).contains(number), let start = isoWeekStart(year: year, week: number, timeZone: context.timeZone),
                  let end = gregorian(context.timeZone).date(byAdding: .day, value: 6, to: start) else { return nil }
            return textAnswer(formatWeek(start, end, context), value: Double(number))
        }
        if let year = text.wholeMatch(of: /^workhours\s+in\s+(\d{4})$/) {
            let value = Int(year.1) ?? 0
            let hours = weekdayCount(year: value, timeZone: context.timeZone) * 8
            return textAnswer("\(hours) hours", value: Double(hours))
        }
        if text.hasSuffix(" in workdays") {
            let body = String(text.dropLast(" in workdays".count))
            guard let seconds = timeSeconds(body, context: context) else { return nil }
            let days = seconds / (8.0 * 3600.0)
            return labeled(days, label: abs(days - 1) < 1e-9 ? "workday" : "workdays", context: context, swap: nil)
        }
        if text.hasSuffix(" to timespan") || text.hasSuffix(" to mixed") {
            let body = text.hasSuffix(" to mixed") ? String(text.dropLast(" to mixed".count)) : String(text.dropLast(" to timespan".count))
            guard let seconds = timeSeconds(body, context: context) else { return nil }
            return textAnswer(formatTimespan(seconds), value: seconds)
        }
        if let months = text.wholeMatch(of: /^(\d+)\s+months?\s+in\s+years?\s+and\s+months?$/) {
            let count = Int(months.1) ?? 0
            return textAnswer(yearsAndMonths(count), value: Double(count))
        }
        if text.hasPrefix("time in ") {
            let rest = String(text.dropFirst("time in "))
            guard !rest.contains(" in "), let seconds = timeSeconds(rest, context: context) else { return nil }
            let date = context.now.addingTimeInterval(seconds)
            let title = calendar.isDate(date, inSameDayAs: context.now) ? formatTime(date, context) : "\(formatDay(date, context)), \(formatTime(date, context))"
            return textAnswer(title, value: seconds)
        }
        if let unix = text.wholeMatch(of: /^from\s+(\d{9,12})\s+to\s+(\d{9,12})$/) {
            let start = Double(unix.1) ?? 0
            let end = Double(unix.2) ?? 0
            guard end >= start else { return nil }
            let seconds = end - start
            return textAnswer(formatTimespan(seconds), value: seconds)
        }
        if let clocks = splitOnce(text, " to "),
           isExplicitClock(clocks.0), isExplicitClock(clocks.1),
           let start = clock(clocks.0), let end = clock(clocks.1) {
            var minutes = (end.hour * 60 + end.minute) - (start.hour * 60 + start.minute)
            if minutes <= 0 { minutes += 24 * 60 }
            return textAnswer(formatTimespan(Double(minutes * 60)), value: Double(minutes * 60))
        }
        if text.contains("z"), let date = isoDate(text) {
            return textAnswer(formatStamp(date), value: date.timeIntervalSince1970)
        }
        if let answer = dateArithmetic(text, context) { return answer }
        return nil
    }

    private static func dateArithmetic(_ text: String, _ context: NaturalContext) -> NaturalAnswer? {
        guard let plus = text.range(of: " + ") ?? text.range(of: "+") else { return nil }
        let left = String(text[..<plus.lowerBound]).trimmingCharacters(in: .whitespaces)
        let right = String(text[plus.upperBound...]).trimmingCharacters(in: .whitespaces)
        guard !left.isEmpty, !right.isEmpty else { return nil }
        let calendar = gregorian(context.timeZone)

        // A bare number on the left is arithmetic (`2 + 3`), not a clock. Clock arithmetic
        // needs a colon or an am/pm marker, as in `3:45pm + 5`.
        if (left.contains(":") || left.hasSuffix("am") || left.hasSuffix("pm")), let time = clock(left) {
            let seconds = durationSeconds(right, defaultUnit: .hour)
            guard let seconds else { return nil }
            var minutes = time.hour * 60 + time.minute + Int((seconds / 60.0).rounded())
            minutes = (minutes % (24 * 60) + 24 * 60) % (24 * 60)
            let date = calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: context.now) ?? context.now
            return textAnswer(formatTime(date, context), value: seconds)
        }

        let base: Date
        if left == "now" || left == "time" {
            base = context.now
        } else if left == "today" {
            base = calendar.startOfDay(for: context.now)
        } else if left == "tomorrow" {
            guard let day = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: context.now)) else { return nil }
            base = day
        } else if left == "yesterday" {
            guard let day = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: context.now)) else { return nil }
            base = day
        } else if left.contains("z"), let iso = isoDate(left) {
            base = iso
        } else if let named = namedDate(left, year: calendar.component(.year, from: context.now), timeZone: context.timeZone) {
            base = named
        } else {
            return nil
        }
        let defaultUnit: Calendar.Component = (left == "now" || left == "time" || left.contains("z")) ? .hour : .day
        guard let seconds = durationSeconds(right, defaultUnit: defaultUnit) else { return nil }
        let component = component(for: right, defaultUnit: defaultUnit)
        guard let result = calendar.date(byAdding: component.0, value: component.1, to: base) else { return nil }
        if left.contains("z") { return textAnswer(formatStamp(result), value: seconds) }
        if component.0 == .hour || component.0 == .minute || component.0 == .second || left == "now" || left == "time" {
            let title = calendar.isDate(result, inSameDayAs: base) ? formatTime(result, context) : "\(formatDay(result, context)), \(formatTime(result, context))"
            return textAnswer(title, value: seconds)
        }
        return textAnswer(formatDay(result, context), value: seconds)
    }

    private static func transfer(_ text: String, _ context: NaturalContext) -> NaturalAnswer? {
        guard text.hasPrefix("transfer ") else { return nil }
        let body = String(text.dropFirst("transfer ".count))
        guard let at = body.range(of: " at ") else { return nil }
        guard let data = CalculatorQuantities.measure(in: String(body[..<at.lowerBound]), pixelsPerRem: context.pixelsPerRem),
              let rate = CalculatorQuantities.measure(in: String(body[at.upperBound...]), pixelsPerRem: context.pixelsPerRem),
              data.dim == .info, rate.dim == .dataRate, rate.magnitude != 0 else { return nil }
        let seconds = data.magnitude / rate.magnitude
        return textAnswer(formatTimespan(seconds), value: seconds)
    }

    private static func units(_ text: String, _ context: NaturalContext) -> NaturalAnswer? {
        let (body, ppi) = stripPPI(text)
        guard let statement = CalculatorQuantities.statement(in: body, pixelsPerRem: context.pixelsPerRem, ppi: ppi) else { return nil }
        let suffix = statement.isPercent ? "%" : statement.label
        let space = !statement.isPercent
        let display = format(statement.value, context: context, grouping: context.usesGroupingSeparator)
        let copy = format(statement.value, context: context, grouping: false)
        let title = space ? "\(display) \(suffix)" : "\(display)\(suffix)"
        let copyText = space ? "\(copy) \(suffix)" : "\(copy)\(suffix)"
        return NaturalAnswer(title: title, copyText: copyText, swapQuery: statement.swapQuery, value: statement.value)
    }

    // MARK: - Parsing helpers

    private struct Money {
        var value: Decimal
        var symbol: String
    }

    private static func amount(_ raw: String) -> Money? {
        var text = raw.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        var symbol = ""
        if let first = text.first, "$£€¥".contains(first) {
            symbol = String(first)
            text.removeFirst()
        }
        text = text.trimmingCharacters(in: .whitespaces)
        var multiplier = Decimal(1)
        if text.last == "k" {
            multiplier = Decimal(1000)
            text.removeLast()
        }
        guard !text.isEmpty, text.allSatisfy({ $0.isNumber || $0 == "." || $0 == "," }), let value = decimal(text) else { return nil }
        return Money(value: value * multiplier, symbol: symbol)
    }

    private static func decimal(_ raw: String) -> Decimal? {
        let text = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "")
        guard !text.isEmpty else { return nil }
        return Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func timeSeconds(_ text: String, context: NaturalContext) -> Double? {
        guard let measure = CalculatorQuantities.measure(in: text, pixelsPerRem: context.pixelsPerRem),
              measure.kind == .linear, measure.dim == .time else { return nil }
        return measure.magnitude
    }

    private static func durationSeconds(_ text: String, defaultUnit: Calendar.Component) -> Double? {
        let parts = text.split(separator: " ")
        guard let first = parts.first, let value = Double(first) else { return nil }
        let unit = parts.count == 1 ? nil : parts.dropFirst().joined(separator: " ")
        let seconds: Double
        switch unit {
        case nil:
            switch defaultUnit {
            case .hour: seconds = value * 3600.0
            case .minute: seconds = value * 60.0
            case .day: seconds = value * 86_400.0
            default: return nil
            }
        case "s", "sec", "secs", "second", "seconds": seconds = value
        case "min", "mins", "minute", "minutes": seconds = value * 60.0
        case "h", "hr", "hrs", "hour", "hours": seconds = value * 3600.0
        case "day", "days": seconds = value * 86_400.0
        case "week", "weeks": seconds = value * 604_800.0
        case "month", "months": seconds = value * 2_629_800.0
        case "year", "years": seconds = value * 31_557_600.0
        default: return nil
        }
        return seconds
    }

    private static func component(for text: String, defaultUnit: Calendar.Component) -> (Calendar.Component, Int) {
        let parts = text.split(separator: " ")
        let value = parts.first.flatMap { Int($0) } ?? 0
        let unit = parts.count >= 2 ? String(parts[1]) : nil
        switch unit {
        case nil:
            return (defaultUnit, value)
        case "s", "sec", "secs", "second", "seconds":
            return (.second, value)
        case "min", "mins", "minute", "minutes":
            return (.minute, value)
        case "h", "hr", "hrs", "hour", "hours":
            return (.hour, value)
        case "week", "weeks":
            return (.day, value * 7)
        case "month", "months":
            return (.month, value)
        case "year", "years":
            return (.year, value)
        default:
            return (.day, value)
        }
    }

    private enum DateDirection { case upcoming, past, sameYear }

    private static func resolve(_ text: String, context: NaturalContext, direction: DateDirection) -> Date? {
        let calendar = gregorian(context.timeZone)
        let year = calendar.component(.year, from: context.now)
        if let explicit = namedDate(text, year: nil, timeZone: context.timeZone) { return explicit }
        guard let monthDay = monthDay(text) else { return nil }
        let today = calendar.startOfDay(for: context.now)
        var components = DateComponents(year: year, month: monthDay.month, day: monthDay.day)
        guard var date = calendar.date(from: components) else { return nil }
        switch direction {
        case .sameYear:
            return date
        case .upcoming:
            if date < today {
                components.year = year + 1
                date = calendar.date(from: components) ?? date
            }
        case .past:
            if date > today {
                components.year = year - 1
                date = calendar.date(from: components) ?? date
            }
        }
        return date
    }

    private static func namedDate(_ text: String, year: Int?, timeZone: TimeZone) -> Date? {
        if let iso = isoDate(text) { return iso }
        let calendar = gregorian(timeZone)
        if let full = text.wholeMatch(of: /^(\d{4})-(\d{2})-(\d{2})$/) {
            return calendar.date(from: DateComponents(year: Int(full.1), month: Int(full.2), day: Int(full.3)))
        }
        guard let monthDay = monthDay(text, requireDay: true) else { return nil }
        let resolvedYear = monthDay.year ?? year
        guard let resolvedYear else { return nil }
        return calendar.date(from: DateComponents(year: resolvedYear, month: monthDay.month, day: monthDay.day))
    }

    private struct MonthDay {
        var month: Int
        var day: Int
        var year: Int?
    }

    private static func monthDay(_ text: String, requireDay: Bool = false) -> MonthDay? {
        let parts = text.split(separator: " ").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ",")) }
        guard !parts.isEmpty else { return nil }
        if parts.count == 1, let month = months[parts[0]] {
            return requireDay ? nil : MonthDay(month: month, day: 1, year: nil)
        }
        if parts.count >= 2, let month = months[parts[0]], let day = Int(parts[1]), (1...31).contains(day) {
            let year = parts.count >= 3 ? Int(parts[2]) : nil
            return MonthDay(month: month, day: day, year: year)
        }
        if parts.count >= 2, let day = Int(parts[0]), (1...31).contains(day), let month = months[parts[1]] {
            let year = parts.count >= 3 ? Int(parts[2]) : nil
            return MonthDay(month: month, day: day, year: year)
        }
        return nil
    }

    /// Bare hours (`9 to 5`) are a workday phrase, not a duration. A clock needs a colon or am/pm.
    private static func isExplicitClock(_ text: String) -> Bool {
        text.contains(":") || text.hasSuffix("am") || text.hasSuffix("pm")
    }

    private static func clock(_ text: String) -> (hour: Int, minute: Int)? {
        guard let match = text.wholeMatch(of: /^(\d{1,2})(?::(\d{2}))?\s*(am|pm)?$/) else { return nil }
        var hour = Int(match.1) ?? 0
        let minute = match.2.flatMap { Int($0) } ?? 0
        guard (0...59).contains(minute) else { return nil }
        if let ampm = match.3.map(String.init) {
            guard (1...12).contains(hour) else { return nil }
            if ampm == "am", hour == 12 { hour = 0 }
            if ampm == "pm", hour != 12 { hour += 12 }
        } else if !(0...23).contains(hour) {
            return nil
        }
        return (hour, minute)
    }

    private static func isoDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: text.uppercased()) { return date }
        formatter.formatOptions = [.withFullDate]
        return formatter.date(from: text)
    }

    private static func isoWeekStart(year: Int, week: Int, timeZone: TimeZone) -> Date? {
        let calendar = gregorian(timeZone)
        guard let jan4 = calendar.date(from: DateComponents(year: year, month: 1, day: 4)) else { return nil }
        let weekday = calendar.component(.weekday, from: jan4)
        let daysFromMonday = (weekday + 5) % 7
        guard let monday = calendar.date(byAdding: .day, value: -daysFromMonday, to: jan4) else { return nil }
        return calendar.date(byAdding: .day, value: (week - 1) * 7, to: monday)
    }

    private static func weekdayCount(year: Int, timeZone: TimeZone) -> Int {
        let calendar = gregorian(timeZone)
        guard let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
              let end = calendar.date(from: DateComponents(year: year + 1, month: 1, day: 1)) else { return 0 }
        var date = start
        var count = 0
        while date < end {
            let weekday = calendar.component(.weekday, from: date)
            if weekday != 1 && weekday != 7 { count += 1 }
            date = calendar.date(byAdding: .day, value: 1, to: date) ?? end
        }
        return count
    }

    private static func workdaysLeft(in context: NaturalContext) -> Int {
        let calendar = gregorian(context.timeZone)
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: context.now)),
              let nextMonth = calendar.date(byAdding: .month, value: 1, to: calendar.date(from: calendar.dateComponents([.year, .month], from: context.now)) ?? context.now) else { return 0 }
        var date = tomorrow
        var count = 0
        while date < nextMonth {
            let weekday = calendar.component(.weekday, from: date)
            if weekday != 1 && weekday != 7 { count += 1 }
            date = calendar.date(byAdding: .day, value: 1, to: date) ?? nextMonth
        }
        return count
    }

    private static func dayCount(from start: Date, to end: Date, calendar: Calendar) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: start), to: calendar.startOfDay(for: end)).day ?? 0
    }

    private static func yearsAndMonths(_ months: Int) -> String {
        let years = months / 12
        let remainder = months % 12
        var parts: [String] = []
        if years == 1 { parts.append("1 year") }
        else if years > 0 { parts.append("\(years) years") }
        if remainder == 1 { parts.append("1 month") }
        else if remainder > 0 { parts.append("\(remainder) months") }
        return parts.isEmpty ? "0 months" : parts.joined(separator: " ")
    }

    private static func formatTimespan(_ seconds: Double) -> String {
        var total = Int(seconds.rounded())
        if total < 0 { total = 0 }
        let days = total / 86_400
        total %= 86_400
        let hours = total / 3600
        total %= 3600
        let minutes = total / 60
        let secs = total % 60
        if days == 0 && hours == 0 && minutes == 0 {
            return secs == 1 ? "1 second" : "\(secs) seconds"
        }
        var parts: [String] = []
        if days == 1 { parts.append("1 day") }
        else if days > 1 { parts.append("\(days) days") }
        if hours == 1 { parts.append("1 hour") }
        else if hours > 1 { parts.append("\(hours) hours") }
        if minutes > 0 { parts.append("\(minutes) min") }
        if secs > 0 { parts.append("\(secs) s") }
        return parts.joined(separator: " ")
    }

    // MARK: - Formatting

    private static func moneyAnswer(_ value: Decimal, symbol: String, value number: Double, context: NaturalContext, fraction: Int?) -> NaturalAnswer {
        let digits = fraction ?? context.maximumFractionDigits
        let display = formatDecimal(value, fraction: digits, minFraction: fraction ?? 0, grouping: context.usesGroupingSeparator && !symbol.isEmpty)
        let copy = formatDecimal(value, fraction: digits, minFraction: fraction ?? 0, grouping: false)
        return NaturalAnswer(title: symbol + display, copyText: symbol + copy, swapQuery: nil, value: number)
    }

    private static func plain(_ value: Decimal, suffix: String, space: Bool, context: NaturalContext) -> NaturalAnswer {
        let display = formatDecimal(value, fraction: context.maximumFractionDigits, minFraction: 0, grouping: context.usesGroupingSeparator)
        let copy = formatDecimal(value, fraction: context.maximumFractionDigits, minFraction: 0, grouping: false)
        let joiner = space ? " " : ""
        return NaturalAnswer(title: display + joiner + suffix, copyText: copy + joiner + suffix, swapQuery: nil, value: NSDecimalNumber(decimal: value).doubleValue)
    }

    private static func labeled(_ value: Double, label: String, context: NaturalContext, swap: String?) -> NaturalAnswer {
        let display = format(value, context: context, grouping: context.usesGroupingSeparator)
        let copy = format(value, context: context, grouping: false)
        return NaturalAnswer(title: "\(display) \(label)", copyText: "\(copy) \(label)", swapQuery: swap, value: value)
    }

    private static func textAnswer(_ text: String, value: Double) -> NaturalAnswer {
        NaturalAnswer(title: text, copyText: text, swapQuery: nil, value: value)
    }

    private static func format(_ value: Double, context: NaturalContext, grouping: Bool) -> String {
        let digits = max(0, min(context.maximumFractionDigits, 12))
        let scale = pow(10.0, Double(digits))
        let rounded = (value * scale).rounded() / scale
        return formatDecimal(Decimal(rounded), fraction: digits, minFraction: 0, grouping: grouping)
    }

    private static func formatDecimal(_ value: Decimal, fraction: Int, minFraction: Int, grouping: Bool) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = fraction
        formatter.minimumFractionDigits = minFraction
        formatter.usesGroupingSeparator = grouping
        formatter.groupingSeparator = ","
        formatter.decimalSeparator = "."
        return formatter.string(from: NSDecimalNumber(decimal: value)) ?? NSDecimalNumber(decimal: value).stringValue
    }

    private static func formatDay(_ date: Date, _ context: NaturalContext) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = context.timeZone
        formatter.dateFormat = "MMM d, yyyy"
        return formatter.string(from: date)
    }

    private static func formatTime(_ date: Date, _ context: NaturalContext) -> String {
        let calendar = gregorian(context.timeZone)
        let hour24 = calendar.component(.hour, from: date)
        let minute = calendar.component(.minute, from: date)
        let period = hour24 < 12 ? "AM" : "PM"
        let hour = hour24 % 12 == 0 ? 12 : hour24 % 12
        let minuteText = minute < 10 ? "0\(minute)" : "\(minute)"
        return "\(hour):\(minuteText) \(period)"
    }

    private static func formatStamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date) + " UTC"
    }

    private static func formatWeek(_ start: Date, _ end: Date, _ context: NaturalContext) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = context.timeZone
        formatter.dateFormat = "MMM d"
        let year = gregorian(context.timeZone).component(.year, from: end)
        return "\(formatter.string(from: start)) – \(formatter.string(from: end)), \(year)"
    }

    private static func gregorian(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    private static func splitOnce(_ text: String, _ separator: String) -> (String, String)? {
        guard let range = text.range(of: separator) else { return nil }
        return (String(text[..<range.lowerBound]), String(text[range.upperBound...]))
    }

    private static func stripPPI(_ text: String) -> (String, Double?) {
        guard let range = text.range(of: #" at [0-9]+(?:\.[0-9]+)? (?:ppi|dpi)$"#, options: .regularExpression) else {
            return (text, nil)
        }
        let suffix = text[range].split(separator: " ")
        guard suffix.count == 3, let ppi = Double(suffix[1]) else { return (text, nil) }
        return (String(text[..<range.lowerBound]), ppi)
    }

    private static func normalize(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let replacements = [
            ("′", "'"), ("’", "'"), ("ʼ", "'"),
            ("″", "\""), ("“", "\""), ("”", "\""),
            ("×", "*"), ("÷", "/"), ("·", "*"), ("⋅", "*"),
            ("−", "-"), ("–", "-"), ("—", "-"),
            ("％", "%"),
        ]
        for (target, replacement) in replacements {
            text = text.replacingOccurrences(of: target, with: replacement)
        }
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\bpercent\b"#, with: "%", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespaces)
    }

    private static let months = [
        "jan": 1, "january": 1, "feb": 2, "february": 2, "mar": 3, "march": 3,
        "apr": 4, "april": 4, "may": 5, "jun": 6, "june": 6, "jul": 7, "july": 7,
        "aug": 8, "august": 8, "sep": 9, "sept": 9, "september": 9,
        "oct": 10, "october": 10, "nov": 11, "november": 11, "dec": 12, "december": 12,
    ]

    private static let weekdays = [
        "sunday": 1, "sun": 1, "monday": 2, "mon": 2, "tuesday": 3, "tue": 3, "tues": 3,
        "wednesday": 4, "wed": 4, "thursday": 5, "thu": 5, "thur": 5, "thurs": 5,
        "friday": 6, "fri": 6, "saturday": 7, "sat": 7,
    ]
}
