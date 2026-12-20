import SwiftUI

struct FriendGroup: Decodable, Identifiable {
    struct Member: Decodable, Identifiable {
        let id: UUID
        let profile: FriendIdentity
        let owner: Bool
    }
    struct Choices: Decodable { let metrics: Set<String>; let history: Bool }
    let id: UUID
    let name, state, audience: String
    let members, invitations: [Member]
    let choices: Choices
    var path: String { "friends/groups/\(id.socialKey)/" }
}

struct FriendChallenge: Decodable, Identifiable {
    struct Participant: Decodable {
        let profile: FriendIdentity
        let joined, mine: Bool
    }
    struct Score: Decodable {
        let profile: FriendIdentity
        let ticket_free: Bool?
        let longest_days, rank: Int?
        var label: String {
            guard let rank else { return String(localized: "Unranked") }
            if let days = longest_days { return String(localized: "#\(rank) · \(days) days") }
            if let clean = ticket_free { return clean ? String(localized: "Ticket-free") : String(localized: "Ticket reported") }
            return String(localized: "Unranked")
        }
    }
    let id: UUID
    let group_id: UUID?
    let owner: FriendIdentity
    let kind, start, end, rules, state, audience: String
    let participants: [Participant]
    let progress: [Score]?
    var path: String { "friends/challenges/\(id.socialKey)/" }
    var title: String {
        if kind == "ticket_free_month" { return String(localized: "Ticket-free month") }
        if let peer = participants.first(where: { !$0.mine })?.profile {
            return String(localized: "Streak race with @\(peer.handle)")
        }
        return String(localized: "Streak race")
    }

    static var eastern: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    static func startDate(forGroup: Bool, now: Date) -> String {
        let calendar = eastern
        let next = forGroup ? calendar.dateInterval(of: .month, for: now)!.end : calendar.dateInterval(of: .day, for: now)!.end
        let c = calendar.dateComponents([.year, .month, .day], from: next)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
}

struct ChallengeHub: View {
    let api: SocialAPI
    private struct Hub {
        let friends: [FriendConnection]
        let challenges: [FriendChallenge]
        let groups: [FriendGroup]
    }
    @State private var rival: FriendConnection?
    @State private var groupName = ""
    @State private var action = CommunityAction()
    @State private var creating = false

    var body: some View {
        AccountContent(poll: true, load: {
            try await Hub(friends: api.list("friends/"), challenges: api.list("friends/challenges/"),
                          groups: api.list("friends/groups/"))
        }) { hub in
            List {
                CommunityBanner(symbol: "flag.checkered", title: String(localized: "Keep the streak"),
                                subtitle: String(localized: "Go head-to-head for 30 days or try a ticket-free month together."))
                Section {
                    ForEach(hub.challenges) { challenge in
                        NavigationLink { ChallengeDetail(api: api, path: challenge.path) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: challenge.title).font(.headline)
                                Text(verbatim: "\(challenge.state.capitalized) · \(challenge.start)")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if hub.friends.isEmpty {
                        Text("Connect with a friend to start a race.").foregroundStyle(.secondary)
                    } else {
                        Menu("Start a streak race", systemImage: "flag") {
                            ForEach(hub.friends) { friend in
                                Button(friend.peer.label) { rival = friend }
                            }
                        }
                    }
                } header: { Text("Challenges") } footer: {
                    Text("Both friends must share streaks and join before the start. Everyone reviews the invite, including the organizer.")
                }
                Section("Private groups") {
                    ForEach(hub.groups) { group in
                        NavigationLink { GroupDetail(api: api, path: group.path) } label: {
                            LabeledContent { Text(verbatim: group.state.capitalized) } label: { Text(verbatim: group.name) }
                        }
                    }
                    Button("Create group", systemImage: "person.3") { creating = true }
                }
            }
        }
        .id(action.version)
        .alert("Create a private group", isPresented: $creating) {
            TextField("Group name", text: $groupName)
            Button("Create") {
                let name = groupName
                action.run {
                    try await api.write("friends/groups/", ["name":name])
                    groupName = ""
                    action.version += 1
                }
            }.disabled(groupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || groupName.count > 50)
            Button("Cancel", role: .cancel) { groupName = "" }
        } message: { Text("Members and invitees can see each other’s handles. Stats stay private until you opt in.") }
        .confirmationDialog("Invite to a 30-day streak race starting tomorrow (Eastern time)?",
                            isPresented: Binding(get: { rival != nil }, set: { if !$0 { rival = nil } }),
                            titleVisibility: .visible, presenting: rival) { friend in
            Button("Invite @\(friend.peer.handle)") {
                let start = FriendChallenge.startDate(forGroup: false, now: .now)
                action.run {
                    try await api.write("friends/challenges/", ["connection_id": friend.id.socialKey, "start": start])
                    action.version += 1
                }
            }
        }
        .handling(action).navigationTitle("Challenges")
    }
}

private struct ChallengeDetail: View {
    let api: SocialAPI
    let path: String
    @Environment(\.dismiss) private var dismiss
    @State private var action = CommunityAction()
    @State private var leaving = false

    var body: some View {
        AccountContent(poll: true, load: { try await api.get(path) as FriendChallenge }) { challenge in
            List {
                Section {
                    Text(verbatim: challenge.title).font(.headline)
                    Text(verbatim: "\(challenge.start) – \(challenge.end)").font(.subheadline).foregroundStyle(.secondary)
                    Text(verbatim: challenge.rules)
                }
                Section("Who can see your result") {
                    ForEach(challenge.participants, id: \.profile.handle) { person in
                        HStack {
                            FriendLabel(peer: person.profile)
                            Spacer()
                            Text(person.joined ? "Joined" : "Invited").font(.caption)
                        }
                    }
                    if challenge.participants.contains(where: { $0.mine && !$0.joined }),
                       challenge.state == "invited" || challenge.state == "scheduled" {
                        Button("Join this challenge") {
                            action.run {
                                try await api.write(path + "join/", ["audience":challenge.audience])
                                action.version += 1
                            }
                        }
                    }
                }
                if let progress = challenge.progress, !progress.isEmpty {
                    Section {
                        ForEach(progress, id: \.profile.handle) { score in
                            LabeledContent("@\(score.profile.handle)", value: score.label)
                        }
                    } header: { Text("Results") } footer: { Text("Results can change as late reports arrive.") }
                }
                Button("Leave or cancel", role: .destructive) { leaving = true }
                    .confirmationDialog("Leaving ends a head-to-head race. If you organized a group challenge, it ends for everyone.",
                                        isPresented: $leaving, titleVisibility: .visible) {
                        Button("Leave challenge", role: .destructive) {
                            action.run {
                                try await api.write(path, method: "DELETE")
                                dismiss()
                            }
                        }
                    }
            }
        }.id(action.version).handling(action).navigationTitle("Challenge")
    }
}

private struct GroupDetail: View {
    let api: SocialAPI
    let path: String
    @State private var action = CommunityAction()
    @State private var leaving = false
    @State private var start = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        AccountContent(poll: true, load: { try await api.get(path) as FriendGroup }) { group in
            List {
                Section {
                    Text(verbatim: group.name).font(.title2.bold())
                    ForEach(group.members) { person in
                        HStack {
                            FriendLabel(peer: person.profile)
                            if person.owner { Spacer(); Text("Owner").font(.caption) }
                        }.swipeActions {
                            if group.state == "owner" && !person.owner {
                                Button("Remove", role: .destructive) { remove(person) }
                            }
                        }
                    }
                } footer: { Text("Members and future invitees can see your name and handle. Ticket-free months need ticket counts shared both here and between friends.") }
                if group.state == "owner" {
                    Section {
                        ForEach(group.invitations) { person in
                            HStack {
                                FriendLabel(peer: person.profile)
                                Spacer()
                                Button("Revoke") { remove(person) }
                            }
                        }
                        NavigationLink("Invite a friend") { GroupInvites(api: api, group: group) }
                        Button("Start a ticket-free month") { start = true }.disabled(group.members.count < 2)
                            .confirmationDialog("Invite current members to next month’s challenge?", isPresented: $start, titleVisibility: .visible) {
                                Button("Invite group") {
                                    let date = FriendChallenge.startDate(forGroup: true, now: .now)
                                    action.run {
                                        try await api.write("friends/challenges/", ["group_id":group.id.socialKey, "start":date])
                                        dismiss()
                                    }
                                }
                            }
                    }
                }
                NavigationLink(group.state == "invited" ? "Review & join" : "Group privacy") {
                    GroupChoices(api: api, group: group,
                                 choices: FriendChoices(metrics: group.choices.metrics, history: group.choices.history))
                }
                if group.state != "invited" {
                    NavigationLink("Group Wrapped") { WrappedPage(api: api, group: group) }
                }
                Button(group.state == "owner" ? "Dissolve group" : "Leave or decline", role: .destructive) { leaving = true }
                    .confirmationDialog(group.state == "owner" ? "Dissolve this group for everyone?" : "Leave this group?",
                                        isPresented: $leaving, titleVisibility: .visible) {
                        Button("Confirm", role: .destructive) {
                            action.run {
                                try await api.write(path, method: "DELETE")
                                dismiss()
                            }
                        }
                    }
            }
        }.id(action.version).handling(action).navigationTitle("Group")
    }

    private func remove(_ person: FriendGroup.Member) {
        action.run {
            try await api.write(path + "members/\(person.id.socialKey)/", method: "DELETE")
            action.version += 1
        }
    }
}

private struct GroupInvites: View {
    let api: SocialAPI
    let group: FriendGroup
    @State private var action = CommunityAction()
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        AccountContent(load: {
            let all: [FriendConnection] = try await api.list("friends/")
            let handles = Set((group.members + group.invitations).map(\.profile.handle))
            return all.filter { !handles.contains($0.peer.handle) }
        }) { options in
            List {
                if options.isEmpty { Text("No other friends to invite.") }
                ForEach(options) { friend in
                    Button("Invite @\(friend.peer.handle)") {
                        action.run {
                            try await api.write(group.path + "invitations/", ["connection_id":friend.id.socialKey])
                            dismiss()
                        }
                    }
                }
            }
        }.handling(action).navigationTitle("Invite to group")
    }
}

private struct GroupChoices: View {
    let api: SocialAPI
    let group: FriendGroup
    @State var choices: FriendChoices
    @State private var action = CommunityAction()
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let joining = group.state == "invited"
        Form {
            Section("Members") {
                ForEach(group.members) { member in FriendLabel(peer: member.profile) }
            }
            MetricOptions(choices: $choices, group: true)
            Section {
                Button(joining ? "Join group" : "Save choices") {
                    var body: [String: Any] = ["metrics":choices.metrics.sorted(), "history":choices.history]
                    if joining { body["audience"] = group.audience }
                    action.run {
                        try await api.write(group.path + (joining ? "join/" : "metrics/"), body, method: joining ? "POST" : "PUT")
                        dismiss()
                    }
                }
            } footer: { Text("Changes to group sharing reset everyone’s Wrapped approvals.") }
        }.handling(action).navigationTitle(Text(verbatim: group.name))
    }
}
