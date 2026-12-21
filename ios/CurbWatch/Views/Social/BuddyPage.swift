import SwiftUI
import UserNotifications

struct BuddyPage: View {
    let api: SocialAPI
    let parking: ParkingStore
    @State private var action = CommunityAction()
    @State private var upcoming: Invite?
    @State private var denied = false

    private struct Invite: Identifiable {
        let friend: FriendConnection
        let stay: UUID
        let end: Date
        var id: UUID { friend.id }
    }

    private func timers() async throws -> [BuddyTimer] {
        let items: [BuddyTimer] = try await api.list("friends/buddy/")
        try await BuddyReminders.replace(items, api: api)
        return items
    }

    var body: some View {
        AccountContent(poll: true, load: timers) { items in
            List {
                CommunityBanner(symbol: "timer", title: String(localized: "One stay at a time"),
                                subtitle: String(localized: "Share a deadline with a friend. Your location and plate stay private."))
                if !items.contains(where: { $0.role == "driver" }) {
                    Section("Your timer") {
                        if let stay = parking.active, let end = stay.session?.end, stay.left_at == nil, end > .now {
                            LabeledContent("Leave by", value: end.formatted(date: .abbreviated, time: .shortened))
                            AccountContent(load: { try await api.list("friends/") as [FriendConnection] }) { friends in
                                if friends.isEmpty {
                                    Text("Connect with someone in Discover → Friends first.").foregroundStyle(.secondary)
                                } else {
                                    Menu("Invite a friend", systemImage: "person.badge.plus") {
                                        ForEach(friends) { friend in
                                            Button(friend.peer.label) { upcoming = Invite(friend: friend, stay: stay.client_id, end: end) }
                                        }
                                    }
                                }
                            }
                        } else { Text("Start a parking timer to invite a friend.") }
                    }
                }
                ForEach(items) { timer in
                    Section {
                        FriendLabel(peer: timer.peer)
                        if let end = timer.ends_at { LabeledContent("Leave by", value: NYCTicketServices.timestamp(end)) }
                        if timer.role == "buddy" {
                            if let reminder = timer.remind_at {
                                LabeledContent("Reminder", value: NYCTicketServices.timestamp(reminder))
                            } else if timer.accepted { Text("Reminders muted").foregroundStyle(.secondary) }
                            Menu(timer.accepted ? "Change reminder" : "Accept & remind me") {
                                ForEach([5, 10, 15, 30, 60], id: \.self) { minutes in
                                    Button("\(minutes) minutes before") { respond(timer, minutes: minutes) }
                                }
                                Button("No reminder") { respond(timer, minutes: nil) }
                            }
                        } else {
                            Text(timer.accepted ? "Accepted" : "Waiting for your friend").foregroundStyle(.secondary)
                        }
                        Button(timer.role == "buddy" && !timer.accepted ? "Decline" : "Stop sharing", role: .destructive) {
                            action.run {
                                try await api.write(timer.path, method: "DELETE")
                                UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [timer.reminderID])
                                action.version += 1
                            }
                        }
                    } header: { Text(timer.role == "driver" ? "Your buddy" : "From a friend") }
                }
                Section {
                    Text("Changing or ending a stay stops sharing. A reminder may still fire while offline. Only future reminders are scheduled.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .id(action.version)
        .confirmationDialog("Share this deadline?", isPresented: Binding(get: { upcoming != nil }, set: { if !$0 { upcoming = nil } }),
                            titleVisibility: .visible, presenting: upcoming) { invite in
            Button("Invite @\(invite.friend.peer.handle)") {
                action.run {
                    guard let stay = parking.active, stay.client_id == invite.stay, stay.session?.end == invite.end,
                          invite.end > .now else { throw AccountError.invalid("Your stay changed. Review the new time.") }
                    try await api.write("friends/buddy/", ["connection_id":invite.id.socialKey,
                                                              "stay_id":invite.stay.socialKey,
                                                              "ends_at":invite.end.ISO8601Format()])
                    action.version += 1
                }
            }
        } message: { invite in
            Text("After accepting, your friend can see the deadline of \(invite.end.formatted(date: .abbreviated, time: .shortened)) and set a reminder.")
        }
        .alert("Allow notifications in Settings to use a reminder.", isPresented: $denied) { Button("OK") {} }
        .handling(action).navigationTitle("Parking Buddy")
    }

    private func respond(_ timer: BuddyTimer, minutes: Int?) {
        action.run {
            if minutes != nil {
                guard try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) else {
                    denied = true
                    return
                }
            }
            let fields: [String: Any] = ["minutes": minutes.map { $0 as Any } ?? NSNull()]
            try await api.write(timer.path + (timer.accepted ? "reminder/" : "accept/"), fields,
                                method: timer.accepted ? "PUT" : "POST")
            let refreshed = try await timers()
            action.version += 1
            if minutes != nil, refreshed.first(where: { $0.id == timer.id })?.reminderDate(now: .now) == nil {
                throw AccountError.invalid("The reminder time has passed. Choose a shorter lead time.")
            }
        }
    }
}
