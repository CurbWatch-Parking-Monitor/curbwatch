import Foundation
import UserNotifications

struct BuddyTimer: Decodable, Identifiable {
    let id: UUID
    let role: String
    let peer: FriendIdentity
    let accepted: Bool
    let ends_at, remind_at: String?
    var path: String { "friends/buddy/\(id.socialKey)/" }
    var reminderID: String { BuddyReminders.prefix + id.socialKey }

    func reminderDate(now: Date) -> Date? {
        guard role == "buddy", accepted, let end = ends_at.flatMap(accountDate),
              let reminder = remind_at.flatMap(accountDate), now < reminder, reminder < end else { return nil }
        return reminder
    }
}

/// The server owns consent and deadlines. The device holds only a generic,
/// cancellable local notification. Never include the friend's name or location.
@MainActor
enum BuddyReminders {
    nonisolated static let prefix = "parking.buddy."
    private static var revision = 0

    static func refresh() async {
        let current = AccountSession.shared
        let owner = current.user?.id
        let stamp = revision
        let pending = await UNUserNotificationCenter.current().pendingNotificationRequests()
        guard stamp == revision, !Task.isCancelled,
              pending.contains(where: { $0.identifier.hasPrefix(prefix) }) else { return }
        guard let owner else {
            try? await replace([], api: nil)
            return
        }
        let api = SocialAPI(owner: owner, expiry: current.expiresAt)
        do {
            let timers: [BuddyTimer] = try await api.list("friends/buddy/")
            guard revision == stamp else { return }
            try await replace(timers, api: api)
        } catch {
            // Retain an already authorized reminder when the service is offline.
        }
    }

    static func replace(_ timers: [BuddyTimer], api: SocialAPI?) async throws {
        revision += 1
        let stamp = revision
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests().filter { $0.identifier.hasPrefix(prefix) }
        guard stamp == revision, api?.current ?? (AccountSession.shared.user == nil) else { return }
        var desired = [String:Date]()
        for timer in timers {
            if let date = timer.reminderDate(now: .now) { desired[timer.reminderID] = date }
        }
        center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter { desired[$0] == nil })
        for (id, date) in desired {
            guard stamp == revision, api?.current == true else { return }
            if let request = pending.first(where: { $0.identifier == id }),
               let trigger = request.trigger as? UNTimeIntervalNotificationTrigger,
               let installed = trigger.nextTriggerDate(), abs(installed.timeIntervalSince(date)) < 1 { continue }
            let content = UNMutableNotificationContent()
            content.title = String(localized: "Parking Buddy")
            content.body = String(localized: "A friend’s parking timer is almost up.")
            content.sound = .default
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, date.timeIntervalSinceNow), repeats: false)
            try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
            if api?.current != true { center.removePendingNotificationRequests(withIdentifiers: [id]) }
        }
    }
}
