import SwiftUI
import UIKit

// Pieces the Vehicles pages share: colours, fact cards, the vehicle card and the plate shelf,
// ticket rows and status chips, the check status card, and the deeper pages' header.

// MARK: - Colours

/// Money owed is red everywhere in Vehicles; a check that failed is amber, with a warning sign,
/// so the two never read as the same thing. Small text uses deeper "ink" shades in light mode,
/// where the bright risk colours would be too faint on the off-white panel.
enum VehicleStyle {
    /// A balance owed: the dot on a row, the stroke on its fact card.
    static let owed = RiskLevel.high.color
    /// Behind white text (the owed tag and pill): a deeper red that keeps the text readable.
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

    /// "New York · Plate only", "Ohio", "State not set".
    static func identity(_ vehicle: Vehicle) -> String {
        let state = stateName(vehicle.state)
        return vehicle.kind == .plate ? String(localized: "\(state) · Plate only") : state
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
        if isChecking { return String(localized: "Checking with Syracuse…") }
        if vehicle.lastError != nil { return String(localized: "Last check failed") }
        return VehicleFormat.checked(vehicle.lastSuccess ?? vehicle.lastChecked, now: now)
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

/// "Balance owed": every saved ticket's balance. Red, with a red edge, once anything is owed.
/// Self-contained (see CHANGES-ui.md): it lays out in `FactRow` with the default weight of 1.
struct BalanceOwedFact: View {
    let cents: Int
    /// Unpaid tickets, for the line under the amount.
    var outstanding: Int?

    var body: some View {
        let isOwed = cents > 0
        let money = VehicleFormat.money(cents: cents)
        let shape = RoundedRectangle(cornerRadius: VehicleFact.corner, style: .continuous)
        VStack(alignment: .leading, spacing: 3) {
            VehicleFact.Title("Balance owed")
            VehicleFact.figure(Text(verbatim: money))
                .foregroundStyle(isOwed ? VehicleStyle.owedInk : .primary)
                .contentTransition(.numericText(value: Double(cents)))
            Group {
                if !isOwed {
                    Text("Nothing owed")
                } else if let outstanding {
                    Text("^[\(outstanding) unpaid ticket](inflect: true)")
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(2)
        }
        .modifier(VehicleFact.Padding())
        .background {
            shape.fill(.fill.tertiary)
            if isOwed {
                shape.strokeBorder(VehicleStyle.owed.opacity(0.45), lineWidth: 1)
            }
        }
        .modifier(VehicleFact.Card(title: "Balance owed", value: Text(verbatim: money)))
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
        .background(.fill.tertiary, in: ReceiptShape())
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
                TicketShape(tear: tear).fill(.fill.tertiary)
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

/// One saved vehicle in the list: its plate, its name and state, the last check, and what's
/// owed and paid. Opens the vehicle. VoiceOver reads it as one button: "My car, plate A B C 1 2 3
/// 4, New York", then "Balance owed $85, total paid $120. Checked 3:04 PM".
struct VehicleCard: View {
    let vehicle: Vehicle
    let summary: VehicleSummary
    let isChecking: Bool
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let now = Date.now
        Button(action: action) {
            VStack(alignment: .leading, spacing: 12) {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 10) {
                        plate
                        names(now: now)
                    }
                } else {
                    HStack(spacing: 14) {
                        plate
                        names(now: now)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                Divider()
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline) {
                        MoneyFigure(title: "Balance owed", cents: summary.balanceCents, isOwed: summary.balanceCents > 0)
                        Spacer(minLength: 12)
                        MoneyFigure(title: "Total paid", cents: summary.totalPaidCents, alignment: .trailing)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        MoneyFigure(title: "Balance owed", cents: summary.balanceCents, isOwed: summary.balanceCents > 0)
                        MoneyFigure(title: "Total paid", cents: summary.totalPaidCents)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.fill.tertiary, in: .rect(cornerRadius: 22))
            .contentShape(.rect(cornerRadius: 22))
        }
        .buttonStyle(PressableCardStyle())
        .accessibilityLabel(VehicleText.spokenName(vehicle))
        .accessibilityValue(VehicleText.spokenMoney(summary, status: spokenStatus(now: now)))
        .accessibilityHint(Text("Shows this vehicle's tickets"))
    }

    private var plate: some View {
        PlateCard(plate: vehicle.plate, state: vehicle.state, kind: vehicle.kind, style: .compact)
    }

    private func names(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: vehicle.displayName)
                .font(.headline)
                .lineLimit(1)
            Text(verbatim: VehicleText.identity(vehicle))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            CheckLine(vehicle: vehicle, isChecking: isChecking, now: now)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

/// A caption over an amount: "Balance owed / $85".
private struct MoneyFigure: View {
    let title: LocalizedStringKey
    let cents: Int
    var isOwed = false
    var alignment: HorizontalAlignment = .leading

    var body: some View {
        VStack(alignment: alignment, spacing: 1) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(verbatim: VehicleFormat.money(cents: cents))
                .font(.title3.weight(.bold))
                .fontDesign(.rounded)
                .monospacedDigit()
                .foregroundStyle(isOwed ? VehicleStyle.owedInk : .primary)
                .contentTransition(.numericText(value: Double(cents)))
        }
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

// MARK: - Plate shelf

/// Every saved plate in a row you can scroll sideways, each opening its vehicle, with the
/// amount owed tagged on its corner (a spinner while it's being checked), ending in a dashed
/// "+" plate that adds one.
struct PlateShelf: View {
    let garage: VehicleStore
    let onOpen: (Vehicle.ID) -> Void
    let onAdd: () -> Void

    var body: some View {
        let now = Date.now
        ScrollView(.horizontal) {
            HStack(spacing: 12) {
                ForEach(garage.vehicles) { vehicle in
                    let summary = garage.summary(for: vehicle.id)
                    let isChecking = garage.isChecking(vehicle.id)
                    Button {
                        onOpen(vehicle.id)
                    } label: {
                        PlateCard(plate: vehicle.plate, state: vehicle.state, kind: vehicle.kind, style: .compact)
                            .overlay(alignment: .topTrailing) {
                                CornerTag(owedCents: summary.balanceCents, isChecking: isChecking, failed: vehicle.lastError != nil)
                                    .offset(x: 8, y: -8)
                            }
                    }
                    .buttonStyle(PressableCardStyle())
                    .accessibilityLabel(VehicleText.spokenName(vehicle))
                    .accessibilityValue(VehicleText.spokenMoney(summary, status: VehicleText.lastCheck(vehicle, isChecking: isChecking, now: now)))
                    .accessibilityHint(Text("Shows this vehicle's tickets"))
                }
                AddPlateTile(action: onAdd)
            }
            // Room for the corner tags, which reach above the plates.
            .padding(.top, 10)
            .padding(.bottom, 4)
        }
        .scrollIndicators(.hidden)
        .animation(.smooth(duration: 0.3), value: garage.checking)
    }
}

/// The amount owed on a plate's corner, a spinner while it's checked, or a warning when its
/// last check failed. Nothing when all is well.
private struct CornerTag: View {
    let owedCents: Int
    let isChecking: Bool
    let failed: Bool

    var body: some View {
        Group {
            if isChecking {
                ProgressView()
                    .controlSize(.mini)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(.background).shadow(color: .black.opacity(0.18), radius: 2, y: 1))
            } else if owedCents > 0 {
                Text(verbatim: VehicleFormat.money(cents: owedCents))
                    .font(.caption2.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(VehicleStyle.owedFill.gradient, in: .capsule)
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
            } else if failed {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(VehicleStyle.warningInk)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(.background).shadow(color: .black.opacity(0.18), radius: 2, y: 1))
            }
        }
        // Sized with the fixed-size plate it sits on, so at the largest text sizes it never
        // covers the plate's characters. The amount is in each plate's VoiceOver value and
        // in the fact cards above.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .transition(.opacity)
        .accessibilityHidden(true)
    }
}

/// A narrow dashed outline with a "+": add a vehicle. Narrow, so two plates and it fit across
/// the summary beside the rail.
private struct AddPlateTile: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
            Image(systemName: "plus")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.tint)
                .frame(width: 48, height: PlateCard.compactSize.height)
                .background(.fill.quaternary, in: shape)
                .overlay { shape.strokeBorder(.tint.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])) }
                .contentShape(shape)
        }
        .buttonStyle(PressableCardStyle())
        .accessibilityLabel(Text("Add a vehicle"))
    }
}

// MARK: - Tickets

/// A saved ticket with the vehicle it belongs to: the rows of "Recent tickets".
struct VehicleTicket: Identifiable {
    let vehicle: Vehicle
    let ticket: SavedTicket
    var id: TicketRef { TicketRef(vehicleID: vehicle.id, number: ticket.id) }
}

/// Where a ticket stands, for its dot and chip.
enum TicketStanding: Equatable {
    case owed, paid, dismissed
    case other(String)

    init(_ ticket: SavedTicket) {
        if ticket.isOutstanding {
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
        case .dismissed, .other: Color.secondary
        }
    }

    /// The short label for rows: "Owed", "Paid", "Dismissed", or the portal's own.
    var shortLabel: Text {
        switch self {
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
        case .dismissed, .other: (AnyShapeStyle(.secondary), AnyShapeStyle(.fill.secondary))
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
/// balance when owed, else what it cost).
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
        case .owed: ticket.balanceCents
        case .paid: ticket.chargesCents
        case .dismissed, .other: ticket.fineCents
        }
    }
}

// MARK: - Checking one vehicle

/// The state of one vehicle's checks, with the button that checks it again: a spinner while
/// it's checked, the error and "Try Again" after a failure, else when it was last checked
/// and "Check Now". A check that the store skips (under a minute since the last) shows
/// "Already up to date" for 3 seconds.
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
        .background(.fill.tertiary, in: .rect(cornerRadius: 20))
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
                    Text("Checking with Syracuse…")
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
                    Text(verbatim: VehicleFormat.checked(vehicle.lastSuccess ?? vehicle.lastChecked, now: now))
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

    /// Check Now, or Try Again (forced) after a failure; nothing while checking.
    @ViewBuilder
    private func button(isChecking: Bool) -> some View {
        if !isChecking {
            Button {
                check(force: vehicle.lastError != nil)
            } label: {
                if vehicle.lastError != nil { Text("Try Again") } else { Text("Check Now") }
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.soft(.small))
            .fixedSize()
            .disabled(garage.isBusy && !garage.isChecking(vehicle.id))
        }
    }

    /// Runs as a task of its own, so leaving the page doesn't stop the check.
    private func check(force: Bool) {
        let garage = garage, id = vehicle.id
        Task {
            let outcome = await garage.refresh(id, force: force)
            switch outcome {
            case .checked(let new, let updated):
                if new + updated > 0 { changes += 1 }
                announceForVoiceOver(RefreshReport(outcomes: [id: outcome]).message)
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
        HStack(spacing: 6) {
            CircleIconButton(symbol: "chevron.left", label: "Back", action: onBack)
                .padding(.leading, -4)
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
