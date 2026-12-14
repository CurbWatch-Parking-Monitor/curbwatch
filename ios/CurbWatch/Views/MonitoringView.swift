import SwiftUI

struct MonitoringView: View {
    struct Subscription: Decodable, Identifiable {
        let id: UUID
        let plate: String
        let state: String
        let city: String
    }

    private struct Page<T: Decodable>: Decodable { let results: [T] }
    private struct City: Decodable { let code: String; let ticket_checks: Bool }
    private struct Enrollment: Encodable {
        let plate: String
        let state: String
        let city = "us-ny-syracuse"
        let confirmed = true
    }

    let vehicles: [Vehicle]
    @State private var subscriptions: [Subscription] = []
    @State private var available = false
    @State private var busy = false
    @State private var error: String?
    @State private var adding: Vehicle?
    @State private var stopping: Subscription?

    var body: some View {
        Form {
            Section("Monitored by this account") {
                if subscriptions.isEmpty { Text("No plates enrolled.") }
                ForEach(subscriptions) { item in
                    Button("Stop monitoring \(item.state) \(item.plate)", role: .destructive) { stopping = item }
                }
            }
            Section {
                if !available {
                    Text("Syracuse monitoring is currently unavailable.")
                } else if vehicles.isEmpty {
                    Text("Save a plate with its state in Vehicles first.")
                } else {
                    ForEach(vehicles) { vehicle in
                        if let state = vehicle.state {
                            if !subscriptions.contains(where: { $0.plate == vehicle.plate && $0.state == state.code }) {
                                Button("Monitor \(state.code) \(vehicle.plate)") { adding = vehicle }
                            }
                        } else {
                            Text("Set a state for \(vehicle.plate) in Vehicles first.")
                        }
                    }
                }
            } header: {
                Text("Syracuse")
            } footer: {
                Text("CurbWatch saves enrolled plates and checks them hourly. Syracuse matches by plate alone. Verify the tickets belong to you. Monitoring continues after sign-out or removing a local plate.")
            }
            if busy { ProgressView() }
            if let error {
                Text(error).foregroundStyle(.red)
                Button("Retry") { Task { await refresh() } }
            }
        }
        .disabled(busy)
        .navigationTitle("Ticket monitoring")
        .task { await refresh() }
        .confirmationDialog("Authorize recurring checks?", isPresented: Binding(
            get: { adding != nil }, set: { if !$0 { adding = nil } }
        ), presenting: adding) { vehicle in
            Button("Authorize hourly checks for \(vehicle.plate)") {
                guard let state = vehicle.state else { return }
                let data = Enrollment(plate: vehicle.plate, state: state.code)
                Task { await refresh(enroll: data) }
            }
        } message: { _ in
            Text("Only enroll a vehicle you’re authorized to monitor. CurbWatch stores its plate, state and ticket details and can notify you by email and push.")
        }
        .confirmationDialog("Remove this plate and its account tickets and notifications?", isPresented: Binding(
            get: { stopping != nil }, set: { if !$0 { stopping = nil } }
        ), titleVisibility: .visible, presenting: stopping) { item in
            Button("Stop monitoring", role: .destructive) { Task { await refresh(remove: item.id) } }
        }
    }

    private func refresh(enroll: Enrollment? = nil, remove: UUID? = nil) async {
        guard !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        let account = MobileAccount.shared
        do {
            if let enroll {
                _ = try await account.privateRequest("vehicles/", method: "POST", body: JSONEncoder().encode(enroll))
            }
            if let remove {
                _ = try await account.privateRequest("vehicles/\(remove.uuidString.lowercased())/", method: "DELETE")
            }
            let data = try await account.privateRequest("vehicles/")
            subscriptions = try JSONDecoder().decode(Page<Subscription>.self, from: data).results
            let cities = try await MobileAPI.shared.send("cities/", method: "GET")
            available = try JSONDecoder().decode(Page<City>.self, from: cities).results.contains {
                $0.code == "us-ny-syracuse" && $0.ticket_checks
            }
        } catch { self.error = error.localizedDescription }
    }
}
