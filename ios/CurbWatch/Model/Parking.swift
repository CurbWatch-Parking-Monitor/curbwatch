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

    enum Lead: Int, CaseIterable, Sendable {
        case five = 5, ten = 10, fifteen = 15, twenty = 20, thirty = 30
    }

    /// Only the advance warning for the end of a stay uses the driver's lead time.
    static func make(
        for session: ParkingSession, block: StreetBlock, city: CityRiskMap, clock: CityClock,
        now: Date, lead: Lead = .fifteen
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
            date: session.end.addingTimeInterval(-TimeInterval(lead.rawValue * 60)),
            title: String(localized: "\(lead.rawValue) minutes left on \(street)"),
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
    private(set) var reminderLead: ParkingReminders.Lead
    private(set) var alerts: Alerts = .unknown
    private(set) var bannersEnabled = false

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var scheduling: Task<Void, Never>?
    private static let sessionKey = "parking.session"
    private static let remindersKey = "parking.reminders"
    private static let leadKey = "parking.reminderLeadMinutes"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        remindersOn = defaults.object(forKey: Self.remindersKey) as? Bool ?? true
        reminderLead = ParkingReminders.Lead(rawValue: defaults.integer(forKey: Self.leadKey)) ?? .fifteen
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
        schedule([])
    }

    func setRemindersOn(_ on: Bool, lead: ParkingReminders.Lead? = nil) {
        if let lead {
            reminderLead = lead
            defaults.set(lead.rawValue, forKey: Self.leadKey)
        }
        remindersOn = on
        defaults.set(on, forKey: Self.remindersKey)
        if !on { schedule([]) }
    }

    func refreshAlerts() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        bannersEnabled = settings.alertSetting == .enabled && settings.alertStyle != .none
        alerts = switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: .allowed
        case .denied: .denied
        default: .unknown
        }
    }

    /// Parking reminders and ticket alerts have independent switches but share iOS permission.
    func requestAlertAccess() async {
        guard alerts == .unknown else { return }
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            alerts = granted ? .allowed : .denied
            // The grant is sufficient for delivery. Read individual banner preferences separately.
            if granted { Task { await refreshAlerts() } }
        } catch {
            alerts = .unknown
        }
    }

    /// An empty list clears the stay's alerts. Finish any in-flight request
    /// before replacing it so an older removal can't erase a newer stay.
    func schedule(_ reminders: [ParkingReminder]) {
        let previous = scheduling
        previous?.cancel()
        scheduling = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            await Self.clearPendingReminders()
            guard remindersOn, !reminders.isEmpty else { return }
            await enqueue(reminders)
        }
    }

    private func enqueue(_ reminders: [ParkingReminder]) async {
        guard !Task.isCancelled else { return }
        await requestAlertAccess()
        guard alerts == .allowed else { return }
        let center = UNUserNotificationCenter.current()
        for reminder in reminders {
            guard !Task.isCancelled else { return }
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

    // Notification Center can block on a system reply. Keep that wait off the UI thread.
    @concurrent
    private static func clearPendingReminders() async {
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

/// Show banners while CurbWatch is open and hold a tapped ticket until the map is ready.
@MainActor
@Observable
final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationPresenter()

    var selectedTicket: TicketRef?

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let ref = TicketAlert.destination(for: response.notification.request) else { return }
        await MainActor.run { selectedTicket = ref }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
