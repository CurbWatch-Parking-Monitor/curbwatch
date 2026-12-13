import Foundation

// MARK: - Text for money and dates

/// Money as the web shows it (dollars without cents when whole) and dates in the system's
/// own style, always in Syracuse time.
enum VehicleFormat {
    static let timeZone = TimeZone(identifier: "America/New_York")!

    /// "$85", "$85.50", "$0".
    static func money(cents: Int) -> String {
        let value = Decimal(cents) / 100
        return value.formatted(.currency(code: "USD").precision(.fractionLength(cents % 100 == 0 ? 0 : 2)))
    }

    /// "Nov 4, 2024 at 9:30 AM" (en-US), or "Issue time unavailable".
    static func issued(_ date: Date?) -> String {
        guard let date else { return String(localized: "Issue time unavailable") }
        var style = Date.FormatStyle(date: .abbreviated, time: .shortened)
        style.timeZone = timeZone
        return date.formatted(style)
    }

    /// "Nov 4, 2024"
    static func day(_ date: Date) -> String {
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted)
        style.timeZone = timeZone
        return date.formatted(style)
    }

    /// "Checked 3:04 PM" today, "Checked Dec 10 at 3:04 PM" before, "Not checked yet".
    static func checked(_ date: Date?, now: Date) -> String {
        guard let date else { return String(localized: "Not checked yet") }
        return String(localized: "Checked \(checkTime(date, now: now))")
    }

    /// When a check happened: "3:04 PM" today, "Dec 10 at 3:04 PM" before.
    static func checkTime(_ date: Date, now: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var style = calendar.isDate(date, inSameDayAs: now)
            ? Date.FormatStyle(date: .omitted, time: .shortened)
            : Date.FormatStyle.dateTime.month(.abbreviated).day().hour().minute()
        style.timeZone = timeZone
        return date.formatted(style)
    }
}
