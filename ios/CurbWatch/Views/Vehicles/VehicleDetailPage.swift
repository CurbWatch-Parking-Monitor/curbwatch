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
            PanelPage(obstruction: obstruction) {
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
            PanelPage(obstruction: obstruction) {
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
            FactRow {
                BalanceOwedFact(cents: summary.balanceCents, outstanding: summary.outstandingTicketCount)
                TotalPaidFact(cents: summary.totalPaidCents)
                TicketsOnRecordFact(count: summary.ticketCount)
            }
            if garage.saveFailed {
                Text("Couldn’t save your changes. Reload your account in Settings and try again.")
                    .font(.footnote).foregroundStyle(.red)
            }
            CheckStatusRow(vehicle: vehicle, garage: garage)
            if tickets.isEmpty {
                Text("No tickets on record for \(vehicle.plate).")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
            } else {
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
            Button {
                let id = vehicle.id
                Task {
                    let outcome = await garage.refresh(id)
                    announceForVoiceOver(outcome == .skipped
                        ? String(localized: "Already up to date")
                        : RefreshReport(outcomes: [id: outcome]).message)
                }
            } label: {
                Label("Check Now", systemImage: "arrow.clockwise")
            }
            .disabled(garage.isChecking(vehicle.id))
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
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 38, height: 38)
                .background(.fill.tertiary, in: .circle)
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
        .accessibilityLabel(Text("Vehicle options"))
        .padding(.trailing, -4)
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
