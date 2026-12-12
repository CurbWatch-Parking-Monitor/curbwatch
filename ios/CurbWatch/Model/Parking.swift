import CoreLocation
import Foundation
import Observation
import UserNotifications

/// Where and when you parked, and how long you meant to stay.
struct ParkingSession: Codable, Equatable, Sendable {
    var blockID: Int
    var start: Date
    var hours: Int
    /// Where the car is: your GPS fix when you parked, or the block's middle.
    var latitude: Double
    var longitude: Double

    var end: Date { start.addingTimeInterval(TimeInterval(hours) * 3600) }
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }

    /// The longest stay you can add hours up to.
    static let maxHours = 24
}

/// The first hour of a stay when ticketing on a block clearly picks up.
struct RiskRise: Equatable, Sendable {
    let start: Date
    /// The record for that one hour.
    let result: RiskResult
}

/// A local notification about a parking session.
struct ParkingReminder: Equatable, Sendable {
    let id: String
    let date: Date
    let title: String
    let body: String
}

extension CityRiskMap {
    /// The first whole hour after the one `from` falls in, and before `end`, when this
    /// block's ticketing is at least moderate and a level above the hour `from` is in.
    /// An hour counts only if the stay covers at least 15 minutes of it.
    func riskRise(for block: StreetBlock, from: Date, to end: Date, clock: CityClock) -> RiskRise? {
        let calendar = clock.calendar
        guard var start = calendar.dateInterval(of: .hour, for: from)?.start else { return nil }
        let baseline = risk(for: block, in: clock.window(startingAt: start, hours: 1)).level
        while true {
            guard let next = calendar.date(byAdding: .hour, value: 1, to: start) else { return nil }
            start = next
            guard start.addingTimeInterval(15 * 60) <= end else { return nil }
            let result = risk(for: block, in: clock.window(startingAt: start, hours: 1))
            if result.level > baseline, result.level >= .moderate {
                return RiskRise(start: start, result: result)
            }
        }
    }
}

enum ParkingReminders {
    static let ids = ["parking.rise", "parking.ending", "parking.ended"]

    /// Reminders still ahead of `now`: before ticketing picks up, 15 minutes before
    /// the stay ends, and when it ends.
    static func make(
        for session: ParkingSession, block: StreetBlock, city: CityRiskMap, clock: CityClock, now: Date
    ) -> [ParkingReminder] {
        var time = Date.FormatStyle(date: .omitted, time: .shortened)
        time.timeZone = clock.calendar.timeZone
        let street = block.streetName
        let stay = session.hours.hoursText
        var reminders: [ParkingReminder] = []
        if let rise = city.riskRise(for: block, from: max(now, session.start), to: session.end, clock: clock) {
            let days = clock.weekdayName(rise.result.window.weekday) + "s"
            reminders.append(ParkingReminder(
                id: "parking.rise",
                date: rise.start.addingTimeInterval(-15 * 60),
                title: String(localized: "Tickets pick up soon on \(street)"),
                body: String(localized: "This block was ticketed around \(rise.start.formatted(time)) on \(rise.result.ticketedDays) of the last \(rise.result.comparableDays) \(days). Think about moving your car.")
            ))
        }
        reminders.append(ParkingReminder(
            id: "parking.ending",
            date: session.end.addingTimeInterval(-15 * 60),
            title: String(localized: "15 minutes left on \(street)"),
            body: String(localized: "Your \(stay) stay ends at \(session.end.formatted(time)).")
        ))
        reminders.append(ParkingReminder(
            id: "parking.ended",
            date: session.end,
            title: String(localized: "Your time's up on \(street)"),
            body: String(localized: "Your \(stay) stay is over. Move your car to avoid a ticket.")
        ))
        return reminders.filter { $0.date > now }
    }
}

/// Your current parking session, kept on this iPhone, and its reminders.
@MainActor
@Observable
final class ParkingStore {
    enum Alerts: Equatable { case unknown, allowed, denied }

    private(set) var session: ParkingSession?
    private(set) var remindersOn: Bool
    private(set) var alerts: Alerts = .unknown

    @ObservationIgnored private let defaults: UserDefaults
    private static let sessionKey = "parking.session"
    private static let remindersKey = "parking.reminders"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        remindersOn = defaults.object(forKey: Self.remindersKey) as? Bool ?? true
        // A session a day past its end was surely forgotten, not still running.
        if let data = defaults.data(forKey: Self.sessionKey),
           let saved = try? JSONDecoder().decode(ParkingSession.self, from: data),
           saved.end.addingTimeInterval(24 * 3600) > .now {
            session = saved
        }
        UNUserNotificationCenter.current().delegate = NotificationPresenter.shared
    }

    func park(_ new: ParkingSession) {
        session = new
        save()
    }

    func extend(byHours hours: Int) {
        guard var current = session else { return }
        current.hours = min(current.hours + hours, ParkingSession.maxHours)
        session = current
        save()
    }

    func leave() {
        session = nil
        save()
        cancelReminders()
    }

    func setRemindersOn(_ on: Bool) {
        remindersOn = on
        defaults.set(on, forKey: Self.remindersKey)
        if !on { cancelReminders() }
    }

    func refreshAlerts() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        alerts = switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: .allowed
        case .denied: .denied
        default: .unknown
        }
    }

    /// Replaces the scheduled reminders. Asks for permission the first time.
    func schedule(_ reminders: [ParkingReminder]) async {
        let center = UNUserNotificationCenter.current()
        cancelReminders()
        guard remindersOn, !reminders.isEmpty else { return }
        if alerts == .unknown {
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            alerts = granted ? .allowed : .denied
        }
        guard alerts == .allowed else { return }
        for reminder in reminders {
            let delay = reminder.date.timeIntervalSinceNow
            guard delay > 1 else { continue }
            let content = UNMutableNotificationContent()
            content.title = reminder.title
            content.body = reminder.body
            content.sound = .default
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: reminder.id, content: content, trigger: trigger))
        }
    }

    private func cancelReminders() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ParkingReminders.ids)
    }

    private func save() {
        if let session, let data = try? JSONEncoder().encode(session) {
            defaults.set(data, forKey: Self.sessionKey)
        } else {
            defaults.removeObject(forKey: Self.sessionKey)
        }
    }
}

/// Shows parking reminders as banners even while CurbWatch is open.
final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate, Sendable {
    static let shared = NotificationPresenter()

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
