import Foundation
import Observation

nonisolated struct LocalClockTime: Equatable {
    let hour: Int
    let minute: Int
    let isStandalone: Bool

    var label: String { String(format: "%02d:%02d", hour, minute) }

    // A single clock time can also be extracted from a short selection. Exclude signed UTC
    // offsets, URL components, seconds and ranges rather than interpreting part of a token.
    private static let pattern = try! NSRegularExpression(pattern:
        #"(?<![a-z0-9_:+−/.-])(?:(am|pm|上午|下午|早上|晚上|凌晨|中午)\h*)?([0-9]{1,2}):([0-9]{2})(?:\h*(am|pm)(?![a-z]))?(?![a-z0-9_:/]|\.[0-9])"#,
        options: .caseInsensitive)

    static func extract(_ input: String) -> Self? {
        guard input.utf8.count <= 4096 else { return nil }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: .widthInsensitive, locale: nil)
        guard !text.isEmpty, !WorldClockOffset.isPrefixedOffset(text) else { return nil }
        let full = NSRange(text.startIndex..., in: text)
        let hits = pattern.matches(in: text, range: full)
        guard hits.count == 1, let hit = hits.first else { return nil }
        func part(_ index: Int) -> String? {
            Range(hit.range(at: index), in: text).map { text[$0].lowercased() }
        }
        guard var h = part(2).flatMap(Int.init), h < 24, let m = part(3).flatMap(Int.init), m < 60 else { return nil }
        let prefix = part(1), suffix = part(4)
        guard prefix == nil || suffix == nil else { return nil }
        switch prefix ?? suffix {
        case "pm", "下午", "晚上":
            guard h > 0 else { return nil }
            if h < 12 { h += 12 }
        case "am", "凌晨", "上午", "早上":
            guard h <= 12 else { return nil }
            if h == 12 { h = 0 }
        case "中午":
            guard (1...14).contains(h) else { return nil }
            if h < 11 { h += 12 }
        default: break
        }
        // A sign between two times can prevent the second regex hit in a compact range.
        if hit.range != full, text.range(of: #"[0-9]:[0-9]{2}\s*[-–—]\s*[0-9]{1,2}:"#,
                                         options: .regularExpression) != nil { return nil }
        return Self(hour: h, minute: m, isStandalone: hit.range == full)
    }

    func instant(on day: Date, in zone: TimeZone) -> Date? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        guard let date = cal.date(bySettingHour: hour, minute: minute, second: 0, of: day,
                                  matchingPolicy: .strict, repeatedTimePolicy: .first),
              cal.isDate(date, inSameDayAs: day) else { return nil }
        return date
    }
}

@Observable
final class ClockConversion {
    let sourceZone: TimeZone
    let day: Date
    let catalog: WorldClockCatalog
    var input: String { didSet { refresh() } }
    private(set) var instant: Date?
    private(set) var offsets: [Int] = []
    private(set) var regions: [Int: [String]] = [:]
    var selectedOffset: Int

    init(time: LocalClockTime, catalog: WorldClockCatalog, day: Date = .now, sourceZone: TimeZone = .current) {
        self.sourceZone = sourceZone
        self.day = day
        self.catalog = catalog
        self.input = time.label
        self.selectedOffset = sourceZone.secondsFromGMT(for: time.instant(on: day, in: sourceZone) ?? day)
        refresh()
    }

    var sourceOffset: Int { sourceZone.secondsFromGMT(for: instant ?? day) }

    private func refresh() {
        let wasLocal = selectedOffset == sourceOffset
        guard let time = LocalClockTime.extract(input), time.isStandalone,
              let date = time.instant(on: day, in: sourceZone) else { instant = nil; return }
        instant = date
        regions = catalog.regionsByOffset(at: date)
        offsets = Set(regions.keys).union((-12...14).map { $0 * 3600 }).union([sourceOffset]).sorted()
        if wasLocal || !offsets.contains(selectedOffset) { selectedOffset = sourceOffset }
    }

    var destinationTime: String? { time(at: selectedOffset) }

    func time(at offset: Int) -> String? {
        guard let instant, let zone = TimeZone(secondsFromGMT: offset) else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        return String(format: "%02d:%02d", cal.component(.hour, from: instant), cal.component(.minute, from: instant))
    }

    var dayLabel: String { dayLabel(at: selectedOffset) }

    func dayLabel(at offset: Int) -> String {
        guard let instant else { return "" }
        func civilDay(offset: Int) -> Int {
            Int(floor((instant.timeIntervalSince1970 + Double(offset)) / 86400))
        }
        let delta = civilDay(offset: offset) - civilDay(offset: sourceOffset)
        switch delta {
        case 0: return "同日"
        case 1: return "次日"
        case -1: return "前一日"
        default: return delta > 0 ? "\(delta) 天后" : "\(-delta) 天前"
        }
    }

    var copyText: String? {
        destinationTime.map { "\($0) · \(WorldClockOffset.label(seconds: selectedOffset)) · \(dayLabel)" }
    }
}
