import SwiftUI

struct SourceSelection: View {
    let api: SocialAPI
    struct Selection: Decodable {
        let vehicles, excluded: Set<UUID>
    }
    struct Match: Decodable, Identifiable {
        let public_id: UUID
        let vehicle: UUID
        let number: String
        var id: UUID { public_id }
    }

    var body: some View {
        AccountContent(load: {
            let choices: Selection = try await api.get("friends/selection/")
            let vehicles: [MonitoredVehicle] = try await api.list("vehicles/")
            let tickets: [Match] = vehicles.isEmpty ? [] : try await api.list("tickets/")
            return (choices, vehicles, tickets)
        }) { values in
            SourceEditor(api: api, vehicles: values.1, matches: values.2,
                         selected: values.0.vehicles, excluded: values.0.excluded)
        }.navigationTitle("Vehicles for stats")
    }
}

private struct SourceEditor: View {
    let api: SocialAPI
    let vehicles: [MonitoredVehicle]
    let matches: [SourceSelection.Match]
    @State var selected: Set<UUID>
    @State var excluded: Set<UUID>
    @State private var action = CommunityAction()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let included = matches.filter { selected.contains($0.vehicle) }
        Form {
            Section {
                ForEach(vehicles) { vehicle in
                    Toggle(isOn: membership(vehicle.id, in: $selected)) { Text(verbatim: vehicle.label) }
                }
                if vehicles.isEmpty {
                    Text("Enable ticket monitoring for a vehicle in Settings to get started.")
                }
            } header: { Text("Tickets on your selected vehicles") } footer: {
                Text("These records power rankings and Wrapped. Your selections stay private. Changing them clears your equipped badge and previous shared activity.")
            }
            if !included.isEmpty {
                Section {
                    DisclosureGroup("Exclude incorrect matches") {
                        ForEach(included) { ticket in
                            Toggle(isOn: membership(ticket.id, in: $excluded)) {
                                Text(verbatim: "#\(ticket.number)")
                                if let label = vehicles.first(where: { $0.id == ticket.vehicle })?.label {
                                    Text(verbatim: label).font(.caption)
                                }
                            }
                        }
                    }
                } footer: { Text("Switch on a ticket to leave it out of your stats.") }
            }
            if !vehicles.isEmpty {
                Button("Save choices") {
                    let omissions = excluded.intersection(included.map(\.id))
                    let body = ["vehicles":selected.map(\.socialKey), "excluded":omissions.map(\.socialKey)]
                    action.run {
                        try await api.write("friends/selection/", body, method: "PUT")
                        dismiss()
                    }
                }
            }
        }.handling(action)
    }
}

func membership<T: Hashable & Sendable>(_ value: T, in choices: Binding<Set<T>>) -> Binding<Bool> {
    Binding(get: { choices.wrappedValue.contains(value) }, set: { enabled in
        if enabled { choices.wrappedValue.insert(value) }
        else { choices.wrappedValue.remove(value) }
    })
}

struct FriendDetail: View {
    let api: SocialAPI
    let item: FriendConnection
    @Environment(\.dismiss) private var dismiss
    @State private var action = CommunityAction()
    @State private var remove = false
    private struct Comparison: Decodable { let peer, me: SharedStats }
    private struct Mute: Decodable { let muted: Bool }

    var body: some View {
        List {
            Section {
                FriendLabel(peer: item.peer)
                if let since = item.accepted_at.flatMap(accountDate) {
                    LabeledContent("Friends since", value: since.formatted(date: .abbreviated, time: .omitted))
                }
                NavigationLink("What I share") {
                    AccountContent(load: { try await api.get(item.path + "sharing/") as FriendChoices }) { current in
                        SharingEditor(api: api, item: item, choices: current)
                    }.navigationTitle("What I share")
                }
            }
            AccountContent(load: { try await api.get(item.path + "compare/") as Comparison }) { stats in
                StatsSection(title: item.peer.label, stats: stats.peer)
                if stats.peer.window != nil && stats.peer.window?.empty != true {
                    StatsSection(title: String(localized: "You · same dates"), stats: stats.me)
                }
            }
            Section {
                AccountContent(load: { try await api.get(item.path + "mute/") as Mute }) { mute in
                    Button(mute.muted ? "Unmute activity" : "Mute activity") {
                        action.run {
                            try await api.write(item.path + "mute/", ["muted": !mute.muted], method: "PUT")
                            action.version += 1
                        }
                    }
                }.id(action.version)
                Button("Remove friend", role: .destructive) { remove = true }
                BlockButton(api: api, item: item, action: action) { dismiss() }
            }
        }
        .confirmationDialog("End this friendship and stop sharing?", isPresented: $remove, titleVisibility: .visible) {
            Button("Remove friend", role: .destructive) {
                action.run {
                    try await api.write(item.path, method: "DELETE")
                    dismiss()
                }
            }
        }
        .handling(action)
        .navigationTitle(Text(verbatim: "@\(item.peer.handle)"))
    }
}

struct MetricOptions: View {
    @Binding var choices: FriendChoices
    var group = false
    private let titles = ["counts":"Ticket counts", "fines":"Fines", "payments":"Payments",
                          "streaks":"Ticket-free streaks", "categories":"Ticket categories",
                          "badges":"Badges", "activity":"Activity updates"]
    var body: some View {
        Section {
            ForEach(titles.keys.sorted(), id: \.self) { key in
                if !group || key != "activity" {
                    Toggle(LocalizedStringKey(titles[key] ?? key), isOn: Binding(
                        get: { choices.metrics.contains(key) }, set: { choices.select(key, enabled: $0) }))
                }
            }
            Toggle("Include earlier history", isOn: $choices.history)
        } header: { Text("Share with them") } footer: {
            Text("Earlier history includes records from before you connected. Streaks may reveal when a ticket occurred.")
        }
    }
}

private struct SharingEditor: View {
    let api: SocialAPI
    let item: FriendConnection
    @State var choices: FriendChoices
    @State private var preview: SharedStats?
    @State private var action = CommunityAction()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            FriendLabel(peer: item.peer)
            MetricOptions(choices: $choices)
            Section {
                ForEach(FriendBoard.all) { board in
                    Toggle(LocalizedStringKey(board.title), isOn: membership(board.id, in: $choices.boards))
                        .disabled(!choices.metrics.contains(board.metric))
                }
            } header: { Text("Rankings") } footer: {
                Text("Allow a stat above to unlock its rankings. You choose each board separately.")
            }
            if !choices.extra_badges.isEmpty {
                Button("Clear extra badge permissions") { choices.extra_badges.removeAll() }
            }
            if let preview {
                StatsSection(title: String(localized: "Preview for @\(item.peer.handle)"), stats: preview)
                Button("Confirm sharing choices") { save(choices) }
            } else {
                Button("Preview what they’ll see") {
                    let fields = choices.fields
                    action.run {
                        let result = try await api.write(item.path + "sharing/preview/", fields)
                        preview = try JSONDecoder().decode(SharedStats.self, from: result)
                    }
                }
            }
            Button("Stop sharing all stats", role: .destructive) { save(FriendChoices()) }
        }
        .onChange(of: choices) { preview = nil }
        .handling(action)
    }

    private func save(_ choices: FriendChoices) {
        action.run {
            try await api.write(item.path + "sharing/", choices.fields, method: "PUT")
            dismiss()
        }
    }
}

struct StatsSection: View {
    let title: String
    let stats: SharedStats
    var body: some View {
        Section {
            if stats.window?.empty == true {
                Text("No shared days yet.")
            } else {
                if let window = stats.window, let end = window.end {
                    Text(verbatim: "\(window.start ?? String(localized: "All history")) – \(end)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let count = stats.counts {
                    StatValue(title: "Dated tickets", metric: count, value: count.total?.formatted())
                    if let unknown = count.unknown_dates, unknown > 0 { LabeledContent("Undated", value: unknown.formatted()) }
                }
                if let fine = stats.fines { StatValue(title: "Base fines", metric: fine, value: fine.total_cents.map(socialMoney)) }
                if let paid = stats.payments { StatValue(title: "Reported payments", metric: paid, value: paid.total_cents.map(socialMoney)) }
                if let run = stats.streaks {
                    StatValue(title: "Longest streak", metric: run, value: run.longest_days.map { String(localized: "\($0) days") })
                }
                if let category = stats.categories { StatValue(title: "Top category", metric: category, value: category.top) }
                if let badges = stats.badges {
                    ForEach(badges, id: \.self) { badge in
                        Label(badge.replacingOccurrences(of: "_", with: " ").capitalized, systemImage: "medal")
                    }
                }
                if stats.counts == nil && stats.fines == nil && stats.payments == nil &&
                    stats.streaks == nil && stats.categories == nil && (stats.badges ?? []).isEmpty {
                    Text("No stats shared yet.").foregroundStyle(.secondary)
                }
            }
        } header: { Text(verbatim: title) } footer: {
            if stats.window?.delayed == true { Text("Some reports are delayed. Figures can change.") }
        }
    }
}

private struct StatValue: View {
    let title: LocalizedStringKey
    let metric: SharedStats.Metric
    let value: String?
    var body: some View {
        LabeledContent {
            VStack(alignment: .trailing) {
                Text(verbatim: value ?? String(localized: "Unavailable"))
                if !metric.complete { Text("Partial").font(.caption).foregroundStyle(.secondary) }
            }
        } label: { Text(title) }
    }
}
