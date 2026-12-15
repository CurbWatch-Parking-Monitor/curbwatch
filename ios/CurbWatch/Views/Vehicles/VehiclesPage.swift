import SwiftUI
import UIKit

extension View {
    func observingPortal(_ purpose: String) -> some View {
        environment(\.openURL, OpenURLAction { _ in
            Analytics.shared.record("portal_opened", ["purpose": purpose])
            return .systemAction
        })
    }
}

struct DCTicketLinks: View {
    var body: some View {
        Link(destination: DCTicketServices.lookup) {
            Label("Look up DC parking tickets", systemImage: "arrow.up.right.square")
        }.observingPortal("lookup")
        Link(destination: DCTicketServices.alerts) {
            Label("Sign up for DC ticket alerts", systemImage: "bell")
        }.observingPortal("services")
    }
}

private struct ColoradoTicketLinks: View {
    var city: String?
    @State private var vehicles: [MonitoredVehicle] = []
    @State private var selected: UUID?
    @State private var checking = false
    @State private var message = ""
    @State private var copied = false

    private var links: [ColoradoParking.Portal] {
        let portals = ColoradoParking.portals
        return portals.filter { $0.code == city } + portals.filter { $0.code != city }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Colorado parking tickets").font(.headline)
            Text("These are one-time searches. Links open without your plate.")
                .font(.footnote).foregroundStyle(.secondary)
            if let vehicle = vehicles.first(where: { $0.id == selected }) {
                Picker("Saved plate", selection: $selected) {
                    ForEach(vehicles) { car in
                        Text(car.registration).tag(Optional(car.id))
                    }
                }
                .disabled(checking)
                .onChange(of: selected) {
                    message = ""
                    copied = false
                }
                Button(copied ? "Plate copied" : "Copy plate") {
                    UIPasteboard.general.string = vehicle.plate
                    copied = true
                }
            } else if !message.isEmpty {
                Text(message).font(.footnote)
            }
            ForEach(links) { portal in
                if portal.code == ColoradoParking.springs, let vehicle = vehicles.first(where: { $0.id == selected }) {
                    Text("Colorado Springs Municipal Court").font(.headline)
                    Text("Checking sends this plate to nCourt once. Only check a vehicle you’re authorized to use. The court doesn’t filter by state.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button(checking ? "Checking…" : "Check \(vehicle.plate) with nCourt") {
                        Task { await check(vehicle.id) }
                    }.disabled(checking)
                    if !message.isEmpty { Text(message).font(.callout) }
                }
                Link(destination: portal.url) {
                    Label("\(portal.city) parking tickets", systemImage: "arrow.up.right.square")
                }.observingPortal("lookup")
                if let hint = portal.hint {
                    Text(hint).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .task {
            do {
                let rows = try await AccountSession.shared.monitoredVehicles()
                var seen = Set<String>()
                vehicles = rows.filter { seen.insert($0.registration).inserted }
                selected = vehicles.first?.id
            } catch {
                message = "Couldn’t load saved plates. Use the links below to check directly."
            }
        }
    }

    private func check(_ vehicle: UUID) async {
        guard !checking, vehicle == selected else { return }
        checking = true
        message = ""
        defer { checking = false }
        do {
            switch try await AccountSession.shared.checkColoradoSprings(vehicle: vehicle) {
            case .noPayableRecords:
                message = "The court found no payable records for this plate. Recent tickets may be missing."
            case .reviewRequired:
                message = "Check the court site to verify the result. The court searches across states."
            }
        } catch {
            message = "Couldn’t check this plate. Try the court site directly."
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
        if model.isColorado && !showingSyracuse {
            PanelPage(obstruction: obstruction) {
                PanelTitle(symbol: "licenseplate.fill", caption: "\(model.city?.city ?? "Colorado")", title: "Parking tickets") {
                    EmptyView()
                }
            } content: {
                VStack(alignment: .leading, spacing: 18) {
                    ColoradoTicketLinks(city: model.ticketCity).id(AccountSession.shared.user?.id)
                    Button("View Syracuse vehicles") { showingSyracuse = true }
                }
            }
        } else if model.isMontgomery && !showingSyracuse {
            PanelPage(obstruction: obstruction) {
                PanelTitle(symbol: "licenseplate.fill", caption: "Montgomery County, MD", title: "Parking tickets") {
                    EmptyView()
                }
            } content: {
                VStack(alignment: .leading, spacing: 18) {
                    CitySubscriptions(code: MontgomeryTicketServices.code, name: "Montgomery County")
                        .id(AccountSession.shared.user?.id)
                    Text("New tickets can take up to seven days to appear. Verify balances with the county.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Link("Check with Montgomery County", destination: MontgomeryTicketServices.lookup).observingPortal("lookup")
                    Button("View Syracuse vehicles") { showingSyracuse = true }
                }
            }
        } else if model.isNewYorkCity && !showingSyracuse {
            PanelPage(obstruction: obstruction) {
                PanelTitle(symbol: "licenseplate.fill", caption: "New York City", title: "Parking tickets") {
                    Button("Add") { panel.openAddForm() }
                }
            } content: {
                VStack(alignment: .leading, spacing: 18) {
                    NYCTicketHistory()
                        .id(AccountSession.shared.user?.id)
                    Button("View Syracuse vehicles") { showingSyracuse = true }
                }
            }
        } else if model.isBuffalo && !showingSyracuse {
            PanelPage(obstruction: obstruction) {
                PanelTitle(symbol: "licenseplate.fill", caption: "Buffalo", title: "Parking tickets") {
                    Button("Add") { panel.openAddForm() }
                }
            } content: {
                VStack(alignment: .leading, spacing: 18) {
                    if let user = AccountSession.shared.user {
                        CitySubscriptions(code: BuffaloTicketServices.code, name: "Buffalo").id(user.id)
                    } else {
                        Text("Sign in before adding a vehicle for automatic ticket monitoring.")
                    }
                    Button("View Syracuse vehicles") { showingSyracuse = true }
                }
            }
        } else if model.isWashingtonDC && !showingSyracuse {
            PanelPage(obstruction: obstruction) {
                PanelTitle(symbol: "licenseplate.fill", caption: "Washington, DC", title: "Parking tickets") {
                    Button("Add") { panel.openAddForm() }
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
        let showsDetail = panel.size != .peek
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
                if model.isColorado {
                    Button("Back to Colorado tickets") { showingSyracuse = false }
                } else if model.isMontgomery {
                    Button("Back to Montgomery County tickets") { showingSyracuse = false }
                } else if model.isWashingtonDC {
                    Button("Back to DC tickets") { showingSyracuse = false }
                } else if model.isBuffalo {
                    Button("Back to Buffalo tickets") { showingSyracuse = false }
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
                if !model.isColorado {
                    ColoradoTicketLinks().id(AccountSession.shared.user?.id)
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

    private var sourceNote: LocalizedStringKey {
        "Refresh history loads the latest saved Syracuse tickets from your account. Automatic checks run on schedule. Times are Eastern Time."
    }
}

// MARK: - With vehicles

private struct VehiclesHeader: View {
    let garage: VehicleStore
    let panel: PanelModel
    var showsDetail = true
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
                if showsDetail && garage.lastSuccess == nil {
                    detail.font(.footnote).foregroundStyle(.secondary)
                } else if showsDetail {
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
            HStack(spacing: 0) {
                // Collapsed, keep what's owed in view. At the largest text sizes there's
                // only room for the button.
                if owed > 0, !typeSize.isAccessibilitySize {
                    ValuePill(text: VehicleFormat.money(cents: owed), color: VehicleStyle.owedFill)
                        .accessibilityLabel(Text("Balance owed"))
                        .accessibilityValue(Text(verbatim: VehicleFormat.money(cents: owed)))
                        .accessibilityHidden(!isCollapsed)
                        // Collapse toward Add without ever crossing its leading edge.
                        .fixedSize()
                        .scaleEffect(isCollapsed || reduceMotion ? 1 : 0.6, anchor: .trailing)
                        .opacity(isCollapsed ? 1 : 0)
                        .padding(.trailing, 12)
                        .frame(width: isCollapsed ? nil : 0, alignment: .trailing)
                        .allowsHitTesting(false)
                }
                Button("Add") { panel.openAddForm() }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.soft(.small))
                    .accessibilityLabel(Text("Add a vehicle"))
            }
            .fixedSize()
            .geometryGroup()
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
                Text("Refreshing history…")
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
        } else if garage.lastSuccess == nil {
            Text("Waiting for the first scheduled check.")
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
            if garage.lastSuccess != nil {
                FactRow {
                    BalanceOwedFact(cents: totals.balanceCents, outstanding: totals.outstandingTicketCount)
                    TotalPaidFact(cents: totals.totalPaidCents)
                }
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
        let recent = VehicleTicket.recent(in: garage)
        let expanded = panel.showsAllTickets
        VStack(alignment: .leading, spacing: 16) {
            if !recent.isEmpty {
                RowGroup(title: "Recent tickets", items: expanded ? recent : Array(recent.prefix(5))) { item in
                    Button {
                        panel.showVehicles(.ticket(item.id))
                    } label: {
                        TicketRow(ticket: item.ticket, vehicleName: item.vehicle.displayName)
                    }
                    .buttonStyle(RowButtonStyle())
                    .accessibilityHint(Text("Shows this ticket and where it was written"))
                }
                if recent.count > 5 {
                    Button {
                        panel.showsAllTickets.toggle()
                    } label: {
                        HStack(spacing: 6) {
                            Text(expanded ? "Less" : "More")
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        }
                        .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.soft(.small))
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(expanded ? "Show five recent tickets" : "Show all tickets")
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
                Label("Changes weren’t saved. Reload your account in Settings and try again.", systemImage: "exclamationmark.triangle.fill")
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
        VehicleCheckButton(availableAt: garage.nextGarageCheck, busy: garage.isBusy, action: checkAll) { title in
            HStack(spacing: 8) {
                if garage.isBusy {
                    ProgressView()
                } else {
                    Image(systemName: "arrow.clockwise")
                }
                title
            }
            .font(.body.weight(.semibold))
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.soft(.large))
    }

    /// Checks every vehicle in a task of its own, so leaving the page doesn't stop it.
    private func checkAll() {
        let garage = garage
        Task {
            let owner = AccountSession.shared.user?.id
            let start = Date.now
            let result = await garage.refreshAll()
            if let owner, owner == AccountSession.shared.user?.id {
                let skipped = !result.outcomes.isEmpty && result.outcomes.values.allSatisfy { $0 == .skipped }
                let status = skipped ? "cooldown" : result.errors.isEmpty ? "accepted" : "failed"
                Analytics.shared.record("refresh_requested", ["target": "garage", "result": status])
                Analytics.shared.operation("garage_sync", since: start, result: result.errors.isEmpty ? "success" : "failed")
            }
            if result.newTickets + result.updatedTickets > 0 { changes += 1 }
            if !result.errors.isEmpty { failures += 1 }
            report = result.message
            announceForVoiceOver(result.message)
        }
    }
}

// MARK: - Nothing saved yet

/// The collapsed empty state keeps just the title and Add action.
private struct EmptyVehiclesHeader: View {
    let panel: PanelModel
    /// False while collapsed and taller than the risk page's header: just "Vehicles".
    var showsDetail = true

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
            Button("Add") { panel.openAddForm() }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.soft(.small))
                .accessibilityLabel(Text("Add a vehicle"))
                .fixedSize()
        }
        .accessibilityElement(children: .contain)
    }
}

private struct EmptyVehiclesSummary: View {
    let panel: PanelModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Message("Save a license plate to see its Syracuse parking tickets, what's owed and what's been paid. Saving to your account starts automatic ticket checks.")
            Spacer(minLength: 18)
            PrimaryButton(title: "Add a Vehicle", symbol: "plus") { panel.openAddForm() }
        }
    }
}
