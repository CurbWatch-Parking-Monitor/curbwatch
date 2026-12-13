import SwiftUI

extension RiskLevel {
    var title: LocalizedStringResource {
        switch self {
        case .low: "Low activity"
        case .moderate: "Moderate activity"
        case .high: "High activity"
        }
    }

    var color: Color {
        switch self {
        case .low: Color(red: 0.16, green: 0.76, blue: 0.52)
        case .moderate: Color(red: 1.00, green: 0.64, blue: 0.10)
        case .high: Color(red: 1.00, green: 0.27, blue: 0.33)
        }
    }

    /// Runs along the dial from its start, so the arc warms as risk grows.
    var gradient: AngularGradient {
        let colors: [Color] = switch self {
        case .low: [Color(red: 0.20, green: 0.84, blue: 0.75), color]
        case .moderate: [RiskLevel.low.color, color]
        case .high: [RiskLevel.moderate.color, color]
        }
        return AngularGradient(colors: colors, center: .center, startAngle: .zero, endAngle: .degrees(270))
    }
}

extension Double {
    var percentText: String { formatted(.percent.precision(.fractionLength(0))) }
}

extension Int {
    /// "2 hr"
    var hoursText: String {
        Duration.seconds(self * 3600).formatted(.units(allowed: [.hours], width: .abbreviated))
    }
}

extension CityClock {
    /// "4 – 5 PM", "11 AM – 12 PM" or "11 PM – 12 AM": hours only, even when the range
    /// ends on the next day, where the system's range format would add both dates.
    func hourRangeText(_ range: Range<Date>) -> String {
        if calendar.isDate(range.lowerBound, inSameDayAs: range.upperBound) {
            return range.formatted(Date.IntervalFormatStyle(timeZone: calendar.timeZone).hour())
        }
        var hour = Date.FormatStyle.dateTime.hour()
        hour.timeZone = calendar.timeZone
        return "\(range.lowerBound.formatted(hour))\u{2009}\u{2013}\u{2009}\(range.upperBound.formatted(hour))"
    }
}
