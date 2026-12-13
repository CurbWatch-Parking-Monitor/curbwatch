import SwiftUI

/// Vehicles' first page, built like the Parked page: a header (all that shows when the panel
/// is collapsed), a summary laid out to the risk summary's height (what's owed and paid across
/// every vehicle, and a shelf of their plates), and, at full height, every vehicle as a plate
/// card, the newest tickets, Check Now and the fine print. With nothing saved it invites you to
/// add a vehicle.
struct VehiclesPage: View {
    let model: RiskModel
    let panel: PanelModel
    let obstruction: PanelObstruction

    /// This page's header with every line showing, measured as the risk page measures its
    /// own (kept here, never reported to the panel).
    @State private var headerHeight: CGFloat?

    var body: some View {
        let garage = model.garage
        let isEmpty = garage.vehicles.isEmpty
        let showsDetail = showsHeaderDetail
        PanelPage(obstruction: obstruction, onHeaderHeight: { height in
            if showsDetail { headerHeight = height }
        }) {
            if isEmpty {
                EmptyVehiclesHeader(panel: panel, showsDetail: showsDetail)
            } else {
                VehiclesHeader(garage: garage, panel: panel, showsDetail: showsDetail)
            }
        } content: {
            VStack(alignment: .leading, spacing: 22) {
                // Ends where the risk page's summary ends, so the panel keeps its size when
                // you switch sections and the summary's last row meets the rail's foot.
                FillHeight(minHeight: summaryHeight) {
                    if isEmpty {
                        EmptyVehiclesSummary(panel: panel)
                    } else {
                        VehiclesSummary(garage: garage, panel: panel)
                    }
                }
                Group {
                    if isEmpty {
                        VehicleFootnote(Text(sourceNote))
                    } else {
                        VehiclesDetails(garage: garage, panel: panel, sourceNote: sourceNote)
                    }
                }
                // Like the risk page: details below the summary fade in as the panel or the
                // scroll reveals them.
                .visualEffect { content, proxy in
                    let revealed = proxy.bounds(of: .scrollView)?.maxY ?? .infinity
                    return content.opacity(min(1, max(0, (revealed - 36) / 48)))
                }
            }
        }
        .animation(.smooth(duration: 0.4), value: isEmpty)
        // The other header: measure it afresh.
        .onChange(of: isEmpty) { headerHeight = nil }
    }

    /// The risk summary's height, less however much taller this header is than the risk
    /// page's (or plus however much shorter). The panel's heights come from the risk page,
    /// whose header is a single line until it knows your block; this one has three lines
    /// once a vehicle is saved (a caption and a title before).
    private var summaryHeight: CGFloat {
        let extra = (headerHeight ?? panel.headerHeight) - panel.headerHeight
        return max(0, panel.summaryContentHeight - extra)
    }

    /// Collapsed, the panel is only as tall as the risk page's header, so the header's last
    /// line goes (with nothing saved, it shrinks to "Vehicles") when this one is taller.
    private var showsHeaderDetail: Bool {
        panel.size != .peek || (headerHeight ?? 0) <= panel.headerHeight + 1
    }

    private var sourceNote: LocalizedStringKey {
        "Tickets come from the City of Syracuse's public ticket site (mvb.syr.gov). CurbWatch checks when you open Vehicles, at most every 30 minutes, or when you tap Check Now. Your plates stay on this iPhone. Times are Eastern Time."
    }
}

/// Opens the Add form, raising a collapsed panel so the form has room.
@MainActor
private func showAddForm(_ panel: PanelModel) {
    if panel.size == .peek { panel.size = .summary }
    let draft = VehicleDraft()
    // The state picker starts on New York, where nearly every plate Syracuse tickets is from.
    // "Not set" stays one tap away for a car.
    draft.state = .newYork
    panel.showVehicles(.add(draft))
}

// MARK: - With vehicles

private struct VehiclesHeader: View {
    let garage: VehicleStore
    let panel: PanelModel
    var showsDetail = true
    @Environment(\.collapsedLift) private var collapsedLift
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isCollapsed = panel.size == .peek
        let owed = garage.totals.balanceCents
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                PanelCaption(text: "Vehicles", symbol: "licenseplate.fill")
                title
                    .font(.title2.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if showsDetail {
                    detail
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            HStack(spacing: 12) {
                // Collapsed, keep what's owed in view. At the largest text sizes there's
                // only room for the button.
                if isCollapsed, owed > 0, !typeSize.isAccessibilitySize {
                    ValuePill(text: VehicleFormat.money(cents: owed), color: VehicleStyle.owedFill)
                        .accessibilityLabel(Text("Balance owed"))
                        .accessibilityValue(Text(verbatim: VehicleFormat.money(cents: owed)))
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
                }
                Button("Add") { showAddForm(panel) }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.soft(.small))
                    .accessibilityLabel(Text("Add a vehicle"))
            }
            .fixedSize()
            .offset(y: -collapsedLift)
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.4, bounce: 0.25), value: isCollapsed)
        .animation(.smooth(duration: 0.3), value: garage.isBusy)
    }

    private var title: Text {
        if garage.vehicles.count == 1, let only = garage.vehicles.first {
            return Text(verbatim: only.displayName)
        }
        return Text("^[\(garage.vehicles.count) vehicle](inflect: true)")
    }

    /// Checking now, else failures, else when the last check succeeded.
    @ViewBuilder
    private var detail: some View {
        let failed = garage.vehicles.filter { $0.lastError != nil }.count
        if garage.isBusy {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                Text("Checking with Syracuse…")
            }
        } else if failed > 0 {
            Label {
                if garage.vehicles.count == 1 {
                    Text("Last check failed")
                } else {
                    Text("^[\(failed) check](inflect: true) failed")
                }
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(VehicleStyle.warningInk)
            }
            .labelStyle(CompactLabelStyle())
        } else {
            Text(verbatim: VehicleFormat.checked(garage.lastSuccess, now: .now))
        }
    }
}

/// An icon and its text, close together, on one line.
private struct CompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}

private struct VehiclesSummary: View {
    let garage: VehicleStore
    let panel: PanelModel

    var body: some View {
        let totals = garage.totals
        // Spare height is shared out between the rows; the last one stays at the foot,
        // level with the rail's foot.
        VStack(alignment: .leading, spacing: 0) {
            FactRow {
                BalanceOwedFact(cents: totals.balanceCents, outstanding: totals.outstandingTicketCount)
                TotalPaidFact(cents: totals.totalPaidCents)
            }
            Spacer(minLength: 18)
            PlateShelf(garage: garage) { id in
                panel.showVehicles(.vehicle(id))
            } onAdd: {
                showAddForm(panel)
            }
            Spacer(minLength: 14)
            moreRow(count: totals.ticketCount)
        }
        .animation(.smooth(duration: 0.4), value: totals)
    }

    /// Pulls the panel up to every vehicle and the newest tickets, like the risk page's.
    private func moreRow(count: Int) -> some View {
        let isFull = panel.size == .full
        return Button {
            if !isFull { panel.size = .full }
        } label: {
            HStack(spacing: 6) {
                Text("^[\(count) ticket](inflect: true) on record")
                Spacer()
                if !isFull {
                    Text("More")
                    Image(systemName: "chevron.up")
                }
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint(isFull ? Text(verbatim: "") : Text("Shows every vehicle and recent tickets"))
    }
}

private struct VehiclesDetails: View {
    let garage: VehicleStore
    let panel: PanelModel
    let sourceNote: LocalizedStringKey

    /// The last manual check's result, shown under the buttons for a few seconds.
    @State private var report: String?
    @State private var changes = 0
    @State private var failures = 0

    var body: some View {
        let recent = recentTickets
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                VehicleSectionTitle("Your vehicles")
                VStack(spacing: 10) {
                    ForEach(garage.vehicles) { vehicle in
                        VehicleCard(
                            vehicle: vehicle,
                            summary: garage.summary(for: vehicle.id),
                            isChecking: garage.isChecking(vehicle.id)
                        ) {
                            panel.showVehicles(.vehicle(vehicle.id))
                        }
                    }
                }
            }
            if !recent.isEmpty {
                RowGroup(title: "Recent tickets", items: recent) { item in
                    Button {
                        panel.showVehicles(.ticket(item.id))
                    } label: {
                        TicketRow(ticket: item.ticket, vehicleName: item.vehicle.displayName)
                    }
                    .buttonStyle(RowButtonStyle())
                    .accessibilityHint(Text("Shows this ticket and where it was written"))
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { buttons }
                VStack(spacing: 10) { buttons }
            }
            if let report {
                Text(verbatim: report)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
            if garage.saveFailed {
                Label("Couldn't save changes on this iPhone. They'll be saved next time.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(VehicleStyle.owedInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VehicleFootnote(Text(verbatim: VehicleText.totalPaidExplanation))
            VehicleFootnote(Text(sourceNote))
        }
        .animation(.smooth(duration: 0.3), value: report)
        .sensoryFeedback(.success, trigger: changes)
        .sensoryFeedback(.error, trigger: failures)
        .task(id: report) {
            guard report != nil else { return }
            try? await Task.sleep(for: .seconds(6))
            report = nil
        }
    }

    @ViewBuilder
    private var buttons: some View {
        Button(action: checkAll) {
            HStack(spacing: 8) {
                if garage.isBusy {
                    ProgressView()
                } else {
                    Image(systemName: "arrow.clockwise")
                }
                if garage.isBusy { Text("Checking…") } else { Text("Check Now") }
            }
            .font(.body.weight(.semibold))
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.soft(.large))
        .disabled(garage.isBusy)
        SecondaryButton(title: "Add a Vehicle") { showAddForm(panel) }
    }

    /// The newest five tickets across every vehicle.
    private var recentTickets: [VehicleTicket] {
        let all = garage.vehicles.flatMap { vehicle in
            garage.tickets(for: vehicle.id).prefix(5).map { VehicleTicket(vehicle: vehicle, ticket: $0) }
        }
        return Array(all.sorted { SavedTicket.listOrder($0.ticket, $1.ticket) }.prefix(5))
    }

    /// Checks every vehicle in a task of its own, so leaving the page doesn't stop it.
    private func checkAll() {
        let garage = garage
        Task {
            let result = await garage.refreshAll()
            if result.newTickets + result.updatedTickets > 0 { changes += 1 }
            if !result.errors.isEmpty { failures += 1 }
            report = result.message
            announceForVoiceOver(result.message)
        }
    }
}

// MARK: - Nothing saved yet

/// Drawn like `PanelTitle`: "Vehicles" over "No vehicles yet". Collapsed, the panel is only
/// as tall as the risk page's header, which is a single line before it knows your block:
/// when this header would be taller than that, it shows just "Vehicles" on one line, which
/// is never taller than the risk page's header.
private struct EmptyVehiclesHeader: View {
    let panel: PanelModel
    /// False while collapsed and taller than the risk page's header: just "Vehicles".
    var showsDetail = true
    @Environment(\.collapsedLift) private var collapsedLift

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "licenseplate.fill")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 46, height: 46)
                .background(Color.accentColor.gradient, in: .circle)
                .accessibilityHidden(true)
            Group {
                if showsDetail {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Vehicles")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text("No vehicles yet")
                            .font(.title3.weight(.bold))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text("Vehicles")
                        .font(.title3.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            Button("Add") { showAddForm(panel) }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.soft(.small))
                .accessibilityLabel(Text("Add a vehicle"))
                .fixedSize()
                .offset(y: -collapsedLift)
        }
        .accessibilityElement(children: .contain)
    }
}

private struct EmptyVehiclesSummary: View {
    let panel: PanelModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Message("Save a license plate to see its Syracuse parking tickets, what's owed and what's been paid. No account needed, and your plates stay on this iPhone.")
            Spacer(minLength: 18)
            PrimaryButton(title: "Add a Vehicle", symbol: "plus") { showAddForm(panel) }
        }
    }
}
