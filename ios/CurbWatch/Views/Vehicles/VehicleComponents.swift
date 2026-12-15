import SwiftUI
import UIKit

// Pieces the Vehicles pages share: colours, fact cards, the vehicle card,
// ticket rows and status chips, the check status card, and the deeper pages' header.

// MARK: - Colours

/// Money owed is red everywhere in Vehicles; a check that failed is amber, with a warning sign,
/// so the two never read as the same thing. Small text uses deeper "ink" shades in light mode,
/// where the bright risk colours would be too faint on the off-white panel.
enum VehicleStyle {
    // Match the settled sheet. System fills change strength during a detent change,
    // so use opaque surfaces for the cards and their inset fields.
    static let field = adaptive(light: (247/255, 247/255, 247/255), dark: (38/255, 38/255, 40/255))

    /// A balance owed: the dot on a row, the stroke on its fact card.
    static let owed = RiskLevel.high.color
    /// Behind white text (the owed pill): a deeper red that keeps the text readable.
    static let owedFill = Color(red: 0.80, green: 0.11, blue: 0.17)
    static let owedInk = adaptive(light: (0.76, 0.07, 0.14), dark: (1.00, 0.42, 0.45))
    static let paid = RiskLevel.low.color
    static let paidInk = adaptive(light: (0.04, 0.47, 0.29), dark: (0.36, 0.86, 0.62))
    static let warningInk = adaptive(light: (0.66, 0.37, 0.00), dark: (1.00, 0.72, 0.30))

    private static func adaptive(light: (Double, Double, Double), dark: (Double, Double, Double)) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
        })
    }
}

// MARK: - Text

/// Words the Vehicles pages build from saved records.
enum VehicleText {
    /// "New York", or "State not set".
    static func stateName(_ state: PlateState?) -> String {
        state?.name ?? String(localized: "State not set")
    }

    /// The portal's location in title case ("WAVERLY AVE" reads "Waverly Ave"), or
    /// "Location unavailable".
    static func location(_ ticket: SavedTicket) -> String {
        location(ticket.locationName)
    }

    static func location(_ name: String) -> String {
        guard name != "Unknown location", !name.isEmpty else {
            return String(localized: "Location unavailable")
        }
        // "100 BLK OF S SALINA ST" reads "100 Blk of S Salina St".
        return name.capitalized(with: Locale(identifier: "en_US"))
            .replacing(/\b(Of|And|At)\b/) { $0.output.0.lowercased() }
    }

    /// The issue day, or "Issue time unavailable".
    static func day(_ ticket: SavedTicket) -> String {
        ticket.issuedAt.map(VehicleFormat.day) ?? VehicleFormat.issued(nil)
    }

    /// The last check, as rows and cards show it.
    static func lastCheck(_ vehicle: Vehicle, isChecking: Bool, now: Date) -> String {
        if isChecking { return String(localized: "Refreshing history…") }
        if vehicle.lastError != nil { return String(localized: "Last check failed") }
        guard let checked = vehicle.lastSuccess else { return String(localized: "Waiting for the first scheduled check.") }
        return VehicleFormat.checked(checked, now: now)
    }

    /// "Plate A B C 1 2 3 4, New York", led by the nickname when there is one.
    static func spokenName(_ vehicle: Vehicle) -> Text {
        let spelled = Text(verbatim: vehicle.plate).speechSpellsOutCharacters()
        let state = stateName(vehicle.state)
        if let nickname = vehicle.nickname {
            return Text("\(nickname), plate \(spelled), \(state)", comment: "VoiceOver: a vehicle's name, its plate spelled out, and its state")
        }
        return Text("Plate \(spelled), \(state)", comment: "VoiceOver: a plate spelled out, and its state")
    }

    /// "Balance owed $85, total paid $120. Checked 3:04 PM"
    static func spokenMoney(_ summary: VehicleSummary, status: String) -> Text {
        let owed = VehicleFormat.money(cents: summary.balanceCents)
        let paid = VehicleFormat.money(cents: summary.totalPaidCents)
        if summary.pendingCents > 0 {
            let pending = VehicleFormat.money(cents: summary.pendingCents)
            return Text("Balance owed \(owed), \(pending) pending, total paid \(paid). \(status)")
        }
        return Text("Balance owed \(owed), total paid \(paid). \(status)", comment: "VoiceOver: a vehicle's money and its last check")
    }

    static let totalPaidExplanation = String(localized: "Total paid adds up the recorded charges of tickets marked Paid in full. Syracuse's ticket site doesn't itemize partial payments.")
}

/// Posts a VoiceOver announcement (after a manual check, after saving a vehicle).
@MainActor
func announceForVoiceOver(_ text: String) {
    AccessibilityNotification.Announcement(text).post()
}

// MARK: - Fact cards

/// Keep the contested amount separate from the red balance owed.
/// Self-contained (see CHANGES-ui.md): it lays out in `FactRow` with the default weight of 1.
struct BalanceOwedFact: View {
    let summary: VehicleSummary

    var body: some View {
        let cents = summary.balanceCents
        let isOwed = cents > 0
        let money = VehicleFormat.money(cents: cents)
        let pending = VehicleFormat.money(cents: summary.pendingCents)
        let shape = RoundedRectangle(cornerRadius: VehicleFact.corner, style: .continuous)
        VStack(alignment: .leading, spacing: 3) {
            VehicleFact.Title("Balance owed")
            VehicleFact.figure(Text(verbatim: money))
                .foregroundStyle(isOwed ? VehicleStyle.owedInk : .primary)
                .contentTransition(.numericText(value: Double(cents)))
            Group {
                if summary.pendingCents > 0 {
                    Text("\(pending) pending")
                } else if !isOwed {
                    Text("Nothing owed")
                } else {
                    Text("^[\(summary.outstandingTicketCount) unpaid ticket](inflect: true)")
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(2)
        }
        .modifier(VehicleFact.Padding())
        .background {
            shape.fill(Color.panelCard)
            if isOwed {
                shape.strokeBorder(VehicleStyle.owed.opacity(0.45), lineWidth: 1)
            }
        }
        .modifier(VehicleFact.Card(title: "Balance owed", value: summary.pendingCents > 0
            ? Text("\(money), \(pending) pending") : Text(verbatim: money)))
    }
}

/// "Total paid": the recorded charges of tickets marked Paid in full, on a receipt.
struct TotalPaidFact: View {
    let cents: Int

    var body: some View {
        let money = VehicleFormat.money(cents: cents)
        VStack(alignment: .leading, spacing: 3) {
            VehicleFact.Title("Total paid")
            VehicleFact.figure(Text(verbatim: money))
                .contentTransition(.numericText(value: Double(cents)))
            Text("Paid in full")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        // A little more at the foot, above the torn edge.
        .modifier(VehicleFact.Padding(bottom: 15))
        .background(Color.panelCard, in: ReceiptShape())
        .modifier(VehicleFact.Card(title: "Total paid", value: Text(verbatim: money)))
        .accessibilityHint(Text("Recorded charges for tickets marked Paid in full. Syracuse's site doesn't itemize partial payments."))
    }
}

/// "On record": how many tickets are saved, on a perforated ticket.
struct TicketsOnRecordFact: View {
    let count: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            VehicleFact.Title("On record")
                .anchorPreference(key: VehicleFact.TearKey.self, value: .bounds) { $0 }
            VStack(alignment: .leading, spacing: -1) {
                VehicleFact.figure(Text(count, format: .number))
                (count == 1 ? Text("ticket") : Text("tickets"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .modifier(VehicleFact.Padding())
        .backgroundPreferenceValue(VehicleFact.TearKey.self) { anchor in
            GeometryReader { proxy in
                let tear = anchor.map { proxy[$0].maxY + 4.5 } ?? proxy.size.height / 2
                TicketShape(tear: tear).fill(Color.panelCard)
            }
        }
        .modifier(VehicleFact.Card(title: "On record", value: Text("^[\(count) ticket](inflect: true)")))
    }
}

/// The shared look of the Vehicles fact cards, kept to this file so it doesn't depend on
/// `FactCards.swift`'s private helpers.
enum VehicleFact {
    static let corner: CGFloat = 18

    struct Title: View {
        let text: LocalizedStringKey
        init(_ text: LocalizedStringKey) { self.text = text }
        @Environment(\.dynamicTypeSize) private var typeSize
        var body: some View {
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(typeSize > .large ? 2 : 1)
                .minimumScaleFactor(0.8)
        }
    }

    /// The large figure: bold rounded digits, as on the other fact cards.
    static func figure(_ text: Text) -> some View {
        text.font(.title2.weight(.bold))
            .fontDesign(.rounded)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }

    struct Padding: ViewModifier {
        var bottom: CGFloat = 12
        func body(content: Content) -> some View {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(EdgeInsets(top: 12, leading: 12, bottom: bottom, trailing: 12))
        }
    }

    /// One VoiceOver element: "Balance owed, $85".
    struct Card: ViewModifier {
        let title: LocalizedStringKey
        let value: Text
        func body(content: Content) -> some View {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(title))
                .accessibilityValue(value)
        }
    }

    /// Where the perforation runs on the "On record" ticket.
    struct TearKey: PreferenceKey {
        static var defaultValue: Anchor<CGRect>? { nil }
        static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
    }
}

// MARK: - Vehicle card

/// With multiple vehicles, show the split under each name. For one vehicle the totals
/// directly above the list already give those amounts.
struct VehicleCard: View {
    let vehicle: Vehicle
    let summary: VehicleSummary
    let showsAmounts: Bool
    let isChecking: Bool
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let now = Date.now
        Button(action: action) {
            HStack(spacing: 10) {
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                    : AnyLayout(HStackLayout(spacing: 14))
                layout {
                    PlateCard(plate: vehicle.plate, state: vehicle.state, theme: vehicle.plateTheme, style: .compact)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: vehicle.displayName)
                            .font(.headline)
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                        Text(verbatim: VehicleText.stateName(vehicle.state))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        if showsAmounts && vehicle.lastSuccess != nil {
                            amounts
                            if summary.pendingCents > 0 {
                                Text("\(VehicleFormat.money(cents: summary.pendingCents)) pending")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if isChecking || vehicle.lastError != nil || vehicle.lastSuccess == nil {
                            CheckLine(vehicle: vehicle, isChecking: isChecking, now: now)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.panelCard, in: .rect(cornerRadius: 22))
            .contentShape(.rect(cornerRadius: 22))
        }
        .buttonStyle(PressableCardStyle())
        .accessibilityLabel(VehicleText.spokenName(vehicle))
        .accessibilityValue(vehicle.lastSuccess == nil ? Text(verbatim: spokenStatus(now: now)) : VehicleText.spokenMoney(summary, status: spokenStatus(now: now)))
        .accessibilityHint(Text("Shows this vehicle's balance, payments and tickets"))
    }

    private var amounts: some View {
        let owed = Text("\(VehicleFormat.money(cents: summary.balanceCents)) owed")
            .foregroundStyle(summary.balanceCents > 0 ? VehicleStyle.owedInk : Color.secondary)
        let paid = Text("\(VehicleFormat.money(cents: summary.totalPaidCents)) paid")
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 5) {
                owed
                Text("·")
                paid
            }
            VStack(alignment: .leading, spacing: 2) {
                owed
                paid
            }
        }
        .font(.caption.weight(.medium))
        .monospacedDigit()
        .foregroundStyle(.secondary)
    }

    private func spokenStatus(now: Date) -> String {
        if !isChecking, let error = vehicle.lastError {
            return String(localized: "Last check failed: \(error)")
        }
        return VehicleText.lastCheck(vehicle, isChecking: isChecking, now: now)
    }
}

/// The last check on one line: a spinner while checking, a warning when it failed, else
/// "Checked 3:04 PM".
struct CheckLine: View {
    let vehicle: Vehicle
    let isChecking: Bool
    let now: Date

    var body: some View {
        HStack(spacing: 5) {
            if isChecking {
                ProgressView()
                    .controlSize(.mini)
            } else if vehicle.lastError != nil {
                Image(systemName: "exclamationmark.triangle.fill")
                    .imageScale(.small)
            } else {
                Image(systemName: "clock")
                    .imageScale(.small)
            }
            Text(verbatim: VehicleText.lastCheck(vehicle, isChecking: isChecking, now: now))
                .lineLimit(1)
        }
        .font(.caption)
        .foregroundStyle(!isChecking && vehicle.lastError != nil ? AnyShapeStyle(VehicleStyle.warningInk) : AnyShapeStyle(.secondary))
    }
}

/// Dims a card while pressed, and gives a little unless Reduce Motion is on.
struct PressableCardStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PressableCard(configuration: configuration)
    }

    private struct PressableCard: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .opacity(configuration.isPressed ? 0.75 : 1)
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
                .animation(.smooth(duration: 0.18), value: configuration.isPressed)
        }
    }
}

// MARK: - Tickets

/// A saved ticket with the vehicle it belongs to: the rows of "Recent tickets".
struct VehicleTicket: Identifiable {
    let vehicle: Vehicle
    let ticket: SavedTicket
    var id: TicketRef { TicketRef(vehicleID: vehicle.id, number: ticket.id) }

    @MainActor static func recent(in garage: VehicleStore) -> [VehicleTicket] {
        garage.vehicles.flatMap { vehicle in
            garage.tickets(for: vehicle.id).map { VehicleTicket(vehicle: vehicle, ticket: $0) }
        }.sorted { SavedTicket.listOrder($0.ticket, $1.ticket) }
    }
}

/// Where a ticket stands, for its dot and chip.
enum TicketStanding: Equatable {
    case pending, owed, paid, dismissed
    case other(String)

    init(_ ticket: SavedTicket) {
        if ticket.isAdjudicationPending {
            self = .pending
        } else if ticket.isOutstanding {
            self = .owed
        } else if ticket.isPaid {
            self = .paid
        } else if ticket.isDismissed {
            self = .dismissed
        } else {
            self = .other(ticket.status)
        }
    }

    var dot: Color {
        switch self {
        case .owed: VehicleStyle.owed
        case .paid: VehicleStyle.paid
        case .pending, .dismissed, .other: Color.secondary
        }
    }

    /// The short label for ticket rows.
    var shortLabel: Text {
        switch self {
        case .pending: Text("Pending", comment: "Ticket contested, awaiting a decision")
        case .owed: Text("Owed", comment: "Ticket status chip: a balance is due")
        case .paid: Text("Paid", comment: "Ticket status chip: paid in full")
        case .dismissed: Text("Dismissed", comment: "Ticket status chip: dismissed at adjudication")
        case .other(let label): Text(verbatim: label)
        }
    }
}

/// A capsule with a ticket's status: red when owed, green when paid, grey otherwise. `full`
/// shows the portal's own label ("Paid in full", "Adjudication sustained").
struct StatusChip: View {
    let ticket: SavedTicket
    var full = false

    var body: some View {
        let standing = TicketStanding(ticket)
        let label = full ? Text(verbatim: ticket.status) : standing.shortLabel
        let (ink, fill): (AnyShapeStyle, AnyShapeStyle) = switch standing {
        case .owed: (AnyShapeStyle(VehicleStyle.owedInk), AnyShapeStyle(VehicleStyle.owed.opacity(0.16)))
        case .paid: (AnyShapeStyle(VehicleStyle.paidInk), AnyShapeStyle(VehicleStyle.paid.opacity(0.18)))
        case .pending, .dismissed, .other: (AnyShapeStyle(.secondary), AnyShapeStyle(.fill.secondary))
        }
        label
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(ink)
            .background(fill, in: .capsule)
    }
}

/// One ticket in a list: where, what and when, its status and the amount that matters (the
/// balance when pending or owed, else what it cost).
struct TicketRow: View {
    let ticket: SavedTicket
    /// Shown after the day when the list mixes vehicles.
    var vehicleName: String?

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let standing = TicketStanding(ticket)
        // At the accessibility sizes the status and amount move under the text, which wraps
        // instead of being cut short.
        let isLarge = typeSize.isAccessibilitySize
        HStack(spacing: 12) {
            Circle()
                .fill(standing.dot)
                .frame(width: 10, height: 10)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: VehicleText.location(ticket))
                    .font(.body.weight(.semibold))
                    .lineLimit(isLarge ? 3 : 1)
                Text(verbatim: ticket.violation)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(isLarge ? 3 : 1)
                Group {
                    if let vehicleName {
                        Text("\(VehicleText.day(ticket)) · \(vehicleName)", comment: "A ticket's issue day, then the vehicle's name")
                    } else {
                        Text(verbatim: VehicleText.day(ticket))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(isLarge ? 3 : 1)
                if isLarge {
                    HStack(spacing: 8) { standingAndAmount(standing) }
                        .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !isLarge {
                VStack(alignment: .trailing, spacing: 4) { standingAndAmount(standing) }
                    .fixedSize()
            }
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func standingAndAmount(_ standing: TicketStanding) -> some View {
        StatusChip(ticket: ticket)
        Text(verbatim: VehicleFormat.money(cents: amount(standing)))
            .font(.subheadline.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(standing == .owed ? AnyShapeStyle(VehicleStyle.owedInk) : AnyShapeStyle(.secondary))
    }

    private func amount(_ standing: TicketStanding) -> Int {
        switch standing {
        case .pending, .owed: ticket.balanceCents
        case .paid: ticket.chargesCents
        case .dismissed, .other: ticket.fineCents
        }
    }
}

// MARK: - Checking one vehicle

/// The garage, vehicle page and options menu share the same retry deadline.
struct VehicleCheckButton<Content: View>: View {
    let availableAt: Date?
    var busy = false
    var retry = false
    let action: () -> Void
    @ViewBuilder var label: (Text) -> Content

    @State private var now = Date.now

    var body: some View {
        let seconds = Int(ceil(availableAt?.timeIntervalSince(now) ?? 0))
        Button(action: action) {
            label(title(seconds))
        }
        .monospacedDigit()
        .disabled(busy || seconds > 0)
        .task(id: availableAt) {
            guard let availableAt else { return }
            now = .now
            while now < availableAt {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                now = .now
            }
        }
    }

    private func title(_ seconds: Int) -> Text {
        if busy { return Text("Refreshing…") }
        if seconds > 0 {
            let time = String(format: "%d:%02d", seconds / 60, seconds % 60)
            return Text("Refresh again in \(time)")
        }
        return retry ? Text("Try Again") : Text("Refresh History")
    }
}

/// The state of one vehicle's checks, with the button that checks it again: a spinner while
/// it's checked, the error and "Try Again" after a failure, else when it was last checked
/// and "Refresh History" once the cooldown ends.
struct CheckStatusRow: View {
    let vehicle: Vehicle
    let garage: VehicleStore

    @State private var isUpToDate = false
    @State private var changes = 0
    @State private var failures = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let isChecking = garage.isChecking(vehicle.id)
        let now = Date.now
        // Side by side while the status fits on one line beside the button; otherwise (a
        // failure's message, a narrow panel, larger text) the button goes under the status,
        // so the text is never squeezed into a sliver.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                status(isChecking: isChecking, now: now)
                button(isChecking: isChecking)
            }
            VStack(alignment: .leading, spacing: 10) {
                status(isChecking: isChecking, now: now)
                button(isChecking: isChecking)
                    // Under the text, past the icon; at the accessibility sizes, from the edge.
                    .padding(.leading, typeSize.isAccessibilitySize ? 0 : 40)
            }
        }
        .padding(14)
        .background(Color.panelCard, in: .rect(cornerRadius: 20))
        .accessibilityElement(children: .combine)
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: isChecking)
        .animation(.smooth(duration: 0.3), value: isUpToDate)
        .sensoryFeedback(.success, trigger: changes)
        .sensoryFeedback(.error, trigger: failures)
        // "Already up to date" fades after 3 seconds.
        .task(id: isUpToDate) {
            guard isUpToDate else { return }
            try? await Task.sleep(for: .seconds(3))
            isUpToDate = false
        }
    }

    /// The icon and what's happening: checking, the failure, or the last check.
    private func status(isChecking: Bool, now: Date) -> some View {
        HStack(spacing: 12) {
            Group {
                if isChecking {
                    ProgressView()
                } else if vehicle.lastError != nil {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(VehicleStyle.warningInk)
                } else {
                    Image(systemName: isUpToDate ? "checkmark.circle.fill" : "clock")
                        .foregroundStyle(isUpToDate ? AnyShapeStyle(VehicleStyle.paidInk) : AnyShapeStyle(.secondary))
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .font(.title3.weight(.semibold))
            .frame(width: 28)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                if isChecking {
                    Text("Refreshing history…")
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                } else if let error = vehicle.lastError {
                    Text(verbatim: error)
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Group {
                        if let last = vehicle.lastSuccess {
                            Text("Last successful check: \(VehicleFormat.checkTime(last, now: now))", comment: "After a failed check: when the last good one was, e.g. '3:04 PM'")
                        } else {
                            Text("No successful check yet")
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(verbatim: VehicleText.lastCheck(vehicle, isChecking: false, now: now))
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    if isUpToDate {
                        Text("Already up to date")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .transition(.opacity)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)
        }
    }

    /// Refresh History, or Try Again after a failure.
    @ViewBuilder
    private func button(isChecking: Bool) -> some View {
        if !isChecking {
            VehicleCheckButton(availableAt: garage.nextCheck(for: vehicle),
                               retry: vehicle.lastError != nil, action: check) { $0 }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.soft(.small))
            .fixedSize()
            .disabled(garage.isBusy && !garage.isChecking(vehicle.id))
        }
    }

    /// Runs as a task of its own, so leaving the page doesn't stop the check.
    private func check() {
        let garage = garage, id = vehicle.id
        Task {
            let outcome = await garage.refresh(id)
            switch outcome {
            case .checked(let new, let updated):
                if new + updated > 0 { changes += 1 }
                announceForVoiceOver(RefreshReport(outcomes: [id: outcome]).message)
            case .pending:
                announceForVoiceOver(String(localized: "Waiting for the first scheduled check."))
            case .skipped:
                isUpToDate = true
                announceForVoiceOver(String(localized: "Already up to date"))
            case .failed(let message):
                failures += 1
                announceForVoiceOver(message)
            case .cancelled:
                break
            }
        }
    }
}

// MARK: - Pages

/// The header of a page deeper in Vehicles, as on a street's page: Back, a title and a line
/// under it, and an optional button at the end.
struct VehicleSubpageHeader<Trailing: View>: View {
    let title: Text
    var subtitle: Text?
    let onBack: () -> Void
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            CircleIconButton(symbol: "chevron.left", label: "Back", action: onBack)
            VStack(alignment: .leading, spacing: 1) {
                title
                    .font(.title3.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    subtitle
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
    }
}

extension VehicleSubpageHeader where Trailing == EmptyView {
    init(title: Text, subtitle: Text? = nil, onBack: @escaping () -> Void) {
        self.init(title: title, subtitle: subtitle, onBack: onBack) { EmptyView() }
    }
}

/// A small print paragraph at the foot of a page.
struct VehicleFootnote: View {
    let text: Text

    init(_ text: Text) { self.text = text }
    init(_ key: LocalizedStringKey) { text = Text(key) }

    var body: some View {
        text
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A heading over a group of cards, like `RowGroup`'s.
struct VehicleSectionTitle: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }

    var body: some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.leading, 6)
            .accessibilityAddTraits(.isHeader)
    }
}
