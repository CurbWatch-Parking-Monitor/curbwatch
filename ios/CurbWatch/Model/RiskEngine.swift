import Foundation

/// A run of whole hours on a weekday. `startHour + hourCount` may pass midnight.
struct HourWindow: Hashable, Sendable {
    /// Monday = 0 … Sunday = 6.
    var weekday: Int
    var startHour: Int
    var hourCount: Int
}

enum RiskLevel: Int, Comparable, Sendable {
    case low, moderate, high

    /// Same cutoffs as the Curbwatch backend (backend/activity.py).
    init(chance: Double) {
        self = chance >= 0.6 ? .high : chance >= 0.25 ? .moderate : .low
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

struct RiskResult: Equatable, Sendable {
    let window: HourWindow
    /// Comparable dates with at least one ticket on the block during the window.
    let ticketedDays: Int
    let comparableDays: Int

    var chance: Double { comparableDays > 0 ? Double(ticketedDays) / Double(comparableDays) : 0 }
    var computedLevel: RiskLevel? = nil
    var level: RiskLevel { computedLevel ?? RiskLevel(chance: chance) }
}

/// Wall-clock arithmetic in the city's own time zone, whatever the phone's zone is.
struct CityClock: Sendable {
    let calendar: Calendar

    init(timeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = .autoupdatingCurrent
        self.calendar = calendar
    }

    /// Monday = 0 … Sunday = 6.
    func weekday(of date: Date) -> Int {
        (calendar.component(.weekday, from: date) + 5) % 7
    }

    func day(_ iso: String) -> Date? {
        let parts = iso.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// Advice about "this hour" always uses the current city clock hour.
    /// Only a planned stay can skip a short partial hour.
    func currentHour(at date: Date) -> HourWindow {
        HourWindow(weekday: weekday(of: date), startHour: calendar.component(.hour, from: date), hourCount: 1)
    }

    /// The hour slots a stay of `hours` starting at `date` really covers. An hour
    /// counts when the stay overlaps it by at least 15 minutes, so a 1-hour stay
    /// from 2:50 is judged on the 3 PM hour, and from 2:05 on the 2 PM hour.
    func window(startingAt date: Date, hours: Int) -> HourWindow {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let start = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        let end = start + max(1, hours) * 60
        var first: Int?
        var count = 0
        for hour in (start / 60)...((end - 1) / 60) {
            let overlap = min(end, (hour + 1) * 60) - max(start, hour * 60)
            if overlap >= 15 {
                first = first ?? hour
                count += 1
            }
        }
        let firstHour = first ?? start / 60
        return HourWindow(
            weekday: (weekday(of: date) + firstHour / 24) % 7,
            startHour: firstHour % 24,
            hourCount: max(1, count)
        )
    }

    /// Real dates for a window that starts today or tomorrow, relative to `date`.
    func interval(of window: HourWindow, near date: Date) -> Range<Date> {
        let dayOffset = (window.weekday - weekday(of: date) + 7) % 7
        let today = calendar.startOfDay(for: date)
        let day = calendar.date(byAdding: .day, value: dayOffset, to: today) ?? today
        let start = calendar.date(byAdding: .hour, value: window.startHour, to: day) ?? day
        let end = calendar.date(byAdding: .hour, value: window.hourCount, to: start) ?? start
        return start..<end
    }

    /// "Monday" for weekday 0.
    func weekdayName(_ weekday: Int) -> String {
        calendar.standaloneWeekdaySymbols[(weekday + 1) % 7]
    }
}

extension CityRiskMap {
    var allDatesMask: UInt64 { weeks >= 64 ? .max : (UInt64(1) << UInt64(weeks)) - 1 }

    /// The evidence threshold applies to the block across the complete
    /// snapshot. A quiet window on an observed block still has a valid zero.
    func activity(for block: StreetBlock, in window: HourWindow) -> RiskResult? {
        guard block.ticketCount > 0, weeks >= 4 else { return nil }
        return risk(for: block, in: window)
    }

    /// Share of the last `weeks` same-weekday dates on which this block got at least
    /// one ticket during the window. Exact for multi-hour windows (no independence
    /// assumption), because each hour stores which dates were ticketed.
    func risk(for block: StreetBlock, in window: HourWindow) -> RiskResult {
        if let value = block.windows?.activityByte(for: window) {
            return RiskResult(window: window, ticketedDays: Int(value & 63), comparableDays: weeks,
                              computedLevel: RiskLevel(rawValue: Int(value >> 6)))
        }
        var ticketed: UInt64 = 0
        for offset in 0..<window.hourCount {
            let absoluteHour = window.startHour + offset
            let daysLater = absoluteHour / 24
            let weekday = (window.weekday + daysLater) % 7
            guard !block.masks.isEmpty else { break }
            let mask = block.masks[weekday * 24 + absoluteHour % 24]
            ticketed |= align(mask, daysLater: daysLater, after: window.weekday)
        }
        return RiskResult(
            window: window,
            ticketedDays: (ticketed & allDatesMask).nonzeroBitCount,
            comparableDays: weeks
        )
    }

    /// Re-index a mask from a later weekday onto the start weekday's dates, so bit i
    /// means "the day after the i-th most recent start-weekday date".
    func align(_ mask: UInt64, daysLater: Int, after weekday: Int) -> UInt64 {
        mask << alignmentShift(daysLater: daysLater, after: weekday)
    }

    func alignmentShift(daysLater: Int, after weekday: Int) -> Int {
        guard daysLater > 0 else { return 0 }
        let later = (weekday + daysLater) % 7
        let back = { (day: Int) in (endWeekday - day + 7) % 7 }  // days before coverageEnd
        return (back(later) - back(weekday) + daysLater) / 7
    }
}

extension Data {
    /// The server packs a level (high two bits) and distinct day count
    /// for 25 possible durations starting at each hour of the week.
    func activityByte(for window: HourWindow) -> UInt8? {
        guard (1...25).contains(window.hourCount), count.isMultiple(of: 2) else { return nil }
        var offset = (window.weekday * 24 + window.startHour) * 25 + window.hourCount - 1
        return withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for i in stride(from: 0, to: bytes.count, by: 2) {
                offset -= Int(bytes[i])
                if offset < 0 {
                    let value = bytes[i + 1]
                    return value >> 6 <= 2 ? value : nil
                }
            }
            return nil
        }
    }
}
