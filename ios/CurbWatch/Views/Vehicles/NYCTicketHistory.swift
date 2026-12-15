import SwiftUI

struct NYCTicketHistory: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let user = AccountSession.shared.user {
                CitySubscriptions(code: NYCTicketServices.code, name: "NYC").id(user.id)
            } else {
                Text("Sign in before adding a vehicle for automatic ticket monitoring.")
            }
            Text("NYC publishes new tickets weekly. Some tickets may be missing or delayed. Check with NYC Finance before relying on a balance.")
                .font(.footnote).foregroundStyle(.secondary)
            Link("Check with NYC Finance", destination: NYCTicketServices.lookup)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct CitySubscriptions: View {
    let code: String
    let name: String
    @State private var vehicles: [MonitoredVehicle] = []
    @State private var selected: UUID?
    @State private var error: String?
    @State private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if loading {
                ProgressView("Loading \(name) vehicles…")
            } else if let error {
                Text(error)
            } else if let vehicle = vehicles.first(where: { $0.id == selected }) {
                if vehicles.count > 1 {
                    Picker("Vehicle", selection: $selected) {
                        ForEach(vehicles) { Text($0.label).tag(Optional($0.id)) }
                    }
                } else {
                    Text(vehicle.label).font(.headline)
                }
                MonitoringNotificationsToggle(vehicle: vehicle, vehicles: $vehicles)
                    .id(vehicle.id)
                if code == NYCTicketServices.code, let published = vehicle.source_updated_at {
                    Text("NYC data updated \(NYCTicketServices.timestamp(published))")
                }
                if let checked = vehicle.last_success {
                    Text("Last checked \(NYCTicketServices.timestamp(checked))")
                } else {
                    Text("Waiting for the first successful check.")
                }
                if (vehicle.failures ?? 0) > 0 {
                    Text("The latest check failed. CurbWatch will retry.").foregroundStyle(.secondary)
                }
                if vehicle.last_success != nil {
                    VehicleTicketHistory(vehicle: vehicle.id).id(vehicle.id)
                }
            } else {
                Text("No \(name) plates enrolled. Add a vehicle to start monitoring.")
            }
            if !loading {
                Button("Refresh history") { Task { await load() } }
            }
        }.task { await load() }
    }

    private func load() async {
        loading = true
        error = nil
        defer { loading = false }
        do {
            let all = try await AccountSession.shared.monitoredVehicles()
            vehicles = all.filter { $0.city == code }
            if !vehicles.contains(where: { $0.id == selected }) { selected = vehicles.first?.id }
        } catch { self.error = error.localizedDescription }
    }
}

private struct VehicleTicketHistory: View {
    let vehicle: UUID
    @State private var tickets: [MonitoredTicket] = []
    @State private var next: Int? = 1
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if tickets.isEmpty && next == nil {
                Text("No matching parking tickets in your account history.")
            }
            ForEach(tickets) { ticket in
                let details = ticket.details
                VStack(alignment: .leading, spacing: 5) {
                    Divider()
                    Text(details.description).font(.headline)
                    Text("Summons \(ticket.number)").textSelection(.enabled)
                    if let date = details.issue_day ?? details.issued_on { Text("Issued \(date)") }
                    Text(details.status)
                    if let fine = details.fine_cents {
                        Text("Fine \(Double(fine) / 100, format: .currency(code: "USD"))")
                    }
                    if let balance = details.balance_cents {
                        Text("Last reported balance \(Double(balance) / 100, format: .currency(code: "USD"))")
                    } else if details.status != "Balance unavailable" {
                        Text("Balance unavailable")
                    }
                }
            }
            if let error { Text(error) }
            if busy {
                ProgressView()
            } else if next != nil {
                Button(error == nil ? "Load more tickets" : "Retry") { Task { await load() } }
            }
        }.task { if tickets.isEmpty { await load() } }
    }

    private func load() async {
        guard !busy, let page = next else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            let result = try await AccountSession.shared.monitoredTickets(vehicle: vehicle, page: page)
            let seen = Set(tickets.map(\.id))
            tickets.append(contentsOf: result.tickets.filter { !seen.contains($0.id) })
            next = result.hasMore ? page + 1 : nil
        } catch { self.error = error.localizedDescription }
    }
}
