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
    enum Source: String, Codable, Sendable { case gps, blockCenter }
    /// Nil on timers migrated from the first build, which did not record this.
    var source: Source? = nil
    var blockKey: String? = nil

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
        guard let baseline = activity(for: block, in: clock.currentHour(at: from))?.level else { return nil }
        while true {
            guard let next = calendar.date(byAdding: .hour, value: 1, to: start) else { return nil }
            start = next
            guard start.addingTimeInterval(15 * 60) <= end else { return nil }
            let result = risk(for: block, in: clock.currentHour(at: start))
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

/// In production the active stay is loaded from the account at sign-in.
@MainActor
@Observable
final class ParkingStore {
    enum Alerts: Equatable { case unknown, allowed, denied }

    private(set) var session: ParkingSession?
    private(set) var remindersOn: Bool
    private(set) var reminderLead: ParkingReminders.Lead
    private(set) var alerts: Alerts = .unknown
    private(set) var bannersEnabled = false

    private(set) var historyUnavailable = false
    private(set) var active: AccountStay?
    private(set) var writing = false
    private(set) var saveNotice: String?
    private(set) var revision = 0
    @ObservationIgnored private var owner: Int?
    @ObservationIgnored private var copies: AccountParking?
    @ObservationIgnored private let accountRoot: URL
    @ObservationIgnored private let signedIn: @MainActor () -> Int?
    @ObservationIgnored private let saveChange: @MainActor (AccountStay) async throws -> AccountStay
    private let accountBacked: Bool
    @ObservationIgnored private var history: ParkingHistory?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let notifications: any ParkingNotifications
    @ObservationIgnored private var scheduleRevision = 0
    private static let sessionKey = "parking.session"
    private static let remindersKey = "parking.reminders"
    private static let leadKey = "parking.reminderLeadMinutes"

    init(
        accountRoot: URL = .applicationSupportDirectory,
        signedIn: @escaping @MainActor () -> Int? = { AccountSession.shared.user?.id },
        saveChange: @escaping @MainActor (AccountStay) async throws -> AccountStay = { try await $0.save() },
        defaults: UserDefaults? = nil, notifications: (any ParkingNotifications)? = nil,
        openHistory: @MainActor () throws -> ParkingHistory = { try ParkingHistory() }
    ) {
        self.accountRoot = accountRoot
        self.signedIn = signedIn
        self.saveChange = saveChange
        self.notifications = notifications ?? LocalParkingNotifications()
        self.defaults = defaults ?? .standard
        accountBacked = defaults == nil
        remindersOn = true
        reminderLead = .fifteen
        // Shared SwiftData records belong to earlier versions. Signed-in
        // parking uses the account-specific copy opened during restoration.
        guard let defaults else { return }
        remindersOn = defaults.object(forKey: Self.remindersKey) as? Bool ?? true
        reminderLead = ParkingReminders.Lead(rawValue: defaults.integer(forKey: Self.leadKey)) ?? .fifteen
        do {
            let database = try openHistory()
            history = database
            var saved = try database.current()?.session
            if let data = defaults.data(forKey: Self.sessionKey) {
                // Migrate before expiring the pin. A launch interrupted after save
                // can safely repeat this step without creating a second record.
                if saved == nil {
                    let legacy = try JSONDecoder().decode(ParkingSession.self, from: data)
                    try database.start(legacy)
                    saved = legacy
                }
                defaults.removeObject(forKey: Self.sessionKey)
            }
            session = saved
            dismissOldPin()
        } catch {
            history = nil
            historyUnavailable = true
        }
    }

    private func persist(_ change: (ParkingHistory) throws -> Void) -> Bool {
        guard let history else { return false }
        do {
            try change(history)
            historyUnavailable = false
            return true
        } catch {
            historyUnavailable = true
            return false
        }
    }

    func restore(_ stay: AccountStay?, preferences: DriverPreferences, owner: Int? = nil) {
        revision &+= 1
        writing = false
        self.owner = owner
        copies = nil
        saveNotice = nil
        if let owner {
            do {
                let storage = try AccountParking(owner: owner, root: accountRoot)
                copies = storage
                try storage.reconcile(stay)
            } catch {
                saveNotice = "Couldn’t update the iPhone copy. Check available storage and reload your account."
            }
        }
        display(copies?.hasPending == true ? copies?.current : stay)
        if preferences.remind == false { cancelReminders() }
        remindersOn = preferences.remind ?? true
        reminderLead = preferences.lead.flatMap(ParkingReminders.Lead.init(rawValue:)) ?? .fifteen
        historyUnavailable = false
        retryPending()
    }

    private func display(_ stay: AccountStay?) {
        if stay?.client_id != active?.client_id || stay == nil { cancelReminders() }
        active = stay
        session = stay?.session
    }

    func submit(_ stay: AccountStay, then completion: @escaping @MainActor () -> Void = {}) {
        guard !writing, let owner, signedIn() == owner else { return }
        do {
            if copies == nil { copies = try AccountParking(owner: owner, root: accountRoot) }
            try copies?.enqueue(stay)
            sync(owner: owner, then: completion)
        } catch {
            // A full disk must not prevent the database save.
            sync(owner: owner, unqueued: stay, then: completion)
        }
    }

    func retryPending() {
        guard !writing, let copies, copies.hasPending, signedIn() == copies.owner else { return }
        sync(owner: copies.owner)
    }

    private func sync(owner: Int, unqueued: AccountStay? = nil,
                      then completion: @escaping @MainActor () -> Void = {}) {
        revision &+= 1
        let request = revision
        let storage = copies
        writing = true
        Task {
            defer { if request == revision { writing = false } }
            guard request == revision, signedIn() == owner else { return }
            do {
                try await storage?.flush(signedIn: signedIn, send: saveChange)
                guard request == revision, signedIn() == owner else { return }
                if let unqueued {
                    let saved = try await saveChange(unqueued)
                    guard request == revision, signedIn() == owner else { return }
                    display(saved.current ? saved : nil)
                    saveNotice = "Saved to your account. Couldn’t update the iPhone copy. Check available storage."
                } else {
                    display(storage?.current)
                    saveNotice = nil
                }
            } catch let error as MobileAPI.Failure where [400, 409].contains(error.status) {
                guard request == revision, signedIn() == owner else { return }
                display(storage?.current)
                saveNotice = "Your account couldn’t accept this change. Reload your parking spot and try again."
                return
            } catch {
                guard request == revision, signedIn() == owner else { return }
                guard unqueued == nil, let storage, storage.hasPending else {
                    saveNotice = "Couldn’t save this parking change. Check your connection and iPhone storage."
                    return
                }
                display(storage.current)
                saveNotice = "Saved on this iPhone. Waiting to sync with your account."
            }
            completion()
        }
    }

    func park(_ new: ParkingSession, city: String? = nil, owner: Int? = nil) {
        guard persist({ try $0.start(new, city: city, owner: owner) }) else { return }
        session = new
    }

    func extend(byHours hours: Int) {
        guard var current = session else { return }
        current.hours = min(current.hours + hours, ParkingSession.maxHours)
        guard persist({ try $0.update(hours: current.hours) }) else { return }
        session = current
    }

    func leave() {
        guard session != nil, persist({ try $0.update(leftAt: .now) }) else { return }
        session = nil
        cancelReminders()
    }

    func dismissOldPin(now: Date = .now) {
        guard let session, session.end.addingTimeInterval(24 * 3600) <= now else { return }
        if var stay = active {
            stay.current = false
            submit(stay)
            return
        }
        guard persist({ try $0.update(dismiss: true) }) else { return }
        self.session = nil
        cancelReminders()
    }

    func setRemindersOn(_ on: Bool, lead: ParkingReminders.Lead? = nil) {
        if accountBacked {
            remindersOn = on
            if let lead { reminderLead = lead }
            if !on { cancelReminders() }
            return
        }
        if let lead {
            reminderLead = lead
            defaults.set(lead.rawValue, forKey: Self.leadKey)
        }
        remindersOn = on
        defaults.set(on, forKey: Self.remindersKey)
        if !on { cancelReminders() }
    }

    /// Called on launch and return from Settings. Rebuild only future reminders
    /// for the current stay. Never prompt just because the app became active.
    func refreshAlerts(reminders: () -> [ParkingReminder]) async {
        let (status, banners) = await notifications.status()
        bannersEnabled = banners
        // Read the session and preferences after the await in case either changed.
        let previous = alerts
        alerts = status
        guard status != previous else { return }
        if status == .allowed, remindersOn, let session, session.end > .now {
            schedule(reminders())
        } else if status == .denied {
            cancelReminders()
        }
    }

    /// Ticket alerts and parking reminders share iOS permission, but have independent switches.
    func requestAlertAccess() async {
        guard alerts == .unknown else { return }
        do {
            let granted = try await notifications.requestAccess()
            alerts = granted ? .allowed : .denied
            if granted {
                Task { bannersEnabled = await notifications.status().bannersEnabled }
            }
        } catch {
            alerts = .unknown
        }
    }

    func schedule(_ reminders: [ParkingReminder]) {
        scheduleRevision &+= 1
        guard remindersOn, session != nil, !reminders.isEmpty, alerts != .denied else {
            notifications.replace(with: [])
            return
        }
        if alerts == .allowed {
            notifications.replace(with: reminders)
        } else {
            notifications.replace(with: [])
            let revision = scheduleRevision
            Task {
                await requestAlertAccess()
                guard revision == scheduleRevision, alerts == .allowed else { return }
                notifications.replace(with: reminders)
            }
        }
    }

    private func cancelReminders() {
        scheduleRevision &+= 1
        notifications.replace(with: [])
    }
}

@MainActor
protocol ParkingNotifications {
    func status() async -> (authorization: ParkingStore.Alerts, bannersEnabled: Bool)
    func requestAccess() async throws -> Bool
    func replace(with reminders: [ParkingReminder])
}

@MainActor
private final class LocalParkingNotifications: ParkingNotifications {
    private var scheduling: Task<Void, Never>?
    private let center = UNUserNotificationCenter.current()

    init() {
        center.delegate = NotificationPresenter.shared
    }

    func status() async -> (authorization: ParkingStore.Alerts, bannersEnabled: Bool) {
        let settings = await center.notificationSettings()
        let authorization: ParkingStore.Alerts = switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: .allowed
        case .denied: .denied
        default: .unknown
        }
        return (authorization, settings.alertSetting == .enabled && settings.alertStyle != .none)
    }

    func requestAccess() async throws -> Bool {
        try await center.requestAuthorization(options: [.alert, .sound])
    }

    func replace(with reminders: [ParkingReminder]) {
        // Serialize replacements so an earlier clear cannot erase the next stay's reminders.
        let previous = scheduling
        previous?.cancel()
        scheduling = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            await Self.replacePending(with: reminders)
        }
    }

    @concurrent
    private static func replacePending(with reminders: [ParkingReminder]) async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ParkingReminders.ids)
        for reminder in reminders {
            guard !Task.isCancelled else { return }
            let delay = reminder.date.timeIntervalSinceNow
            guard delay > 1 else { continue }
            let content = UNMutableNotificationContent()
            content.title = reminder.title
            content.body = reminder.body
            content.sound = .default
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
            let request = UNNotificationRequest(identifier: reminder.id, content: content, trigger: trigger)
            try? await center.add(request)
        }
    }
}

/// Show banners while CurbWatch is open and hold a tapped ticket until the map is ready.
@MainActor
@Observable
final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationPresenter()

    enum Destination: Equatable, Sendable {
        case ticket(TicketRef)
        case vehicles

        init?(request: UNNotificationRequest) {
            if let ref = TicketAlert.destination(for: request) {
                self = .ticket(ref)
            } else if request.content.userInfo["destination"] as? String == "vehicles" {
                self = .vehicles
            } else {
                return nil
            }
        }
    }

    var destination: Destination?

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let target = Destination(request: response.notification.request) else { return }
        await MainActor.run { destination = target }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
