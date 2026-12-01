import Foundation

/// Calendar days are handled as `yyyy-MM-dd` strings in Austrian local time,
/// matching the dataset. ISO dates compare correctly as strings.
enum Day {
    static let timeZone = TimeZone(identifier: "Europe/Vienna") ?? .current
    static let locale = Locale(identifier: "de_AT")

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = locale
        calendar.firstWeekday = 2
        return calendar
    }()

    private static let keyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static func formatter(_ template: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }

    private static let longFormatter = formatter("EEEEdMMMM")
    private static let shortFormatter = formatter("EEEdM")
    private static let weekdayFormatter = formatter("EEE")
    private static let dayMonthFormatter = formatter("dM")

    static func key(for date: Date) -> String { keyFormatter.string(from: date) }
    static func date(from key: String) -> Date? { keyFormatter.date(from: key) }

    static var today: String { key(for: Date()) }

    static func key(offset: Int, from base: Date = Date()) -> String {
        key(for: calendar.date(byAdding: .day, value: offset, to: base) ?? base)
    }

    static func span(from start: String, to end: String) -> Int {
        guard let a = date(from: start), let b = date(from: end) else { return 0 }
        return calendar.dateComponents([.day], from: a, to: b).day ?? 0
    }

    /// "Heute", "Morgen" or "Samstag, 5. Dezember"
    static func sectionTitle(for key: String, today: String = Day.today) -> String {
        if key == today { return "Heute" }
        if key == Day.key(offset: 1, from: date(from: today) ?? Date()) { return "Morgen" }
        return longTitle(for: key)
    }

    static func longTitle(for key: String) -> String {
        guard let date = date(from: key) else { return key }
        return longFormatter.string(from: date)
    }

    static func shortTitle(for key: String) -> String {
        guard let date = date(from: key) else { return key }
        return shortFormatter.string(from: date)
    }

    /// Two-line chip label: ("Sa.", "5.12.")
    static func chipLabel(for key: String) -> (weekday: String, date: String) {
        guard let date = date(from: key) else { return (key, "") }
        return (weekdayFormatter.string(from: date), dayMonthFormatter.string(from: date))
    }
}
