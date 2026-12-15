import SwiftUI

/// One ticket: where it was written (with Show on Map when CurbWatch can place it), what it
/// was for, and what it cost and still owes.
///
/// Show on Map hands the ticket's place to `onShowPlace`, which `RiskPanel` passes down from
/// `RiskHomeView` (it owns the map camera): a corner gets a pin and a close camera, a block or
/// a whole street is drawn bold and fitted, and a panel pulled all the way up comes down to
/// its middle height first. Opening this page already shows the place once (RiskHomeView
/// watches `panel.openTicket`); the button brings it back after you've moved the map.
struct TicketPage: View {
    let model: RiskModel
    let panel: PanelModel
    let ref: TicketRef
    let obstruction: PanelObstruction
    let onShowPlace: (TicketPlace) -> Void

    var body: some View {
        let garage = model.garage
        let vehicle = garage.vehicle(ref.vehicleID)
        PanelPage(obstruction: obstruction, headerVerticalInset: PanelMetrics.inset) {
            VehicleSubpageHeader(
                title: Text("Ticket \(ref.number)"),
                subtitle: vehicle.map { Text(verbatim: "\($0.displayName) · \($0.plate)") },
                onBack: { panel.showVehicles(.vehicle(ref.vehicleID)) }
            ) {
                CircleIconButton(symbol: "xmark", label: "Close") { panel.showVehicles(.list) }
            }
        } content: {
            if let ticket = garage.ticket(ref) {
                TicketDetails(ticket: ticket, place: model.place(for: ticket), onShowPlace: onShowPlace)
            } else {
                ContentUnavailableView(
                    "Ticket not found",
                    systemImage: "ticket",
                    description: Text("This ticket is no longer in your garage.")
                )
                .padding(.top, 24)
            }
        }
    }
}

private struct TicketDetails: View {
    let ticket: SavedTicket
    let place: TicketPlace
    let onShowPlace: (TicketPlace) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PlaceCard(ticket: ticket, place: place, onShowPlace: onShowPlace)
            Text(verbatim: ticket.violation)
                .font(.title3.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            charges
            Text("First recorded \(VehicleFormat.day(ticket.firstSeenAt))")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
            VehicleFootnote("Ticket locations name a street, and sometimes a block or a corner. They don't show exactly where the car was.")
            if ticket.isAdjudicationPending {
                VehicleFootnote("This ticket is contested. Syracuse hasn’t reported a decision yet.")
            } else {
                VehicleFootnote("To pay or contest a ticket, use the City of Syracuse's ticket site.")
            }
        }
    }

    /// Status, the charges and the balance, on one rounded background.
    private var charges: some View {
        VStack(spacing: 0) {
            DetailRow(title: "Status") {
                StatusChip(ticket: ticket, full: true)
            }
            Divider().padding(.leading, 16)
            DetailRow(title: "Fine") { amount(ticket.fineCents) }
            Divider().padding(.leading, 16)
            DetailRow(title: "Surcharges") { amount(ticket.surchargeCents) }
            if ticket.additionalFeesCents > 0 {
                Divider().padding(.leading, 16)
                DetailRow(title: "Additional fees") { amount(ticket.additionalFeesCents) }
            }
            Divider().padding(.leading, 16)
            DetailRow(title: ticket.isAdjudicationPending ? "Pending balance" : "Balance owed", isEmphasized: true) {
                Text(verbatim: VehicleFormat.money(cents: ticket.balanceCents))
                    .font(.body.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(ticket.isOutstanding ? AnyShapeStyle(VehicleStyle.owedInk) : AnyShapeStyle(.primary))
            }
        }
        .background(.fill.tertiary, in: .rect(cornerRadius: 22))
    }

    private func amount(_ cents: Int) -> some View {
        Text(verbatim: VehicleFormat.money(cents: cents))
            .monospacedDigit()
    }
}

/// Where the ticket was written: the portal's location, CurbWatch's reading of it on the map,
/// when it was issued, and Show on Map, or why it isn't on the map.
private struct PlaceCard: View {
    let ticket: SavedTicket
    let place: TicketPlace
    let onShowPlace: (TicketPlace) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: place.isMappable ? "mappin.and.ellipse" : "mappin.slash")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.tint)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: VehicleText.location(ticket))
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: place.caption)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: VehicleFormat.issued(ticket.issuedAt))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            if place.isMappable {
                Button {
                    onShowPlace(place)
                } label: {
                    Label("Show on Map", systemImage: "map")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.soft(.large))
                .accessibilityHint(Text("Moves the map to where this ticket was written"))
            } else {
                Text("CurbWatch couldn't match this place to a Syracuse street, so it isn't on the map.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(.fill.tertiary, in: .rect(cornerRadius: 20))
    }
}

/// A label on the leading side and its value on the trailing side.
private struct DetailRow<Value: View>: View {
    let title: LocalizedStringKey
    var isEmphasized = false
    @ViewBuilder var value: Value

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(isEmphasized ? .body.weight(.semibold) : .body)
                .foregroundStyle(isEmphasized ? .primary : .secondary)
            Spacer(minLength: 8)
            value
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }
}
