import SwiftUI

struct DCTicketLinks: View {
    var body: some View {
        Link(destination: DCTicketServices.lookup) {
            Label("Look up DC parking tickets", systemImage: "arrow.up.right.square")
        }
        Link(destination: DCTicketServices.alerts) {
            Label("Sign up for DC ticket alerts", systemImage: "bell")
        }
    }
}

/// The overview combines balances across the garage. Each row opens one vehicle's history.
struct VehiclesPage: View {
    let model: RiskModel
    let panel: PanelModel
    let obstruction: PanelObstruction

    /// This page's header with every line showing, measured as the risk page measures its
    /// own (kept here, never reported to the panel).
    @State private var headerHeight: CGFloat?
    @State private var showingSyracuse = false

    var body: some View {
        if model.isNewYorkCity && !showingSyracuse {
            PanelPage(obstruction: obstruction) {
                PanelTitle(symbol: "licenseplate.fill", caption: "New York City", title: "Parking tickets") {
                    Button("Add") { showAddForm(panel) }
                }
            } content: {
                VStack(alignment: .leading, spacing: 18) {
                    NYCTicketHistory()
                        .id(MobileAccount.shared.user?.id)
                    Button("View Syracuse vehicles") { showingSyracuse = true }
                }
            }
        } else if model.isWashingtonDC && !showingSyracuse {
            PanelPage(obstruction: obstruction) {
                PanelTitle(symbol: "licenseplate.fill", caption: "Washington, DC", title: "Parking tickets") {
                    Button("Add") { showAddForm(panel) }
                }
            } content: {
                VStack(alignment: .leading, spacing: 18) {
                    DCTicketLinks()
                        .font(.body.weight(.semibold))
                    Message("Add a vehicle while signed in to start automatic ticket checks. You can also look up tickets or sign up for alerts on the DC DMV site.")
                    Button("View Syracuse vehicles") { showingSyracuse = true }
                }
            }
        } else {
            garagePage
        }
    }

    private var garagePage: some View {
        let garage = model.garage
        let isEmpty = garage.vehicles.isEmpty
        let showsDetail = showsHeaderDetail
        return PanelPage(obstruction: obstruction, onHeaderHeight: { height in
            if showsDetail { headerHeight = height }
        }) {
            if isEmpty {
                EmptyVehiclesHeader(panel: panel, showsDetail: showsDetail)
            } else {
                VehiclesHeader(garage: garage, panel: panel, showsDetail: showsDetail)
            }
        } content: {
            VStack(alignment: .leading, spacing: 22) {
                if model.isWashingtonDC {
                    Button("Back to DC tickets") { showingSyracuse = false }
                } else if model.isNewYorkCity {
                    Button("Back to NYC tickets") { showingSyracuse = false }
                }
                if isEmpty {
                    FillHeight(minHeight: summaryHeight) {
                        EmptyVehiclesSummary(panel: panel)
                    }
                } else {
                    VehiclesSummary(garage: garage, panel: panel)
                }
                if !model.isWashingtonDC {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Washington, DC").font(.headline)
                        DCTicketLinks()
                    }
                }
                if !model.isNewYorkCity {
                    Link("Look up NYC parking tickets", destination: NYCTicketServices.lookup)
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
        if !model.shouldRefreshSyracuseVehicles {
            return "These are saved Syracuse vehicles. Check Now sends plates to the City of Syracuse ticket site (mvb.syr.gov). Times are Eastern Time."
        }
        return "Tickets come from the City of Syracuse's public ticket site (mvb.syr.gov). CurbWatch checks when you open Vehicles, at most once an hour, or when you tap Check Now. Plates stay on this iPhone unless enrolled in account monitoring. Times are Eastern Time."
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
        let totals = garage.totals
        let owed = totals.balanceCents
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                PanelCaption(text: garage.vehicles.count == 1 ? "Vehicles" : "Combined totals", symbol: "licenseplate.fill")
                title
                    .font(.title2.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if showsDetail {
                    let tickets = Text("^[\(totals.ticketCount) ticket](inflect: true) on record")
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 7) {
                            detail
                            Text("·").accessibilityHidden(true)
                            tickets
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            detail
                            tickets
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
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
        VStack(alignment: .leading, spacing: 16) {
            FactRow {
                BalanceOwedFact(cents: totals.balanceCents, outstanding: totals.outstandingTicketCount)
                TotalPaidFact(cents: totals.totalPaidCents)
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VehicleSectionTitle("Your vehicles")
                    Spacer()
                    if panel.size != .full {
                        Button {
                            panel.size = .full
                        } label: {
                            HStack(spacing: 4) {
                                Text("More")
                                Image(systemName: "chevron.up")
                            }
                            .font(.footnote.weight(.semibold))
                            .padding(.horizontal, 6)
                            .contentShape(.rect.inset(by: -8))
                        }
                        .accessibilityHint(Text("Shows all vehicles and recent tickets"))
                    }
                }
                ForEach(garage.vehicles) { vehicle in
                    VehicleCard(
                        vehicle: vehicle,
                        summary: garage.summary(for: vehicle.id),
                        showsAmounts: garage.vehicles.count > 1,
                        isChecking: garage.isChecking(vehicle.id)
                    ) {
                        panel.size = .full
                        panel.showVehicles(.vehicle(vehicle.id))
                    }
                }
            }
        }
        .animation(.smooth(duration: 0.4), value: totals)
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
            checkButton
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

    private var checkButton: some View {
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
            Message("Save a license plate to see its Syracuse parking tickets, what's owed and what's been paid. Signed-in saves also start automatic ticket checks. Signed-out saves stay on this device.")
            Spacer(minLength: 18)
            PrimaryButton(title: "Add a Vehicle", symbol: "plus") { showAddForm(panel) }
        }
    }
}
