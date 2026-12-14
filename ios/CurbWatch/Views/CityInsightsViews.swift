import SwiftUI
import UIKit

/// A noninteractive miniature of the same 168 hours shown in Explore.
/// The whole row is a single, easily tappable destination.
struct ExploreCityRow: View {
    let insights: CityInsights
    let onExplore: () -> Void

    var body: some View {
        Button(action: onExplore) {
            HStack(spacing: 12) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        title
                        Spacer(minLength: 0)
                        miniature
                    }
                    title
                }
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .buttonStyle(RowButtonStyle())
        .background(.fill.tertiary, in: .rect(cornerRadius: 19))
        .clipShape(.rect(cornerRadius: 19))
        .accessibilityLabel("Explore Syracuse")
        .accessibilityHint("Shows ticket activity by day and hour, busiest streets and common violations.")
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Explore Syracuse")
                .font(.headline)
            Text("Tickets by street and hour")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var miniature: some View {
        Canvas { context, size in
            let step = size.width / 24
            for index in 0..<168 {
                let rect = CGRect(x: CGFloat(index % 24) * step, y: CGFloat(index / 24) * 5,
                                  width: step - 1, height: 4)
                let intensity = insights.intensity(at: index)
                let color = intensity == 0 ? Color.primary.opacity(0.06) : WeekGrid.color(intensity)
                context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(color))
            }
        }
        .frame(width: 96, height: 34)
        .accessibilityHidden(true)
    }
}

/// City-wide patterns on the search page: the busiest streets at
/// an hour, when tickets get written across the week, and what they are for.
/// The week grid picks the hour; the street list follows it.
struct CityInsightsSections: View {
    let insights: CityInsights
    let clock: CityClock
    let now: Date
    let weekFirst: Bool
    /// The weekday-hour slot picked in the grid; nil follows the clock.
    @Binding var pickedSlot: Int?
    let onOpenStreet: (StreetEntry) -> Void

    private var nowSlot: Int {
        CityInsights.slot(weekday: clock.weekday(of: now), hour: clock.calendar.component(.hour, from: now))
    }

    var body: some View {
        let slot = pickedSlot ?? nowSlot
        VStack(alignment: .leading, spacing: 22) {
            if weekFirst { week(slot) }
            BusyStreetsSection(
                streets: insights.busiestStreets(at: slot), weeks: insights.weeks,
                title: pickedSlot == nil ? Text("Busiest streets this hour") : Text("Busiest streets, \(slotText(slot))"),
                onNow: pickedSlot == nil ? nil : { withAnimation(.smooth(duration: 0.3)) { pickedSlot = nil } },
                onOpen: onOpenStreet
            )
            if !weekFirst { week(slot) }
            CategoriesSection(categories: insights.categories, weeks: insights.weeks)
        }
    }

    private func week(_ slot: Int) -> some View {
        let count = insights.weeks > 0 ? Int((Double(insights.slotActivity[slot]) / Double(insights.weeks)).rounded()) : 0
        let record = switch count {
        case 0: String(localized: "Almost never ticketed")
        case 1: String(localized: "About 1 block ticketed in a typical week")
        default: String(localized: "About \(count) blocks ticketed in a typical week")
        }
        return VStack(alignment: .leading, spacing: 8) {
            Text(weekFirst ? "Ticket activity across Syracuse" : "When tickets get written")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 6)
            WeekActivityCard(clock: clock, slot: slot, nowSlot: nowSlot, record: record, intensity: insights.intensity) { picked in
                pickedSlot = picked == nowSlot ? nil : picked
            }
        }
    }

    private func slotText(_ slot: Int) -> String {
        "\(clock.shortWeekday(slot / 24)) \(clock.hourText(slot % 24))"
    }
}

// MARK: - Busiest streets

private struct BusyStreetsSection: View {
    let streets: [CityInsights.BusyStreet]
    let weeks: Int
    let title: Text
    let onNow: (() -> Void)?
    let onOpen: (StreetEntry) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                title
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 8)
                if let onNow {
                    Button("Now", systemImage: "clock.arrow.circlepath", action: onNow)
                        .font(.footnote.weight(.semibold))
                        .labelStyle(.titleAndIcon)
                        .buttonStyle(.borderless)
                        .transition(.blurReplace)
                }
            }
            .padding(.horizontal, 6)
            VStack(spacing: 0) {
                if streets.isEmpty {
                    Text("No tickets on record at this hour.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(Array(streets.enumerated()), id: \.element.id) { index, busy in
                    Button { onOpen(busy.street) } label: {
                        BusyStreetRow(rank: index + 1, busy: busy, weeks: weeks)
                    }
                    .buttonStyle(RowButtonStyle())
                    if index < streets.count - 1 {
                        Divider().padding(.leading, 50)
                    }
                }
            }
            .background(.fill.tertiary, in: .rect(cornerRadius: 22))
            .clipShape(.rect(cornerRadius: 22))
            .animation(.smooth(duration: 0.3), value: streets.map(\.id))
        }
    }
}

private struct BusyStreetRow: View {
    let rank: Int
    let busy: CityInsights.BusyStreet
    let weeks: Int

    var body: some View {
        HStack(spacing: 12) {
            Text(rank, format: .number)
                .font(.subheadline.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(busy.level.color)
                .frame(width: 22, height: 22)
                .background(busy.level.color.opacity(0.16), in: .circle)
            VStack(alignment: .leading, spacing: 2) {
                Text(busy.street.name)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                Text("Tickets in \(busy.ticketedDays) of the last \(weeks) weeks")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            Spacer(minLength: 8)
            Text(busy.chance.percentText)
                .font(.body.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(busy.level.color)
                .contentTransition(.numericText(value: busy.chance))
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(busy.street.name))
        .accessibilityValue(Text("Number \(rank). Tickets in \(busy.ticketedDays) of the last \(weeks) weeks at this hour."))
        .accessibilityHint(Text("Shows the street's blocks."))
    }
}

// MARK: - When tickets get written

/// The block grid has its own selection so exploring an hour never changes
/// the parking duration or the hour used by citywide search.
struct BlockWeek: View {
    let block: StreetBlock
    let city: CityRiskMap
    let clock: CityClock
    let now: Date
    @State private var selection: Int?

    var body: some View {
        let current = CityInsights.slot(weekday: clock.weekday(of: now), hour: clock.calendar.component(.hour, from: now))
        let slot = selection ?? current
        let result = city.hourlyRisk(for: block, at: slot)
        let record = String(localized: "\(result.chance.percentText) · Ticketed in \(result.ticketedDays) of \(result.comparableDays) weeks")
        WeekActivityCard(clock: clock, slot: slot, nowSlot: current, record: record, intensity: {
            // Use the same square-root scale as the city heatmap so quieter
            // hours remain distinct. The readout always uses the actual rate.
            city.hourlyRisk(for: block, at: $0).chance.squareRoot()
        }) { picked in
            selection = picked == current ? nil : picked
        }
    }
}

/// Seven weekday rows by 24 hours, warmer where more blocks were ticketed. Tap a
/// cell, or slide sideways along the grid, to pick an hour.
private struct WeekActivityCard: View {
    let clock: CityClock
    let slot: Int
    let nowSlot: Int
    let record: String
    let intensity: (Int) -> Double
    let onPick: (Int) -> Void

    private static let labelWidth: CGFloat = 16

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            readout
            HStack(alignment: .top, spacing: 6) {
                VStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { weekday in
                        Text(clock.initial(weekday))
                            .font(.caption2.weight(slot / 24 == weekday ? .bold : .medium))
                            .foregroundStyle(slot / 24 == weekday ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                            .frame(width: Self.labelWidth, height: WeekGrid.rowHeight + WeekGrid.gap)
                    }
                }
                .accessibilityHidden(true)
                VStack(spacing: 4) {
                    WeekGrid(intensity: intensity, slot: slot, nowSlot: nowSlot, onPick: onPick)
                    hourAxis
                }
            }
            legend
        }
        .padding(16)
        .background(.fill.tertiary, in: .rect(cornerRadius: 22))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Ticket activity by day and hour"))
        .accessibilityValue(Text(accessibilityValue))
        .accessibilityHint(Text("Swipe up or down to change the hour."))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onPick((slot + 1) % 168)
            case .decrement: onPick((slot + 167) % 168)
            @unknown default: break
            }
        }
    }

    private var readout: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(clock.weekdayName(slot / 24)) \(clock.hourText(slot % 24))")
                    .font(.headline)
                    .contentTransition(.numericText())
                Text(verbatim: record)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
            Spacer(minLength: 4)
            if slot == nowSlot {
                Text("Now")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.gradient, in: .capsule)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.2), value: slot)
    }

    private var hourAxis: some View {
        GeometryReader { proxy in
            let step = proxy.size.width / 24
            ForEach([0, 6, 12, 18], id: \.self) { hour in
                Text(clock.compactHourText(hour))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .position(x: step * (CGFloat(hour) + 0.5), y: 7)
            }
        }
        .frame(height: 14)
        .accessibilityHidden(true)
    }

    private var legend: some View {
        HStack(spacing: 8) {
            Text("Quieter")
            LinearGradient(colors: (0...4).map { WeekGrid.color(Double($0) / 4) }, startPoint: .leading, endPoint: .trailing)
                .frame(height: 6)
                .clipShape(.capsule)
                .frame(maxWidth: 120)
            Text("Busier")
            Spacer(minLength: 0)
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
    }

    private var accessibilityValue: String {
        let when = "\(clock.weekdayName(slot / 24)) \(clock.hourText(slot % 24))"
        return slot == nowSlot ? "\(when), now, \(record)" : "\(when), \(record)"
    }
}

private struct WeekGrid: View {
    let intensity: (Int) -> Double
    let slot: Int
    let nowSlot: Int
    let onPick: (Int) -> Void

    static let rowHeight: CGFloat = 15
    static let gap: CGFloat = 3
    static var height: CGFloat { 7 * (rowHeight + gap) - gap }

    @State private var width: CGFloat = 0

    /// Empty hours stay faint; the rest warm from the low-risk green to red.
    static func color(_ intensity: Double) -> Color {
        let low = RiskLevel.low.color, moderate = RiskLevel.moderate.color, high = RiskLevel.high.color
        let hue = intensity < 0.5
            ? low.mix(with: moderate, by: intensity * 2)
            : moderate.mix(with: high, by: (intensity - 0.5) * 2)
        return hue.opacity(0.16 + 0.84 * intensity)
    }

    var body: some View {
        Canvas { context, size in
            let cell = cellSize(in: size.width)
            for index in 0..<168 {
                let rect = frame(of: index, cell: cell)
                let intensity = self.intensity(index)
                let shape = Path(roundedRect: rect, cornerRadius: 3.5, style: .continuous)
                context.fill(shape, with: .color(intensity > 0 ? Self.color(intensity) : Color.primary.opacity(0.06)))
            }
            // The current hour: a small dot, unless it is the picked one.
            if nowSlot != slot {
                let rect = frame(of: nowSlot, cell: cell)
                let dot = CGRect(x: rect.midX - 2, y: rect.midY - 2, width: 4, height: 4)
                context.fill(Path(ellipseIn: dot), with: .color(.primary.opacity(0.85)))
            }
        }
        .frame(height: Self.height)
        // The ring can extend past the first or last cell without the canvas clipping it.
        .overlay {
            GeometryReader { proxy in
                let rect = frame(of: slot, cell: cellSize(in: proxy.size.width))
                RoundedRectangle(cornerRadius: 5)
                    .stroke(.primary, lineWidth: 2)
                    .frame(width: rect.width + 3, height: rect.height + 3)
                    .position(x: rect.midX, y: rect.midY)
            }
            .allowsHitTesting(false)
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
        .contentShape(.rect)
        .onTapGesture(coordinateSpace: .local) { point in pick(at: point) }
        .gesture(HorizontalScrub { point in pick(at: point) })
        .sensoryFeedback(.selection, trigger: slot)
    }

    private func cellSize(in width: CGFloat) -> CGSize {
        CGSize(width: (width - 23 * Self.gap) / 24, height: Self.rowHeight)
    }

    private func frame(of index: Int, cell: CGSize) -> CGRect {
        CGRect(
            x: CGFloat(index % 24) * (cell.width + Self.gap),
            y: CGFloat(index / 24) * (cell.height + Self.gap),
            width: cell.width, height: cell.height
        )
    }

    private func pick(at point: CGPoint) {
        guard width > 0 else { return }
        let hour = min(23, max(0, Int(point.x / (width / 24))))
        let weekday = min(6, max(0, Int(point.y / (Self.rowHeight + Self.gap))))
        let picked = CityInsights.slot(weekday: weekday, hour: hour)
        if picked != slot { onPick(picked) }
    }
}

/// A sideways drag along the grid. It starts only when the finger heads more
/// sideways than up or down, so the panel still scrolls and resizes from here,
/// and it wins over the panel's swipe back.
private struct HorizontalScrub: UIGestureRecognizerRepresentable {
    let onMove: (CGPoint) -> Void

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began, .changed: onMove(context.converter.localLocation)
        default: break
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y)
        }

        /// Other pans (the swipe back, scrolling) wait to see whether this one starts.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer
        }
    }
}

// MARK: - What gets ticketed

private struct CategoriesSection: View {
    let categories: [CityInsights.Category]
    let weeks: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RowGroup(title: "What gets ticketed", items: categories) { category in
                CategoryRow(category: category, largest: categories.first?.share ?? 1)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
            }
            Text("Shares include only the three most common violations on each block over \(weeks) weeks. Source: City of Syracuse Open Data.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
        }
    }
}

private struct CategoryRow: View {
    let category: CityInsights.Category
    let largest: Double

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: Self.symbol(for: category.name))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.tint)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(category.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(shareText)
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                }
                GeometryReader { proxy in
                    Capsule()
                        .fill(.tint.opacity(0.8))
                        .frame(width: max(4, proxy.size.width * category.share / max(largest, 0.0001)))
                }
                .frame(height: 5)
                .background(Color.primary.opacity(0.06), in: .capsule)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(category.name))
        .accessibilityValue(Text("\(shareText) of included tickets"))
    }

    /// "31%", or "<1%" for kinds too rare to round up to one.
    private var shareText: String {
        category.share >= 0.005 ? category.share.percentText : "<\(0.01.percentText)"
    }

    static func symbol(for name: String) -> String {
        switch name {
        case "Meter & time limit": "clock"
        case "Odd/even side": "arrow.left.arrow.right"
        case "Registration & inspection": "doc.text"
        case "No parking zone": "nosign"
        case "Loading zone": "shippingbox"
        case "Fire hydrant": "flame"
        case "Accessible spot": "figure.roll"
        case "Permit only": "person.text.rectangle"
        case "Blocking traffic": "exclamationmark.triangle"
        case "Snow emergency": "snowflake"
        default: "ellipsis.circle"
        }
    }
}

// MARK: - Formatting

extension CityClock {
    /// "10 AM"
    func hourText(_ hour: Int) -> String {
        var style = Date.FormatStyle.dateTime.hour()
        style.timeZone = calendar.timeZone
        return hourDate(hour).formatted(style)
    }

    /// "6a", or "06" where the locale uses a 24-hour clock.
    func compactHourText(_ hour: Int) -> String {
        var style = Date.FormatStyle.dateTime.hour(.defaultDigits(amPM: .narrow))
        style.timeZone = calendar.timeZone
        return hourDate(hour).formatted(style)
    }

    /// "Fri" for weekday 4.
    func shortWeekday(_ weekday: Int) -> String {
        calendar.shortStandaloneWeekdaySymbols[(weekday + 1) % 7]
    }

    /// "F" for weekday 4.
    func initial(_ weekday: Int) -> String {
        calendar.veryShortStandaloneWeekdaySymbols[(weekday + 1) % 7]
    }

    private func hourDate(_ hour: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 1, day: 5, hour: hour)) ?? .now
    }
}
