import SwiftUI

/// Fact cards shaped like what they describe: a torn receipt, a curbside sign, a perforated
/// parking ticket and a meter-domed stay. A row shares one height and splits its width by
/// weight, 10 points apart; when a card would be too narrow for its text (a small phone,
/// larger text sizes) the cards stack instead.
///
///     FactRow { FineFact(dollars: block.typicalFine); CategoryFact(category: block.topCategories.first)
///               TicketCountFact(count: block.ticketCount) }
///
/// Android: each shape is a GenericShape (rounded rect, lineTo zigzag, circles cut out with
/// Path.combine(PathOperation.Difference)) in a Row(Modifier.height(IntrinsicSize.Max)).
struct FactRow<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The narrowest a card can be and still fit its caption and a two-line value.
    @ScaledMetric(relativeTo: .subheadline) private var minCardWidth: CGFloat = 80
    var body: some View {
        FactRowLayout(minCardWidth: typeSize.isAccessibilitySize ? .infinity : minCardWidth) { content }
    }
}

/// "Typical fine": the amount as a receipt prints it, on a slip torn along the bottom.
struct FineFact: View {
    let dollars: Int?
    @ScaledMetric(relativeTo: .title2) private var lift: CGFloat = 5 // raises the "$", as on a price
    var body: some View {
        let lift = lift
        VStack(alignment: .leading, spacing: 3) {
            FactTitle("Typical fine")
            if let dollars {
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    Text(verbatim: "$").font(.subheadline.weight(.bold)).fontDesign(.rounded).foregroundStyle(.secondary)
                        .alignmentGuide(.firstTextBaseline) { $0[.firstTextBaseline] + lift }
                    bigNumber(Text(dollars, format: .number))
                }
            } else {
                FactValue(text: Text("None"))
            }
        }
        .factPadding()
        .background(.fill.tertiary, in: ReceiptShape())
        .factCard("Typical fine", weight: 0.95,
                  value: dollars.map { Text($0, format: .currency(code: "USD").precision(.fractionLength(0))) } ?? Text("None"))
    }
}

/// "Usually for": a regulation sign plate with the border, bolt holes and pictogram of that rule.
struct CategoryFact: View {
    let category: String?
    /// Wide pictograms, like the truck, shrink into this box rather than crowd the label.
    @ScaledMetric(relativeTo: .caption) private var icon: CGFloat = 12
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        let sign = category.flatMap { signs[$0] } ?? ("parkingsign", .secondary)
        let text = category.map { Text(verbatim: $0) } ?? Text("Nothing yet")
        // Above xLarge the caption needs the room; the coloured plate still says "sign".
        let showsIcon = typeSize <= .xLarge || typeSize.isAccessibilitySize
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 2) {
                FactTitle("Usually for")
                Spacer(minLength: 0)
                if showsIcon {
                    Image(systemName: sign.symbol).resizable().scaledToFit().fontWeight(.semibold)
                        .foregroundStyle(sign.tone).frame(width: icon, height: icon)
                }
            }
            // Condensed, like sign lettering; it also keeps long rules to two lines.
            FactValue(text: text, width: .condensed)
        }
        .factPadding()
        .background {
            SignShape().fill(.fill.tertiary).overlay {
                RoundedRectangle(cornerRadius: cardCorner - 3.5, style: .continuous)
                    .strokeBorder(sign.tone.opacity(0.45), lineWidth: 1).padding(3.5)
            }
        }
        .factCard("Usually for", weight: 1.07, value: text)
    }
}

/// "Past year": a parking ticket, its label on a stub above a perforation, the count large below.
struct TicketCountFact: View {
    let count: Int
    @Environment(\.colorScheme) private var colorScheme
    /// Digits have no descenders, so a unit stacked under them can sit a little closer.
    @ScaledMetric(relativeTo: .title2) private var tuck: CGFloat = -3
    var body: some View {
        let number = bigNumber(Text(count, format: .number))
        let unit = (count == 1 ? Text("ticket") : Text("tickets"))
            .font(.caption2.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
        VStack(alignment: .leading, spacing: 3) {
            FactTitle("Past year")
            // The unit beside the count when it fits, tucked under it when it doesn't.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 3) { number; unit }
                VStack(alignment: .leading, spacing: tuck) { number; unit }
            }
            .anchorPreference(key: TearLine.self, value: .top) { $0 }
        }
        .factPadding()
        .backgroundPreferenceValue(TearLine.self) { anchor in
            GeometryReader { proxy in
                // Midway between the label's descenders and the tops of the digits.
                let tear = anchor.map { proxy[$0].y + 1 } ?? proxy.size.height / 2
                // A warm stub that never costs the label contrast: deeper in dark mode,
                // paler (manila) in light mode.
                let dark = colorScheme == .dark
                let stub = dark ? Color(red: 0.2, green: 0.1, blue: 0) : Color(red: 1, green: 0.95, blue: 0.75)
                TicketShape(tear: tear).fill(.fill.tertiary).overlay {
                    TicketShape(tear: tear).fill(stub.opacity(dark ? 0.35 : 0.4))
                        .mask(alignment: .top) { Rectangle().frame(height: max(0, tear)) }
                }
            }
        }
        .factCard("Past year", weight: 1.08, value: Text("^[\(count) ticket](inflect: true)"))
    }
}

/// "This stay" on the parked page: the chance in its risk colour, under a meter's domed head.
struct StayFact: View {
    let percentText: String, color: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            FactTitle("This stay")
            bigNumber(Text(verbatim: percentText)).foregroundStyle(color)
        }
        .factPadding()
        .background(.fill.tertiary, in: UnevenRoundedRectangle(topLeadingRadius: 30, bottomLeadingRadius: cardCorner,
            bottomTrailingRadius: cardCorner, topTrailingRadius: 30, style: .continuous))
        .factCard("This stay", weight: 0.95, value: Text(verbatim: percentText))
    }
}

private let cardCorner: CGFloat = 18

/// Shrinks a little to stay on one line at the default text size; wraps at larger ones.
private struct FactTitle: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
            .lineLimit(typeSize > .large ? 2 : 1).minimumScaleFactor(0.8)
    }
}

/// A worded value: two lines at the default size, three at larger ones, shrinking a little first.
private struct FactValue: View {
    let text: Text
    var width: Font.Width = .standard
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        text.font(.subheadline.weight(.semibold).width(width))
            .lineLimit(typeSize > .large ? 3 : 2).minimumScaleFactor(0.8)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The large figure on a card: bold rounded digits, as on the risk dial.
private func bigNumber(_ text: Text) -> some View {
    text.font(.title2.weight(.bold)).fontDesign(.rounded).monospacedDigit()
        .lineLimit(1).minimumScaleFactor(0.7)
}

private extension View {
    func factPadding() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(12)
    }
    /// One element for VoiceOver ("Past year, 1,098 tickets") and its share of the row.
    func factCard(_ title: LocalizedStringKey, weight: CGFloat, value: Text) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(title))
            .accessibilityValue(value)
            .layoutValue(key: FactWeight.self, value: weight)
    }
}

/// The pictogram and colour of the curbside sign for each kind of ticket: red for
/// no-stopping rules, green for time and permit rules, blue for access.
private let signs: [String: (symbol: String, tone: Color)] = [
    "Meter & time limit": ("timer", .green), "Odd/even side": ("arrow.left.arrow.right", .green),
    "Permit only": ("lanyardcard", .green), "Registration & inspection": ("checkmark.seal.text.page", .blue),
    "Accessible spot": ("figure.roll", .blue), "Snow emergency": ("snowflake", .cyan),
    "No parking zone": ("nosign", .red), "Fire hydrant": ("flame", .red), "Blocking traffic": ("car.2", .red),
    "Loading zone": ("box.truck", .orange), "Other": ("ellipsis.circle", .secondary),
]

/// Rounded at the top, torn in a fine zigzag along the bottom.
struct ReceiptShape: Shape {
    func path(in rect: CGRect) -> Path {
        let depth: CGFloat = 3, teeth = max(2, Int((rect.width / 8).rounded()))
        let step = rect.width / CGFloat(teeth), edge = rect.maxY - depth
        let slip = UnevenRoundedRectangle(topLeadingRadius: cardCorner, topTrailingRadius: cardCorner, style: .continuous)
            .path(in: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height - depth))
        // Teeth overlapping the slip by a point, unioned so no seam shows whatever the winding.
        var torn = Path()
        torn.addLines([CGPoint(x: rect.minX, y: edge - 1)] + (0...teeth * 2).map {
            CGPoint(x: rect.minX + CGFloat($0) * step / 2, y: $0.isMultiple(of: 2) ? edge : rect.maxY)
        } + [CGPoint(x: rect.maxX, y: edge - 1)])
        torn.closeSubpath()
        return slip.union(torn)
    }
}

/// A rounded plate with two bolt holes punched through, top and bottom centre.
struct SignShape: Shape {
    func path(in rect: CGRect) -> Path {
        var holes = Path()
        for y in [rect.minY + 7.5, rect.maxY - 7.5] { holes.addEllipse(in: dot(rect.midX, y, 1.75)) }
        return RoundedRectangle(cornerRadius: cardCorner, style: .continuous).path(in: rect).subtracting(holes)
    }
}

/// A rounded card with a notch bitten from each side at `tear`, joined by punched perforations.
struct TicketShape: Shape {
    var tear: CGFloat
    func path(in rect: CGRect) -> Path {
        let notch: CGFloat = 5, gap: CGFloat = 5
        let y = min(max(tear, rect.minY + cardCorner), rect.maxY - cardCorner)
        var holes = Path()
        for x in [rect.minX, rect.maxX] { holes.addEllipse(in: dot(x, y, notch)) }
        let span = rect.width - 2 * (notch + gap), dots = max(1, Int(span / gap))
        for i in 0...dots { holes.addEllipse(in: dot(rect.minX + notch + gap + span * CGFloat(i) / CGFloat(dots), y, 1.1)) }
        return RoundedRectangle(cornerRadius: cardCorner, style: .continuous).path(in: rect).subtracting(holes)
    }
}

private func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> CGRect { CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2) }

private struct FactWeight: LayoutValueKey { static let defaultValue: CGFloat = 1 }

/// Where the count starts on a ticket, so its perforation runs between label and count.
private struct TearLine: PreferenceKey {
    static var defaultValue: Anchor<CGPoint>? { nil }
    static func reduce(value: inout Anchor<CGPoint>?, nextValue: () -> Anchor<CGPoint>?) { value = value ?? nextValue() }
}

/// Splits the width by each card's weight, 10 points apart; every card gets the tallest one's
/// height. If the narrowest card would be under `minCardWidth`, stacks them at full width.
private struct FactRowLayout: Layout {
    static let spacing: CGFloat = 10
    let minCardWidth: CGFloat

    private func widths(_ total: CGFloat, _ subviews: Subviews) -> [CGFloat] {
        let weights = subviews.map { $0[FactWeight.self] }
        let free = max(0, total - Self.spacing * CGFloat(max(0, subviews.count - 1)))
        return weights.map { free * $0 / max(weights.reduce(0, +), 0.01) }
    }

    private func stacks(_ widths: [CGFloat]) -> Bool { (widths.min() ?? 0) < minCardWidth }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 320 // ideal: a typical column
        let shares = widths(width, subviews)
        if stacks(shares) {
            let heights = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
            return CGSize(width: width, height: heights.reduce(0, +) + Self.spacing * CGFloat(max(0, subviews.count - 1)))
        }
        let height = zip(shares, subviews)
            .map { $1.sizeThatFits(ProposedViewSize(width: $0, height: nil)).height }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let shares = widths(bounds.width, subviews)
        if stacks(shares) {
            var y = bounds.minY
            for subview in subviews {
                let height = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height
                subview.place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: height))
                y += height + Self.spacing
            }
            return
        }
        var x = bounds.minX
        for (width, subview) in zip(shares, subviews) {
            subview.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width + Self.spacing
        }
    }
}
