import SwiftUI

/// One vehicle: its plate, what's owed and paid, its last check, and every ticket on record,
/// newest first. The options menu checks it, renames it, sets its plate's state or removes it.
struct VehicleDetailPage: View {
    let model: RiskModel
    let panel: PanelModel
    let vehicleID: Vehicle.ID
    let obstruction: PanelObstruction

    @State private var isRenaming = false
    @State private var newName = ""
    @State private var isRemoving = false
    /// What the page showed when you removed the vehicle: it keeps showing that while it
    /// slides away, rather than the "Vehicle removed" placeholder.
    @State private var removed: Shown?

    /// A vehicle and its tickets, as the page draws them.
    private struct Shown {
        let vehicle: Vehicle
        let tickets: [SavedTicket]
    }

    var body: some View {
        let garage = model.garage
        let frozen = removed?.vehicle.id == vehicleID ? removed : nil
        if let shown = frozen ?? garage.vehicle(vehicleID).map({ Shown(vehicle: $0, tickets: garage.tickets(for: $0.id)) }) {
            let vehicle = shown.vehicle
            PanelPage(obstruction: obstruction, headerVerticalInset: PanelMetrics.inset) {
                VehicleSubpageHeader(
                    title: Text(verbatim: vehicle.displayName),
                    subtitle: vehicle.nickname == nil
                        ? Text(verbatim: VehicleText.stateName(vehicle.state))
                        : Text(verbatim: "\(vehicle.plate) · \(VehicleText.stateName(vehicle.state))"),
                    onBack: { panel.showVehicles(.list) }
                ) {
                    optionsMenu(vehicle, garage: garage)
                }
            } content: {
                content(shown, garage: garage)
            }
            .disabled(garage.writing)
            .alert(vehicle.nickname == nil ? Text("Give It a Name") : Text("Rename Vehicle"), isPresented: $isRenaming) {
                TextField("Name", text: $newName)
                    .textInputAutocapitalization(.words)
                Button("Save") { garage.rename(vehicleID, to: newName) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Leave it blank to show the plate.")
            }
            .confirmationDialog(Text("Remove \(vehicle.displayName)?"), isPresented: $isRemoving, titleVisibility: .visible) {
                Button("Remove Vehicle", role: .destructive) {
                    removed = shown
                    panel.showVehicles(.list)
                    garage.remove(vehicleID)
                }
            } message: {
                Text("This removes the garage entry and its history from your account. To stop city checks, use Settings → Ticket monitoring.")
            }
        } else {
            // Removed some other way while this page was open.
            PanelPage(obstruction: obstruction, headerVerticalInset: PanelMetrics.inset) {
                VehicleSubpageHeader(title: Text("Vehicle removed"), onBack: { panel.showVehicles(.list) })
            } content: {
                ContentUnavailableView(
                    "Vehicle removed",
                    systemImage: "licenseplate",
                    description: Text("This vehicle is no longer in your garage.")
                )
                .padding(.top, 24)
            }
        }
    }

    private func content(_ shown: Shown, garage: VehicleStore) -> some View {
        let vehicle = shown.vehicle
        let summary = VehicleSummary(tickets: shown.tickets)
        let tickets = shown.tickets.sorted(by: SavedTicket.listOrder)
        return VStack(alignment: .leading, spacing: 16) {
            PlateCard(plate: vehicle.plate, state: vehicle.state, theme: vehicle.plateTheme)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            if vehicle.lastSuccess != nil {
                FactRow {
                    BalanceOwedFact(cents: summary.balanceCents, outstanding: summary.outstandingTicketCount)
                    TotalPaidFact(cents: summary.totalPaidCents)
                    TicketsOnRecordFact(count: summary.ticketCount)
                }
            }
            if garage.saveFailed {
                Text("Couldn’t save your changes. Reload your account in Settings and try again.")
                    .font(.footnote).foregroundStyle(.red)
            }
            if let owner = AccountSession.shared.user?.id, let state = vehicle.state {
                VehicleNotificationSetting(plate: vehicle.plate, state: state.code)
                    .id(owner)
            }
            CheckStatusRow(vehicle: vehicle, garage: garage)
            if tickets.isEmpty && vehicle.lastSuccess != nil {
                Text("No tickets on record for \(vehicle.plate).")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
            } else if !tickets.isEmpty {
                RowGroup(title: "Tickets", items: tickets) { ticket in
                    Button {
                        panel.showVehicles(.ticket(TicketRef(vehicleID: vehicle.id, number: ticket.id)))
                    } label: {
                        TicketRow(ticket: ticket)
                    }
                    .buttonStyle(RowButtonStyle())
                    .accessibilityHint(Text("Shows this ticket and where it was written"))
                }
            }
            VehicleFootnote(Text("\(VehicleText.totalPaidExplanation) Issue times are Eastern Time.", comment: "The total-paid explanation, then a note on time zones"))
        }
        .animation(.smooth(duration: 0.35), value: tickets.map(\.id))
    }

    /// Actions and appearance for this vehicle.
    private func optionsMenu(_ vehicle: Vehicle, garage: VehicleStore) -> some View {
        Menu {
            VehicleCheckButton(availableAt: garage.nextCheck(for: vehicle), busy: garage.isBusy) {
                let id = vehicle.id
                Task {
                    let owner = AccountSession.shared.user?.id
                    let started = Date.now
                    let outcome = await garage.refresh(id)
                    if let owner, owner == AccountSession.shared.user?.id, outcome != .cancelled {
                        let status = switch outcome {
                        case .skipped: "cooldown"
                        case .failed: "failed"
                        default: "accepted"
                        }
                        Analytics.shared.record("refresh_requested", ["target": "registration", "result": status])
                        Analytics.shared.operation("garage_sync", since: started, result: status == "failed" ? "failed" : "success")
                    }
                    announceForVoiceOver(outcome == .skipped
                        ? String(localized: "Already up to date")
                        : RefreshReport(outcomes: [id: outcome]).message)
                }
            } label: { title in
                Label { title } icon: { Image(systemName: "arrow.clockwise") }
            }
            Button {
                newName = vehicle.nickname ?? ""
                isRenaming = true
            } label: {
                if vehicle.nickname == nil {
                    Label("Give It a Name…", systemImage: "pencil")
                } else {
                    Label("Rename…", systemImage: "pencil")
                }
            }
            if !garage.accountBacked {
            Picker(selection: stateBinding(vehicle, garage: garage)) {
                if vehicle.kind == .car {
                    Text("Not set").tag(PlateState?.none)
                }
                ForEach(PlateState.byName) { state in
                    Text(verbatim: "\(state.name) (\(state.code))").tag(Optional(state))
                }
            } label: {
                Label("Plate State", systemImage: "flag")
            }
            .pickerStyle(.menu)
            }
            Picker(selection: Binding(
                get: { garage.vehicle(vehicle.id)?.plateTheme ?? .standard },
                set: { garage.setPlateTheme($0, for: vehicle.id) }
            )) {
                Text("Default").tag(PlateTheme.standard)
                Text("Virginia is for Lovers").tag(PlateTheme.virginia)
            } label: {
                Label("Plate Theme", systemImage: "paintpalette")
            }
            .pickerStyle(.menu)
            Divider()
            Button(role: .destructive) {
                isRemoving = true
            } label: {
                Label("Remove Vehicle…", systemImage: "trash")
            }
        } label: {
            PanelIcon(symbol: "ellipsis")
        }
        .accessibilityLabel(Text("Vehicle options"))
    }

    private func stateBinding(_ vehicle: Vehicle, garage: VehicleStore) -> Binding<PlateState?> {
        let id = vehicle.id
        return Binding {
            garage.vehicle(id)?.state
        } set: { state in
            // A plate-only record never offers "Not set", so this can't fail; if it did,
            // the picker simply stays on the saved state.
            try? garage.setState(state, for: id)
        }
    }
}

private struct VehicleNotificationSetting: View {
    let plate: String
    let state: String
    @State private var enrollments: [MonitoredVehicle] = []
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let vehicle = enrollments.first {
                MonitoringNotificationsToggle(vehicle: vehicle, vehicles: $enrollments)
            } else if let failure {
                Text(failure).font(.footnote).foregroundStyle(.red)
                Button("Retry") { Task { await load() } }
            }
        }
        .task { await load() }
    }

    private func load() async {
        #if DEBUG
        if VehiclesDemo.page != nil { return }
        #endif
        failure = nil
        do {
            let vehicles = try await AccountSession.shared.monitoredVehicles()
            guard !Task.isCancelled else { return }
            enrollments = vehicles.filter { $0.plate == plate && $0.state == state }
        } catch {
            if !Task.isCancelled {
                failure = String(localized: "Couldn’t load monitoring notifications.")
            }
        }
    }
}

struct MonitoringNotificationsToggle: View {
    let vehicle: MonitoredVehicle
    @Binding var vehicles: [MonitoredVehicle]
    @State private var saving = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Monitoring notifications", isOn: Binding(
                get: { vehicle.notifications_enabled ?? true }, set: save
            ))
            .disabled(saving)
            if failed {
                Text("Couldn’t save monitoring notifications. Try again.")
                    .font(.footnote).foregroundStyle(.red)
            }
        }
    }

    private func save(_ enabled: Bool) {
        guard !saving else { return }
        let previous = vehicle.notifications_enabled ?? true
        saving = true
        failed = false
        update(enabled)
        Task {
            defer { saving = false }
            do {
                try await AccountSession.shared.setMonitoringNotifications(enabled, for: vehicle.id)
            } catch {
                update(previous)
                failed = true
            }
        }
    }

    private func update(_ enabled: Bool) {
        for index in vehicles.indices where vehicles[index].registration == vehicle.registration {
            vehicles[index].notifications_enabled = enabled
        }
    }
}
