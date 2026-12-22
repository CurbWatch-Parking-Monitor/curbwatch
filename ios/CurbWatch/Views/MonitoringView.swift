import SentrySwift
import SwiftUI

struct MonitoringView: View {
    private struct AgencyInfo: Decodable {
        let ticket_only: Bool?
        let provider: String?
        let portal: URL?
    }

    private struct City: Decodable {
        let code: String
        let ticket_checks: Bool
        let name: String?
        let summary: AgencyInfo?
    }

    private struct AgencyConsent: Encodable {
        let city: String
        let plate: String
        let state: String
        let confirmed = true
    }

    let model: RiskModel
    @State private var agencies: [City] = []
    @State private var authorizing: City?
    private struct Cities: Decodable { let results: [City] }

    @State private var subscriptions: [MonitoredVehicle] = []
    @State private var registration = ""
    @State private var available = false
    @State private var busy = false
    @State private var error: String?
    @State private var adding: GarageRegistration?
    @State private var stopping: MonitoredVehicle?
    @State private var plate = ""
    @State private var state = PlateState.newYork
    @State private var license = ""

    private var locations: [MonitoredVehicle] {
        subscriptions.filter { $0.registration == registration }
    }

    var body: some View {
        Form {
            if let vehicle = locations.first {
                Section {
                    Picker("Vehicle", selection: $registration) {
                        ForEach(Set(subscriptions.map(\.registration)).sorted(), id: \.self) { name in
                            Text(name).tag(name)
                        }
                    }
                    NavigationLink("Ticket history") {
                        MonitoringHistory(locations: locations)
                            .sentryReplayMask()
                    }
                    MonitoringNotificationsToggle(vehicle: vehicle, vehicles: $subscriptions)
                        .id(vehicle.id)
                    agencyPermissions(vehicle)
                    Button("Stop monitoring \(registration)", role: .destructive) { stopping = vehicle }
                }
                FortCollinsCheck(vehicle: vehicle)
                    .id(vehicle.id)
                    .sentryReplayMask()
            }
            if available {
                enrollment
            } else if !busy && error == nil {
                Text("New monitoring is currently unavailable.")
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
        .confirmationDialog("Authorize recurring checks in all supported locations, including future ones?", isPresented: Binding(
            get: { adding != nil }, set: { if !$0 { adding = nil } }
        ), titleVisibility: .visible, presenting: adding) { item in
            Button("Authorize checks for \(item.state) \(item.plate)") {
                Analytics.shared.record("registration_entered", ["method": "typed", "correction": "not_applicable"])
                Task { await refresh(enroll: item) }
            }
        } message: { _ in
            Text("CurbWatch shares registration details with ticket services, including your license type with NYC Open Data, and saves matching tickets to your account.")
        }
        .confirmationDialog("Authorize recurring checks with this agency?", isPresented: Binding(
            get: { authorizing != nil }, set: { if !$0 { authorizing = nil } }
        ), titleVisibility: .visible, presenting: authorizing) { agency in
            if let vehicle = locations.first {
                Button("Authorize \(agency.name ?? agency.code) for \(vehicle.registration)") {
                    let consent = AgencyConsent(city: agency.code, plate: vehicle.plate, state: vehicle.state)
                    Task { await refresh(consent: consent) }
                }
            }
        } message: { agency in
            Text("\(agency.summary?.provider ?? agency.code) receives your plate and registration state for hourly checks. CurbWatch saves matching tickets to your account.")
        }
        .confirmationDialog("Stop monitoring this plate everywhere?", isPresented: Binding(
            get: { stopping != nil }, set: { if !$0 { stopping = nil } }
        ), titleVisibility: .visible, presenting: stopping) { item in
            Button("Stop monitoring \(item.registration)", role: .destructive) {
                Task { await refresh(remove: item.id) }
            }
        } message: { _ in
            Text("This deletes its account tickets and notifications in all locations. Your garage entry stays saved.")
        }
    }

    @ViewBuilder
    private func agencyPermissions(_ vehicle: MonitoredVehicle) -> some View {
        let pending = agencies.filter { agency in !locations.contains { $0.city == agency.code } }
        if !pending.isEmpty && !["AS", "GU", "MP", "PR", "VI"].contains(vehicle.state) {
            DisclosureGroup("Additional permissions") {
                Text("These Maryland agencies require separate permission for hourly checks.")
                ForEach(pending, id: \.code) { agency in
                    Button("Authorize \(agency.name ?? agency.code)") { authorizing = agency }
                        .buttonStyle(.borderless)
                }
            }
        }
    }

    private var enrollment: some View {
        Section {
            TextField("Plate number", text: $plate)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .onChange(of: plate.isEmpty) { _, empty in
                    if !empty { Analytics.shared.record("vehicle_add_started", ["entry": "monitoring"]) }
                }
            Picker("Registration state", selection: $state) {
                ForEach(PlateState.byName) { item in
                    Text("\(item.name) (\(item.code))").tag(item)
                }
            }
            Picker("License Type", selection: $license) {
                Text("Choose a code").tag("")
                ForEach(NYCTicketServices.types, id: \.self) { code in
                    Text(code == "PAS" ? "PAS · Passenger" : code == "COM" ? "COM · Commercial" : code).tag(code)
                }
            }
            Button("Authorize recurring checks") {
                guard let number = PlateText.validated(plate) else { return }
                adding = GarageRegistration(plate: number, state: state.code, license_type: license)
            }
            .disabled(PlateText.validated(plate) == nil || license.isEmpty)
        } header: {
            Text("Monitor a plate")
        } footer: {
            Text("Checks cover all supported locations, including new ones as they’re added. Some Maryland agencies require separate permission. Only monitor vehicles you own or have permission to manage. Monitor up to five plates. Add up to three per hour and five in 24 hours.")
        }
    }

    private func refresh(enroll: GarageRegistration? = nil, remove: UUID? = nil, consent: AgencyConsent? = nil) async {
        guard !busy, let owner = AccountSession.shared.user?.id else { return }
        busy = true
        error = nil
        defer { busy = false }
        let account = AccountSession.shared
        do {
            if let enroll {
                try await account.monitorGaragePlate(enroll, owner: owner)
                await model.reloadAccount()
                registration = "\(enroll.state) \(enroll.plate)"
                plate = ""
                license = ""
            }
            if let consent {
                _ = try await account.privateRequest("vehicles/", method: "POST", body: JSONEncoder().encode(consent))
            }
            if let remove {
                _ = try await account.privateRequest("vehicles/garage/\(remove.uuidString.lowercased())/", method: "DELETE")
            }
            subscriptions = try await account.monitoredVehicles()
            if locations.isEmpty { registration = subscriptions.first?.registration ?? "" }
            let cities = try await AccountSession.shared.privateRequest("cities/")
            let enabled = try JSONDecoder().decode(Cities.self, from: cities).results.filter(\.ticket_checks)
            available = enabled.contains { $0.summary?.ticket_only != true }
            agencies = enabled.filter { $0.summary?.ticket_only == true && $0.name != nil && $0.summary?.provider != nil }
        } catch { self.error = error.localizedDescription }
    }
}

private struct FortCollinsCheck: View {
    let vehicle: MonitoredVehicle
    @State private var confirming = false
    @State private var checking = false
    @State private var message: String?

    var body: some View {
        Section {
            Button("Check Fort Collins once") { confirming = true }
                .disabled(checking)
                .confirmationDialog("Send \(vehicle.registration) to Fort Collins Parking Services (T2)?",
                                    isPresented: $confirming, titleVisibility: .visible) {
                    Button("Check once") { Task { await check() } }
                } message: {
                    Text("CurbWatch won’t save the response or start recurring checks. If the result is unclear, authorized staff can find this registration for up to 24 hours.")
                }
            if checking { ProgressView() }
        } footer: {
            Text(message ?? "Check for a vehicle match in Fort Collins, CO. Ticket details aren’t available yet.")
        }
    }

    private func check() async {
        guard !checking else { return }
        checking = true
        message = nil
        defer { checking = false }
        do {
            let reply = try await AccountSession.shared.checkFortCollinsOnce(vehicle)
            switch reply.result {
            case .noVehicleMatch:
                message = "Fort Collins found no matching vehicle. Check the plate and state. Recent tickets may take until the next business day to appear."
            case .reviewRequired:
                message = "CurbWatch couldn’t verify the result. Contact Fort Collins Parking Services to check for tickets."
            }
        } catch {
            message = "Fort Collins could not check this registration. Try again later."
        }
    }
}

private struct MonitoringHistory: View {
    let locations: [MonitoredVehicle]
    @State private var selected: UUID?

    var body: some View {
        List {
            if let item = locations.first(where: { $0.id == selected }) ?? locations.first {
                Picker("Ticket location", selection: Binding(get: { item.id }, set: { selected = $0 })) {
                    ForEach(locations) { vehicle in
                        Text([vehicle.locationName, vehicle.license_type ?? ""].filter { !$0.isEmpty }.joined(separator: " ")).tag(vehicle.id)
                    }
                }
                RegistrationHistory(vehicle: item).id(item.id)
            }
        }
        .navigationTitle("Ticket history")
        .onAppear { Analytics.shared.record("ticket_history_viewed", ["entry": "monitoring"]) }
    }
}
