import Foundation

/// The order here is also the order in the Appearance gallery.
enum WorkspaceLogo: String, CaseIterable {
    case original = "Chipmunk"
    case christmas, newYear = "new-year", easter, halloween, diwali
    case eid = "eid-al-fitr", lunarNewYear = "lunar-new-year"

    static let manualKey = "workspaceLogo"
    static let automaticKey = "automaticHolidayLogos"

    var name: String {
        switch self {
        case .original: return "Original"
        case .christmas: return "Christmas"
        case .newYear: return "New Year"
        case .easter: return "Easter"
        case .halloween: return "Halloween"
        case .diwali: return "Diwali"
        case .eid: return "Eid al-Fitr"
        case .lunarNewYear: return "Lunar New Year"
        }
    }

    static func holiday(on date: Date, in zone: TimeZone = .current) -> Self {
        func parts(_ identifier: Calendar.Identifier) -> DateComponents {
            var calendar = Calendar(identifier: identifier)
            calendar.timeZone = zone
            return calendar.dateComponents([.year, .month, .day], from: date)
        }
        let civil = parts(.gregorian)
        guard let year = civil.year, let month = civil.month, let day = civil.day else { return .original }
        let monthDay = month * 100 + day
        // Give movable festivals priority over the extended seasonal windows.
        if Self.diwaliDates[year] == monthDay { return .diwali }
        if Self.easterSunday(year) == monthDay { return .easter }
        let lunar = parts(.chinese)
        if lunar.month == 1, lunar.isLeapMonth != true, (1...3).contains(lunar.day ?? 0) {
            return .lunarNewYear
        }
        let hijri = parts(.islamicUmmAlQura)
        if hijri.month == 10, (1...3).contains(hijri.day ?? 0) { return .eid }
        switch monthDay {
        case 1220...1226: return .christmas
        case 1231, 101...102: return .newYear
        case 1028...1031: return .halloween
        default: return .original
        }
    }

    // Gregorian Easter (Meeus/Jones/Butcher computus), returned as MMDD.
    private static func easterSunday(_ year: Int) -> Int {
        let a = year % 19
        let b = year / 100, c = year % 100
        let d = b / 4, e = b % 4
        let f = (b + 8) / 25, g = (b - f + 1) / 3
        let h = (19 * a + b - d - g + 15) % 30
        let i = c / 4, k = c % 4
        let l = (32 + 2 * e + 2 * i - h - k) % 7
        let m = (a + 11 * h + 22 * l) / 451
        let offset = h + l - 7 * m + 114
        return (offset / 31) * 100 + offset % 31 + 1
    }

    // Foundation has no Hindu calendar. Use the published Lakshmi Puja
    // dates (MMDD), not a fixed Gregorian date or a guessed lunar phase.
    // https://www.drikpanchang.com/festivals/lakshmipuja/festivals-lakshmipuja-timings.html
    private static let diwaliDates = [
        2024: 1101, 2025: 1020, 2026: 1108, 2027: 1029, 2028: 1017,
        2029: 1105, 2030: 1026, 2031: 1114, 2032: 1102, 2033: 1022,
        2034: 1110, 2035: 1030, 2036: 1018, 2037: 1107, 2038: 1027,
        2039: 1115, 2040: 1104, 2041: 1024, 2042: 1112, 2043: 1101,
        2044: 1020, 2045: 1108, 2046: 1029, 2047: 1018, 2048: 1105,
    ]
}
