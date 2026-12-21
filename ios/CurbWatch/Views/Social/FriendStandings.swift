import SwiftUI

struct FriendStandings: View {
    let api: SocialAPI
    private struct Score: Decodable, Identifiable {
        let rank, value: Int
        let handle: String
        let friendship_id: UUID?
        var id: String { handle }
    }
    private struct Results: Decodable {
        let start: String?
        let end: String
        let results: [Score]
        let next: String?
    }
    @State private var board = FriendBoard.all[0]
    @State private var period = "month"
    @State private var page = 1
    @State private var refresh = 0

    var body: some View {
        List {
            Section {
                Picker("Rank by", selection: $board) {
                    ForEach(FriendBoard.all) { option in
                        Text(LocalizedStringKey(option.title)).tag(option)
                    }
                }
                Picker("Period", selection: $period) {
                    Text("Month").tag("month")
                    Text("Year").tag("year")
                    if board.id != "most_improved" { Text("All time").tag("all") }
                }.pickerStyle(.segmented)
            }
            AccountContent(load: {
                try await api.get("friends/leaderboard/", query: [
                    .init(name: "board", value: board.id), .init(name: "period", value: period),
                    .init(name: "page", value: String(page))
                ]) as Results
            }) { response in
                Section {
                    if response.results.isEmpty {
                        ContentUnavailableView("No rankings yet", systemImage: "trophy",
                                               description: Text("Select monitored vehicles and share the matching stat and board with each other. Only complete periods qualify."))
                    }
                    ForEach(response.results) { entry in
                        HStack(spacing: 14) {
                            Text(entry.rank.formatted())
                                .font(.system(.title3, design: .rounded, weight: .bold))
                                .foregroundStyle(entry.rank == 1 ? Color.orange : .secondary)
                                .frame(width: 40, height: 40)
                                .background(.quaternary, in: .circle)
                                .accessibilityLabel("Rank \(entry.rank)")
                            VStack(alignment: .leading) {
                                Text(verbatim: "@\(entry.handle)").font(.headline)
                                if entry.friendship_id == nil { Text("You").font(.caption).foregroundStyle(.teal) }
                            }
                            Spacer()
                            Text(verbatim: board.score(entry.value)).font(.headline.monospacedDigit())
                        }.padding(.vertical, 3)
                    }
                    if response.next != nil || page > 1 {
                        HStack {
                            Button("Previous") { page -= 1 }.disabled(page == 1)
                            Spacer()
                            Button("More") { page += 1 }.disabled(response.next == nil)
                        }.buttonStyle(.borderless)
                    }
                } header: {
                    if let start = response.start { Text(verbatim: "\(start) – \(response.end)") }
                } footer: {
                    Text("Rankings use tickets on selected vehicles. Late reports can change a score.")
                }
            }.id("\(board.id)-\(period)-\(page)-\(refresh)")
            NavigationLink("Vehicles for stats") { SourceSelection(api: api) }
            NavigationLink("Awards & badges") { FriendAwards(api: api) }
        }
        .onChange(of: board) {
            page = 1
            if board.id == "most_improved", period == "all" { period = "month" }
        }
        .onChange(of: period) { page = 1 }
        .refreshable { refresh += 1 }
        .navigationTitle("Friend rankings")
    }
}

private struct FriendAwards: View {
    let api: SocialAPI
    private struct Badges: Decodable { let badges: [String]; let equipped: String? }
    private struct Awards: Decodable { let month: String; let awards: [String]; let finalized: Bool }
    @State private var action = CommunityAction()
    var body: some View {
        List {
            AccountContent(load: { try await api.get("friends/awards/") as Awards }) { result in
                Section {
                    if result.awards.isEmpty { Text("No awards this month").foregroundStyle(.secondary) }
                    ForEach(result.awards, id: \.self) { title in
                        Label(title.replacingOccurrences(of: "_", with: " ").capitalized, systemImage: "medal.fill")
                    }
                } header: { Text(verbatim: result.month) } footer: {
                    if !result.finalized { Text("Waiting for late reports.") }
                }
            }
            AccountContent(load: { try await api.get("friends/badges/") as Badges }) { result in
                Section {
                    if result.badges.isEmpty { Text("Your earned badges will appear here.") }
                    ForEach(result.badges, id: \.self) { badge in
                        let wearing = badge == result.equipped
                        Button {
                            let selection: Any = wearing ? NSNull() as Any : badge as Any
                            action.run {
                                try await api.write("friends/badges/", ["badge":selection], method: "PUT")
                                action.version += 1
                            }
                        } label: {
                            Label(badge.replacingOccurrences(of: "_", with: " ").capitalized,
                                  systemImage: wearing ? "checkmark.seal.fill" : "seal")
                        }.accessibilityValue(wearing ? "Selected" : "Not selected")
                    }
                } header: { Text("Badges") } footer: { Text("Choose a badge for your shared profile. Tap it again to clear it.") }
            }.id(action.version)
        }.handling(action).navigationTitle("Awards & badges")
    }
}

struct FriendActivity: View {
    let api: SocialAPI
    private struct Event: Decodable, Identifiable {
        let id: UUID
        let peer: FriendIdentity
        let day, event, value: String
        let reaction: String?
        var path: String { "friends/feed/\(id.socialKey)/" }
        var title: String {
            let parts = value.components(separatedBy: ":")
            let name = value.replacingOccurrences(of: "_", with: " ").capitalized
            switch event {
            case "ticket": return String(localized: "A new ticket was reported")
            case "streak": return String(localized: "\(value) days ticket-free")
            case "badge": return String(localized: "Earned \(name)")
            case "rank" where parts.count == 2:
                let board = FriendBoard.all.first { $0.id == parts[0] }?.title ?? parts[0]
                return String(localized: "Ranked #\(parts[1]) · \(board)")
            case "award": return String(localized: "Award · \(name)")
            default: return String(localized: "Activity update")
            }
        }
    }
    @State private var action = CommunityAction()
    @State private var reporting: Event?
    @State private var note = ""
    @State private var sent = false
    @State private var page = 1
    @State private var reported = false

    var body: some View {
        AccountContent(poll: page == 1, load: {
            try await api.get("friends/feed/", query: [.init(name: "page", value: String(page)),
                                                        .init(name: "sent", value: sent ? "true" : "false")]) as AccountPage<Event>
        }) { batch in
            List {
                Picker("Activity", selection: $sent) {
                    Text("From friends").tag(false)
                    Text("Shared by me").tag(true)
                }.pickerStyle(.segmented)
                if batch.results.isEmpty {
                    ContentUnavailableView("No updates yet", systemImage: "bubble.left.and.bubble.right",
                                           description: Text("Only activity shared with permission appears here."))
                }
                ForEach(batch.results) { entry in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            FriendLabel(peer: entry.peer)
                            Spacer()
                            Text(verbatim: entry.day).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(verbatim: entry.title).font(.headline)
                        if sent {
                            if let reaction = entry.reaction { Text("Reacted \(reaction)") }
                        } else {
                            HStack {
                                Menu {
                                    ForEach(["😂", "💀", "🫡", "😭", "🎉", "🎫"], id: \.self) { emoji in
                                        Button(emoji) { react(entry, emoji) }
                                    }
                                    if entry.reaction != nil { Button("Undo reaction") { react(entry, nil) } }
                                } label: {
                                    Label(entry.reaction ?? String(localized: "React"), systemImage: "face.smiling")
                                }.buttonStyle(.glass).controlSize(.small)
                                Spacer()
                                Button("Report", systemImage: "flag") { reporting = entry }
                                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                            }
                        }
                    }.padding(.vertical, 5)
                }
                if batch.next != nil || page > 1 {
                    HStack {
                        Button("Newer") { page -= 1 }.disabled(page == 1)
                        Spacer()
                        Button("Older") { page += 1 }.disabled(batch.next == nil)
                    }.buttonStyle(.borderless)
                }
            }
        }.id("\(action.version)-\(sent)-\(page)")
        .onChange(of: sent) { page = 1 }
        .alert("Report activity", isPresented: Binding(get: { reporting != nil }, set: { if !$0 { reporting = nil } }),
               presenting: reporting) { event in
            TextField("What happened?", text: $note)
            Button("Send report") {
                let message = note
                note = ""
                action.run {
                    try await api.write(event.path + "report/", ["message": message])
                    reported = true
                }
            }.disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) { note = "" }
        }
        .alert("Report received", isPresented: $reported) { Button("OK") {} }
        .handling(action).navigationTitle("Activity")
    }

    private func react(_ entry: Event, _ emoji: String?) {
        action.run {
            try await api.write(entry.path + "reaction/", ["reaction":emoji ?? ""], method: emoji == nil ? "DELETE" : "PUT")
            action.version += 1
        }
    }
}
