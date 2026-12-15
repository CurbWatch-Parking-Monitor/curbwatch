import SentrySwift
import SwiftUI

struct MonitoringView: View {
    private struct Page<T: Decodable>: Decodable { let results: [T] }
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

    private struct Registration {
        var number = ""
        var state = PlateState(code: "MD")!
    }
    private struct Enrollment: Encodable {
        let plate: String
        let state: String
        let city: String
        var license_type: String? = nil
        let confirmed = true
    }

    let vehicles: [Vehicle]
    @State private var subscriptions: [MonitoredVehicle] = []
    @State private var available: Set<String> = []
    @State private var busy = false
    @State private var error: String?
    @State private var adding: Enrollment?
    @State private var stopping: MonitoredVehicle?
    @State private var agencies: [City] = []
    @State private var registrations: [String: Registration] = [:]
    @State private var countyPlate = ""
    @State private var countyState = PlateState(code: "MD")!
    @State private var buffaloPlate = ""
    @State private var buffaloState = PlateState.newYork
    @State private var dcPlate = ""
    @State private var dcState = PlateState(code: "DC")!
    @State private var nyPlate = ""
    @State private var nyState = PlateState.newYork
    @State private var nyType = ""

    var body: some View {
        Form {
            AccountPushSettings()
            nycEnrollment
            if available.contains(MontgomeryTicketServices.code) {
                plateEnrollment(name: "Montgomery County", code: MontgomeryTicketServices.code,
                                number: $countyPlate, state: $countyState)
            }
            marylandAgencies
            if available.contains(BuffaloTicketServices.code) {
                plateEnrollment(name: "Buffalo", code: BuffaloTicketServices.code,
                                number: $buffaloPlate, state: $buffaloState)
            }
            Section {
                if available.contains(DCTicketServices.code) {
                    TextField("Plate number", text: $dcPlate)
                    .onChange(of: dcPlate.isEmpty) { _, empty in
                        if !empty { Analytics.shared.record("vehicle_add_started", ["entry": "monitoring"]) }
                    }
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                    Picker("Registration state", selection: $dcState) {
                        ForEach(PlateState.byName) { state in
                            Text("\(state.name) (\(state.code))").tag(state)
                        }
                    }
                    Button("Monitor DC tickets") {
                        guard let plate = PlateText.validated(dcPlate) else { return }
                        adding = Enrollment(plate: plate, state: dcState.code, city: DCTicketServices.code)
                    }
                    .disabled(PlateText.validated(dcPlate) == nil || subscriptions.contains {
                        $0.city == DCTicketServices.code && $0.plate == PlateText.validated(dcPlate) && $0.state == dcState.code
                    })
                } else {
                    Text("DC monitoring is currently unavailable.")
                }
                DCTicketLinks()
            } header: {
                Text("Washington, DC")
            } footer: {
                Text("DC matches your plate and registration state. CurbWatch checks tickets currently due about once an hour. A ticket disappearing from the portal does not confirm it was paid.")
            }
            Section("Plates monitored by this account") {
                Text("Monitor up to five plates. Each plate and state counts once across all cities. Add up to three per hour and five in 24 hours. Stop monitoring a plate in every city to free a spot.")
                if subscriptions.isEmpty { Text("No plates enrolled.") }
                let groups = Dictionary(grouping: subscriptions, by: \.registration)
                ForEach(groups.keys.sorted(), id: \.self) { registration in
                    if let cities = groups[registration], let vehicle = cities.first {
                        VStack(alignment: .leading) {
                            Text(registration).font(.headline)
                            MonitoringNotificationsToggle(vehicle: vehicle, vehicles: $subscriptions)
                        }
                        ForEach(cities) { item in
                            Button("Stop monitoring \(item.label)", role: .destructive) { stopping = item }
                        }
                    }
                }
            }
            Section {
                if !available.contains("us-ny-syracuse") {
                    Text("Syracuse monitoring is currently unavailable.")
                } else if vehicles.isEmpty {
                    Text("Save a plate with its state in Vehicles first.")
                } else {
                    ForEach(vehicles) { vehicle in
                        if let state = vehicle.state {
                            if !subscriptions.contains(where: { $0.city == "us-ny-syracuse" && $0.plate == vehicle.plate && $0.state == state.code }) {
                                Button("Monitor \(state.code) \(vehicle.plate)") {
                                    adding = Enrollment(plate: vehicle.plate, state: state.code, city: "us-ny-syracuse")
                                }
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
        ), presenting: adding) { enrollment in
            Button(enrollment.city == NYCTicketServices.code ? "Authorize NYC checks for \(enrollment.plate)" : "Authorize hourly checks for \(enrollment.plate)") {
                if enrollment.city != "us-ny-syracuse" {
                    Analytics.shared.record("registration_entered", ["method": "typed", "correction": "not_applicable"])
                }
                Task { await refresh(enroll: enrollment) }
            }
        } message: { enrollment in
            if enrollment.city == NYCTicketServices.code {
                Text("Only enroll a vehicle you’re authorized to monitor. Checks expand to new locations unless they require separate permission. CurbWatch sends its plate, state and license type to NYC Open Data and saves matching parking tickets to your account. New tickets are published weekly. Alerts can arrive after the ticket date.")
            } else if let agency = agencies.first(where: { $0.code == enrollment.city }),
                      let provider = agency.summary?.provider, let name = agency.name {
                Text("Only enroll a vehicle you’re authorized to monitor. CurbWatch sends its plate and state to \(provider) for \(name) and saves ticket history to your account.")
            } else if enrollment.city == MontgomeryTicketServices.code {
                Text("Only enroll a vehicle you’re authorized to monitor. Checks expand to new locations unless they require separate permission. CurbWatch sends its plate and state to Montgomery County and saves matching tickets to your account.")
            } else if enrollment.city == BuffaloTicketServices.code {
                Text("Only enroll a vehicle you’re authorized to monitor. Checks expand to new locations unless they require separate permission. CurbWatch sends its plate and registration state to BuffaloNYBillPay and saves matching tickets to your account.")
            } else if enrollment.city == DCTicketServices.code {
                Text("Only enroll a vehicle you’re authorized to monitor. Checks expand to new locations unless they require separate permission. CurbWatch stores its plate, state and ticket details for alerts. DC DMV receives the plate and state; CapSolver receives only the CAPTCHA image.")
            } else {
                Text("Only enroll a vehicle you’re authorized to monitor. Checks expand to new locations unless they require separate permission. CurbWatch stores its plate, state and ticket details and can notify you by email and push.")
            }
        }
        .confirmationDialog("Stop checks here and remove this location’s tickets and notifications?", isPresented: Binding(
            get: { stopping != nil }, set: { if !$0 { stopping = nil } }
        ), titleVisibility: .visible, presenting: stopping) { item in
            Button("Stop monitoring", role: .destructive) { Task { await refresh(remove: item.id) } }
        }
    }

    private var marylandAgencies: some View {
        ForEach(agencies, id: \.code) { agency in
            let registration = Binding<Registration>(
                get: { registrations[agency.code] ?? Registration() },
                set: { registrations[agency.code] = $0 }
            )
            plateEnrollment(name: agency.name ?? agency.code, code: agency.code,
                            number: registration.number, state: registration.state, agency: agency.summary)
        }
    }

    private func plateEnrollment(
        name: String, code: String, number: Binding<String>, state: Binding<PlateState>,
        agency: AgencyInfo? = nil
    ) -> some View {
        let plate = PlateText.validated(number.wrappedValue)
        let county = code == MontgomeryTicketServices.code || agency != nil
        let states = PlateState.byName.filter { !county || !["AS", "GU", "MP", "PR", "VI"].contains($0.code) }
        return Section {
            TextField("\(name) plate number", text: number)
                    .onChange(of: number.wrappedValue.isEmpty) { _, empty in
                        if !empty { Analytics.shared.record("vehicle_add_started", ["entry": "monitoring"]) }
                    }
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
            Picker("Registration state", selection: state) {
                ForEach(states) { item in
                    Text("\(item.name) (\(item.code))").tag(item)
                }
            }
            Button("Monitor \(name) tickets") {
                guard let plate else { return }
                adding = Enrollment(plate: plate, state: state.wrappedValue.code, city: code)
            }
            .disabled(plate == nil || subscriptions.contains {
                $0.city == code && $0.plate == plate && $0.state == state.wrappedValue.code
            })
            NavigationLink("\(name) ticket history") {
                ScrollView { CitySubscriptions(code: code, name: name, entry: "monitoring").padding() }
                    .navigationTitle("\(name) parking tickets")
                    .sentryReplayMask()
            }
        } header: {
            Text(name)
        } footer: {
            if let agency, let provider = agency.provider {
                Text("\(provider) receives your plate and state. Checks run about hourly. Records can be delayed or incomplete.")
                if let portal = agency.portal, portal.scheme == "https" {
                    Link("Verify balances with \(name)", destination: portal).observingPortal("lookup")
                }
            } else if county {
                Text("Montgomery County receives your plate and state. Tickets can take up to seven days to appear.")
            } else {
                Text("BuffaloNYBillPay receives your plate and state. A missing ticket does not confirm payment.")
            }
        }
    }

    private var nycEnrollment: some View {
        Section {
            if available.contains(NYCTicketServices.code) {
                TextField("NYC plate number", text: $nyPlate)
                    .onChange(of: nyPlate.isEmpty) { _, empty in
                        if !empty { Analytics.shared.record("vehicle_add_started", ["entry": "monitoring"]) }
                    }
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                Picker("Registration state", selection: $nyState) {
                    ForEach(PlateState.byName) { state in
                        Text("\(state.name) (\(state.code))").tag(state)
                    }
                }
                Picker("License Type", selection: $nyType) {
                    Text("Choose a code").tag("")
                    ForEach(NYCTicketServices.types, id: \.self) { type in
                        Text(type).tag(type)
                    }
                }
                Button("Monitor NYC parking tickets") {
                    guard let plate = PlateText.validated(nyPlate) else { return }
                    adding = Enrollment(plate: plate, state: nyState.code, city: NYCTicketServices.code, license_type: nyType)
                }
                .disabled(nyType.isEmpty || PlateText.validated(nyPlate) == nil || subscriptions.contains {
                    $0.city == NYCTicketServices.code && $0.plate == PlateText.validated(nyPlate)
                        && $0.state == nyState.code && $0.license_type == nyType
                })
            } else {
                Text("NYC monitoring is currently unavailable.")
            }
            NavigationLink("NYC ticket history") {
                ScrollView { NYCTicketHistory(entry: "monitoring").padding() }.navigationTitle("NYC parking tickets")
                    .sentryReplayMask()
            }
            Link("Check with NYC Finance", destination: NYCTicketServices.lookup).observingPortal("lookup")
        } header: {
            Text("New York City")
        } footer: {
            Text("Match the license type on your registration, such as PAS for passenger plates. NYC publishes new and open tickets on Sundays and status changes Tuesday through Sunday. The first check saves existing tickets without sending alerts.")
        }
    }

    private func refresh(enroll: Enrollment? = nil, remove: UUID? = nil) async {
        guard !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        let account = AccountSession.shared
        do {
            if let enroll {
                _ = try await account.privateRequest("vehicles/", method: "POST", body: JSONEncoder().encode(enroll))
            }
            if let remove {
                _ = try await account.privateRequest("vehicles/\(remove.uuidString.lowercased())/", method: "DELETE")
            }
            subscriptions = try await account.monitoredVehicles()
            let cities = try await MobileAPI.shared.send("cities/", method: "GET")
            let enabled = try JSONDecoder().decode(Page<City>.self, from: cities).results.filter(\.ticket_checks)
            available = Set(enabled.map(\.code))
            agencies = enabled.filter {
                $0.code.hasPrefix("us-md-") && $0.summary?.ticket_only == true &&
                    $0.name != nil && $0.summary?.provider != nil
            }
        } catch { self.error = error.localizedDescription }
    }
}
