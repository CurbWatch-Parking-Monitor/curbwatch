import SwiftUI

/// Fact cards drawn as the small physical things they describe: a thermal receipt for the fine,
/// a curbside regulation sign for the usual rule, a parking ticket for the count and a meter
/// head for the stay. Each is lit from the top left, with a faint paper grain (or sign sheeting,
/// or brushed metal), a soft contact shadow and a slight curl. Textures are drawn once per size
/// in a Canvas: nothing runs per frame and nothing animates. Paper stays paper in dark mode,
/// dimmed as if in shade so it never glares, and every print colour is fixed, not adaptive, so
/// ink keeps its contrast on it in both modes.
///
/// A row shares one height and splits its width by weight, 10 points apart; when a card would be
/// too narrow for its text (a small phone, larger text sizes) the cards stack instead, and each
/// object takes the wide form it has in life: a receipt line item, a wide plate, a long ticket.
///
///     FactRow { FineFact(dollars: block.typicalFine); CategoryFact(category: block.topCategories.first)
///               TicketCountFact(count: block.ticketCount) }
///
/// Android: each object is a Box with a GenericShape outline (zigzag tear, notched ticket, domed
/// meter), Modifier.shadow for the lift and a drawBehind for the grain, in a
/// Row(Modifier.height(IntrinsicSize.Max)).
struct FactRow<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The narrowest a card can be and still fit its heading and a two-line value.
    @ScaledMetric(relativeTo: .subheadline) private var minCardWidth: CGFloat = 80
    var body: some View {
        FactRowLayout(minCardWidth: typeSize.isAccessibilitySize ? .infinity : minCardWidth) { content }
    }
}

// MARK: - Typical fine: a thermal receipt

/// "Typical fine": the amount as a till prints it, on a slip cut square at the top and torn
/// along the bottom: a dashed rule under the heading, a short barcode at the foot. Stacked at
/// full width it becomes one line item, its name dotted across to the total.
struct FineFact: View {
    let dollars: Int?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        let stock = Stock.thermal(scheme, contrast)
        let heading = PrintedHeading("Typical fine", color: stock.faint)
        // "None" keeps the total's line height, so a block without fines doesn't change the row's.
        let total = ZStack(alignment: .leading) {
            Text(verbatim: "0").font(.system(.title2, design: .monospaced, weight: .bold)).hidden()
            if let dollars { ReceiptTotal(dollars: dollars) } else { FactValue(text: Text("None")) }
        }
        // Its own height always: offered less by the slip's stack, a long total would shrink to fit it.
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(stock.ink)
        let barcode = Barcode().foregroundStyle(stock.faint.opacity(0.7))
        Wide {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    heading.fixedSize()
                    Leader().foregroundStyle(stock.faint).frame(minWidth: 12)
                    total.layoutPriority(1) // the leader gives way, never the total
                }
                barcode.frame(width: 64, height: 6)
            }
        } narrow: {
            VStack(alignment: .leading, spacing: 0) {
                heading
                DashedRule().foregroundStyle(stock.faint).padding(.top, 4).padding(.bottom, 2)
                total
                // At the foot of the slip, in the room the row's tallest card leaves; dropped at
                // the accessibility sizes, where every point goes to the text.
                if !typeSize.isAccessibilitySize {
                    Spacer(minLength: 5)
                    barcode.frame(maxWidth: 40).frame(height: 6)
                }
            }
        }
        .factPadding()
        .background { Receipt(stock: stock) }
        .factCard("Typical fine", weight: Share.fine,
                  value: dollars.map { Text($0, format: .currency(code: "USD").precision(.fractionLength(0))) } ?? Text("None"))
    }
}

/// "$37.00" in the till's monospaced face, the currency sign raised and the cents small, as a
/// total prints; the parts come from the locale's currency format. Drops the cents rather than
/// shrink when a large fine would not fit.
private struct ReceiptTotal: View {
    let dollars: Int
    @ScaledMetric(relativeTo: .title2) private var lift: CGFloat = 6
    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(total(cents: true))
            Text(total(cents: false)).minimumScaleFactor(0.7)
        }
        .font(.system(.title2, design: .monospaced, weight: .bold))
        .lineLimit(1)
    }

    private func total(cents: Bool) -> AttributedString {
        var text = dollars.formatted(.currency(code: "USD").precision(.fractionLength(cents ? 2 : 0)).attributed)
        let small = Font.system(.footnote, design: .monospaced, weight: .bold)
        for run in text.runs {
            if run.numberSymbol == .currency {
                text[run.range].swiftUI.font = small
                text[run.range].swiftUI.baselineOffset = lift
            } else if run.numberSymbol == .decimalSeparator || run.numberPart == .fraction {
                text[run.range].swiftUI.font = small
            }
            // The monospaced point is a full cell wide; close it up on both sides so the cents
            // read as part of one total.
            if run.numberSymbol == .decimalSeparator {
                text[run.range].swiftUI.kern = -1.5
                if run.range.lowerBound > text.startIndex {
                    let before = text.characters.index(before: run.range.lowerBound)
                    text[before..<run.range.lowerBound].swiftUI.kern = -2
                }
            }
        }
        return text
    }
}

// MARK: - Usually for: a curbside regulation sign

/// "Usually for": a regulatory parking plate (the R7/R8 family): reflective white face, an inset
/// border and legend in the rule's colour, its pictogram in the corner, bolted top and bottom.
/// Stacked at full width it becomes a wide plate, the pictogram large at the left.
struct CategoryFact: View {
    let category: String?
    /// Wide pictograms, like the truck, shrink into this box rather than crowd the heading.
    @ScaledMetric(relativeTo: .caption) private var icon: CGFloat = 13
    @ScaledMetric(relativeTo: .subheadline) private var bigIcon: CGFloat = 30
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        let rule = SignRule(category)
        let stock = Stock.sheeting(scheme, contrast)
        let legendColor = rule.tone.legend(scheme)
        let text = category.map { Text(verbatim: $0) } ?? Text("Nothing yet")
        // A word too long for the plate shrinks the legend rather than being hyphenated.
        let lettering = category.map { Text(verbatim: unbreakable($0)) } ?? Text("Nothing yet")
        let heading = PrintedHeading("Usually for", color: stock.faint)
        // Sign lettering: capitals, compressed and heavy like highway type, which also keeps long
        // rules to two lines. (No .lineHeight here: on iOS 26 it stops the text from shrinking to
        // fit and clips a third line.)
        let legend = { (reservesSpace: Bool) in
            FactValue(text: lettering, width: .compressed, weight: .heavy, reservesSpace: reservesSpace, minimumScale: 0.7)
                .textCase(.uppercase)
                .tracking(0.3)
                .foregroundStyle(legendColor)
        }
        let pictogram = { (side: CGFloat) in
            SignPictogram(symbol: rule.symbol, color: legendColor, ink: stock.ink, dark: stock.dark)
                .frame(width: side, height: side)
        }
        let header = HStack(alignment: .center, spacing: 3) {
            heading
            Spacer(minLength: 0)
            pictogram(icon)
        }
        Wide {
            HStack(spacing: 10) {
                pictogram(bigIcon)
                VStack(alignment: .leading, spacing: 2) { heading; legend(false) }
                    // Any rule fits: a long one wraps rather than sending the plate back to narrow.
                    .frame(minWidth: 0, idealWidth: 100, maxWidth: .infinity, alignment: .leading)
            }
        } narrow: {
            VStack(alignment: .leading, spacing: 2) {
                // Up to xLarge the pictogram always shows (the heading shrinks a little for it);
                // above, only where the heading fits beside it at full size.
                if typeSize <= .xLarge {
                    header
                } else {
                    ViewThatFits(in: .horizontal) { header; heading }
                }
                // Two lines kept, so a short rule leaves the plate (and the row) the height a
                // two-line one gives it.
                legend(true)
            }
        }
        // Two points more below than the other cards, to keep the legend's last line off the
        // bottom bolt; the heading's cap height already clears the top one.
        .factPadding(bottom: 14)
        .background { SignPlate(stock: stock, legend: legendColor) }
        .factCard("Usually for", weight: Share.sign, value: text)
    }
}

/// The words of `rule` with a word joiner between their letters, so a line can break only at
/// a space: a word too long for the line makes the text shrink (to its minimum scale) instead.
private func unbreakable(_ rule: String) -> String {
    rule.split(separator: " ", omittingEmptySubsequences: false)
        .map { $0.map(String.init).joined(separator: "\u{2060}") }
        .joined(separator: " ")
}

// MARK: - Past year: a parking ticket

/// "Past year": a violation notice on envelope stock, its heading reversed out of a black band
/// on a stub that tears off along a perforation, the count printed large below.
struct TicketCountFact: View {
    let count: Int
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    /// Digits have no descenders (only the comma does), so the unit can sit a point closer.
    @ScaledMetric(relativeTo: .title2) private var tuck: CGFloat = -1
    var body: some View {
        let stock = Stock.envelope(scheme, contrast)
        // A count that has to shrink keeps the line height of one that doesn't, so no count
        // changes the row's height.
        let number = ZStack(alignment: .leading) {
            Text(verbatim: "0").hidden()
            Text(count, format: .number).lineLimit(1).minimumScaleFactor(0.7)
        }
        .font(.title2.weight(.heavy)).monospacedDigit()
        let unit = (count == 1 ? Text("ticket") : Text("tickets"))
            .font(.caption2.weight(.semibold)).fixedSize()
            .foregroundStyle(stock.faint)
        let barcode = Barcode(trailing: true).foregroundStyle(stock.ink.opacity(0.7))
        VStack(alignment: .leading, spacing: Ticket.gap) {
            PrintedHeading("Past year", color: stock.face, weight: .heavy)
                .frame(maxWidth: .infinity, alignment: .leading)
                .anchorPreference(key: BandFrame.self, value: .bounds) { $0 }
            // In a row the unit always goes under the count, so the card is the same height for
            // 0, 1 or 12,345 tickets; a stacked, full-width ticket sets it beside.
            Wide {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    number; unit
                    barcode.frame(maxWidth: 30).frame(height: 7).frame(maxWidth: .infinity, alignment: .trailing)
                }
            } narrow: {
                VStack(alignment: .leading, spacing: tuck) {
                    number
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        unit
                        barcode.frame(maxWidth: 30).frame(height: 7).frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
            }
            // Its own height always: offered less, the count would shrink to fit it.
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(stock.ink)
        }
        .factPadding()
        .backgroundPreferenceValue(BandFrame.self) { anchor in
            GeometryReader { proxy in Ticket(heading: anchor.map { proxy[$0] }, stock: stock) }
        }
        .factCard("Past year", weight: Share.ticket, value: Text("^[\(count) ticket](inflect: true)"))
    }
}

// MARK: - This stay: a meter head

/// "This stay" on the parked page: the chance lit in its risk colour in the dark window of a
/// domed meter head, the coin slot below.
struct StayFact: View {
    let percentText: String, color: Color
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        let stock = Stock.housing(scheme, contrast)
        VStack(spacing: 4) {
            PrintedHeading("This stay", color: stock.faint)
            Text(verbatim: percentText).font(.title2.weight(.bold)).fontDesign(.rounded).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7)
                .foregroundStyle(color)
                .shadow(color: color.opacity(0.5), radius: 3) // the display's glow
                .frame(maxWidth: .infinity)
                .frame(maxWidth: 180) // a meter's window, even on a stacked, full-width card
                .padding(.vertical, 1)
                .background { MeterWindow() }
            Spacer(minLength: 0)
            CoinSlot().frame(width: 16, height: 3.5)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).padding(12)
        .background { MeterHead(stock: stock) }
        .factCard("This stay", weight: Share.stay, value: Text(verbatim: percentText))
    }
}

// MARK: - Print

/// A printed heading in condensed capitals, as on forms and signs. Shrinks a little to stay on one
/// line at the default text size; wraps at larger ones.
private struct PrintedHeading: View {
    let text: LocalizedStringKey
    var color: Color
    var weight: Font.Weight = .semibold
    init(_ text: LocalizedStringKey, color: Color, weight: Font.Weight = .semibold) {
        self.text = text; self.color = color; self.weight = weight
    }
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        Text(text).font(.caption2.weight(weight).width(.condensed)).textCase(.uppercase).tracking(0.4)
            .foregroundStyle(color)
            .lineLimit(typeSize > .large ? 2 : 1).minimumScaleFactor(0.8)
    }
}

/// A worded value: two lines at the default size, three at larger ones, shrinking a little first.
private struct FactValue: View {
    let text: Text
    var width: Font.Width = .standard
    var weight: Font.Weight = .semibold
    /// Keeps two lines' height even for a one-line value.
    var reservesSpace = false
    var minimumScale: CGFloat = 0.8
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        let max = typeSize > .large ? 3 : 2
        return text.font(.subheadline.weight(weight).width(width))
            .lineLimit(reservesSpace ? 2...max : 1...max).minimumScaleFactor(minimumScale)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The object's own form when it has the full width (stacked cards), else its narrow one. No
/// card in a shared row is ever this wide, so only stacked cards take the wide form.
private struct Wide<WideContent: View, Narrow: View>: View {
    @ViewBuilder var wide: WideContent
    @ViewBuilder var narrow: Narrow
    init(@ViewBuilder _ wide: () -> WideContent, @ViewBuilder narrow: () -> Narrow) {
        self.wide = wide(); self.narrow = narrow()
    }
    var body: some View {
        ViewThatFits(in: .horizontal) { wide.frame(minWidth: 180); narrow }
    }
}

/// A till's dashed rule, a point tall, ending on a whole dash.
private struct DashedRule: View {
    var body: some View {
        Canvas { context, size in
            var x: CGFloat = 0, dashes = Path()
            while x + 2 <= size.width { dashes.addRect(CGRect(x: x, y: 0, width: 2, height: size.height)); x += 3.5 }
            context.fill(dashes, with: .foreground)
        }
        .frame(height: 1)
        .accessibilityHidden(true)
    }
}

/// A dotted leader on the baseline, from a line item's name across to its amount.
private struct Leader: View {
    var body: some View {
        Canvas { context, size in
            var x: CGFloat = 0.6, dots = Path()
            while x + 0.6 <= size.width { dots.addEllipse(in: CGRect(x: x - 0.6, y: 0, width: 1.2, height: 1.2)); x += 3.2 }
            context.fill(dots, with: .foreground)
        }
        .frame(height: 1.2)
        .accessibilityHidden(true)
    }
}

/// Code 128-style bars from a real start-B symbol and a few codes, snapped to whole pixels so
/// they print crisp, ending on a bar.
private struct Barcode: View {
    /// Packs the bars against the trailing edge instead of the leading one.
    var trailing = false
    @Environment(\.displayScale) private var scale
    /// Alternating bar and space widths, in modules.
    private static let modules: [CGFloat] = [2, 1, 1, 2, 1, 4, 1, 1, 3, 1, 2, 2, 2, 2, 1, 2, 1, 2, 1, 3, 1, 1, 2, 2,
                                             2, 1, 2, 1, 3, 1, 1, 2, 1, 3, 2, 1, 3, 1, 1, 1, 2, 3, 2, 1]
    var body: some View {
        let scale = scale, trailing = trailing
        let module = max(1, (0.6 * scale).rounded()) / scale
        Canvas { context, size in
            var x: CGFloat = 0, bars = Path(), i = 0
            while true {
                let w = Self.modules[i % Self.modules.count] * module
                if x + w > size.width { break }
                if i.isMultiple(of: 2) { bars.addRect(CGRect(x: x, y: 0, width: w, height: size.height)) }
                x += w; i += 1
            }
            if trailing { context.translateBy(x: ((size.width - bars.boundingRect.maxX) * scale).rounded() / scale, y: 0) }
            context.fill(bars, with: .foreground)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Stock: the material each object is made of

/// The colours of one material and the ink printed on it, for one appearance. Dark mode keeps
/// the material but dims it, as if in shade, and darkens the ink so it keeps its contrast.
private struct Stock {
    var face: Color, ink: Color, faint: Color
    /// Contact shadow strength: stronger in dark mode, where a soft shadow barely shows.
    var shadow: Double
    var dark: Bool

    /// Thermal till paper: a smooth white; in dark mode a warm grey, as under a street lamp, about
    /// as light as the ticket's envelope stock so no one card outshines the others.
    static func thermal(_ scheme: ColorScheme, _ contrast: ColorSchemeContrast) -> Stock {
        scheme == .dark
            ? Stock(face: Color(red: 0.64, green: 0.625, blue: 0.60), ink: Color(white: 0.07),
                    faint: Color(white: contrast == .increased ? 0.07 : 0.19), shadow: 0.6, dark: true)
            : Stock(face: Color(red: 0.995, green: 0.995, blue: 0.99), ink: Color(white: 0.12),
                    faint: Color(white: contrast == .increased ? 0.12 : 0.40), shadow: 0.16, dark: false)
    }

    /// Retroreflective sign sheeting on an aluminium blank.
    static func sheeting(_ scheme: ColorScheme, _ contrast: ColorSchemeContrast) -> Stock {
        scheme == .dark
            ? Stock(face: Color(red: 0.62, green: 0.63, blue: 0.63), ink: Color(white: 0.07),
                    faint: Color(white: contrast == .increased ? 0.07 : 0.19), shadow: 0.6, dark: true)
            : Stock(face: Color(red: 0.95, green: 0.953, blue: 0.957), ink: Color(white: 0.10),
                    faint: Color(white: contrast == .increased ? 0.10 : 0.38), shadow: 0.16, dark: false)
    }

    /// Goldenrod envelope stock, the colour of a ticket under a wiper.
    static func envelope(_ scheme: ColorScheme, _ contrast: ColorSchemeContrast) -> Stock {
        scheme == .dark
            ? Stock(face: Color(red: 0.72, green: 0.59, blue: 0.30), ink: Color(red: 0.10, green: 0.07, blue: 0.03),
                    faint: contrast == .increased ? Color(red: 0.10, green: 0.07, blue: 0.03) : Color(red: 0.22, green: 0.16, blue: 0.07),
                    shadow: 0.6, dark: true)
            : Stock(face: Color(red: 0.995, green: 0.875, blue: 0.53), ink: Color(red: 0.16, green: 0.11, blue: 0.04),
                    faint: Color(red: 0.36, green: 0.26, blue: 0.10).opacity(contrast == .increased ? 1 : 0.95), shadow: 0.16, dark: false)
    }

    /// A meter's housing: brushed aluminium, gunmetal in dark mode.
    static func housing(_ scheme: ColorScheme, _ contrast: ColorSchemeContrast) -> Stock {
        scheme == .dark
            ? Stock(face: Color(red: 0.30, green: 0.31, blue: 0.33), ink: Color(white: 0.92),
                    faint: Color(white: contrast == .increased ? 0.92 : 0.76), shadow: 0.6, dark: true)
            : Stock(face: Color(red: 0.80, green: 0.81, blue: 0.83), ink: Color(white: 0.10),
                    faint: Color(white: contrast == .increased ? 0.10 : 0.26), shadow: 0.16, dark: false)
    }
}

// MARK: - Objects

/// Lifts a filled outline off the panel: a crisp contact shadow and a soft one below it.
private extension View {
    func lifted(_ stock: Stock) -> some View {
        shadow(color: .black.opacity(stock.shadow), radius: 0.5, y: 0.5)
            .shadow(color: .black.opacity(stock.shadow * 0.6), radius: 3, y: 2)
    }
}

/// Light from the top left: a little brighter there, a little shaded toward the bottom right.
private func light(_ stock: Stock) -> LinearGradient {
    LinearGradient(stops: [
        .init(color: .white.opacity(stock.dark ? 0.16 : 0.5), location: 0),
        .init(color: .white.opacity(0), location: 0.45),
        .init(color: .black.opacity(stock.dark ? 0.08 : 0.04), location: 1),
    ], startPoint: .topLeading, endPoint: .bottomTrailing)
}

/// The slip: shaded at both long edges as if curling up a little, its bottom corners lifted
/// off the panel, a fine thermal grain.
private struct Receipt: View {
    let stock: Stock
    var body: some View {
        let shape = ReceiptShape()
        shape.fill(stock.face)
            .lifted(stock)
            .background(alignment: .bottom) { CurledCorners(opacity: stock.shadow * 0.7) }
            .overlay {
                ZStack {
                    light(stock)
                    LinearGradient(stops: [
                        .init(color: .black.opacity(0.05), location: 0), .init(color: .clear, location: 0.18),
                        .init(color: .clear, location: 0.8), .init(color: .black.opacity(0.06), location: 1),
                    ], startPoint: .leading, endPoint: .trailing)
                    Grain(kind: .thermal, dark: stock.dark)
                }
                .clipShape(shape)
            }
            .overlay { shape.stroke(.black.opacity(stock.dark ? 0.25 : 0.07), lineWidth: 0.5) }
    }
}

/// Two soft shadows under the bottom corners, tilted, as under paper whose corners lift.
private struct CurledCorners: View {
    let opacity: Double
    var body: some View {
        HStack {
            Capsule().frame(maxWidth: .infinity).rotationEffect(.degrees(-4))
            Capsule().frame(maxWidth: .infinity).rotationEffect(.degrees(4))
        }
        .frame(height: 5)
        .foregroundStyle(.black.opacity(opacity))
        .padding(.horizontal, 5)
        .offset(y: 1.5)
        .blur(radius: 2.5)
        .accessibilityHidden(true)
    }
}

/// The plate: sheeting with a faint lattice and a sheen across it, an inset border, a bright
/// rolled edge and two bolts.
private struct SignPlate: View {
    let stock: Stock, legend: Color
    var body: some View {
        let plate = RoundedRectangle(cornerRadius: signCorner, style: .continuous)
        plate.fill(stock.face)
            .lifted(stock)
            .overlay {
                ZStack {
                    light(stock)
                    Grain(kind: .sheeting, dark: stock.dark)
                    // A broad, faint reflection, as sheeting catches the light.
                    LinearGradient(stops: [
                        .init(color: .white.opacity(0), location: 0.3),
                        .init(color: .white.opacity(stock.dark ? 0.14 : 0.85), location: 0.42),
                        .init(color: .white.opacity(0), location: 0.6),
                    ], startPoint: .topLeading, endPoint: .bottomTrailing)
                }
                .clipShape(plate)
            }
            .overlay {
                RoundedRectangle(cornerRadius: signCorner - 3, style: .continuous)
                    .strokeBorder(legend, lineWidth: 1.5).padding(3)
            }
            .overlay {
                plate.strokeBorder(LinearGradient(colors: [.white.opacity(stock.dark ? 0.35 : 0.9), .black.opacity(stock.dark ? 0.3 : 0.12)],
                                                  startPoint: .top, endPoint: .bottom), lineWidth: 0.75)
            }
            .overlay {
                VStack { Bolt(dark: stock.dark); Spacer(minLength: 0); Bolt(dark: stock.dark) }.padding(.vertical, 5.25)
            }
    }
}

/// A round bolt head: domed steel, lit from the top left, with a dark rim.
private struct Bolt: View {
    let dark: Bool
    var body: some View {
        Circle()
            .fill(RadialGradient(colors: dark ? [Color(white: 0.75), Color(white: 0.38)] : [Color(white: 0.97), Color(white: 0.6)],
                                 center: UnitPoint(x: 0.35, y: 0.3), startRadius: 0, endRadius: 3))
            .overlay { Circle().strokeBorder(.black.opacity(dark ? 0.5 : 0.35), lineWidth: 0.5) }
            .frame(width: 4.5, height: 4.5)
            .shadow(color: .black.opacity(0.3), radius: 0.4, y: 0.4)
    }
}

/// The ticket: envelope stock with fibres, a black band behind the heading, the stub folding back
/// a touch at the perforation.
private struct Ticket: View {
    /// The heading's frame, which the band runs behind; the perforation sits just below it.
    let heading: CGRect?
    let stock: Stock
    static let gap: CGFloat = 9
    var body: some View {
        let top = (heading?.minY ?? 12) - 3, bottom = (heading?.maxY ?? 25) + 2.5
        let tear = bottom + (Self.gap - 2.5) / 2 + 1
        let shape = TicketShape(tear: tear)
        shape.fill(stock.face)
            .lifted(stock)
            .overlay {
                ZStack(alignment: .top) {
                    light(stock)
                    Grain(kind: .fibre, dark: stock.dark)
                    Rectangle().fill(stock.ink).frame(height: bottom - top).offset(y: top)
                    // The stub bends back along the perforation: shade just below it.
                    LinearGradient(colors: [.black.opacity(stock.dark ? 0.14 : 0.08), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 6).offset(y: tear)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .clipShape(shape)
            }
            .overlay { shape.stroke(.black.opacity(stock.dark ? 0.25 : 0.08), lineWidth: 0.5) }
    }
}

/// The meter: brushed housing with a domed top and a bright rim.
private struct MeterHead: View {
    let stock: Stock
    var body: some View {
        let head = MeterShape()
        head.fill(stock.face)
            .lifted(stock)
            .overlay {
                ZStack {
                    light(stock)
                    Grain(kind: .brushed, dark: stock.dark)
                }
                .clipShape(head)
            }
            .overlay {
                head.stroke(LinearGradient(colors: [.white.opacity(stock.dark ? 0.3 : 0.8), .black.opacity(stock.dark ? 0.4 : 0.15)],
                                           startPoint: .top, endPoint: .bottom), lineWidth: 1.5)
                    .clipShape(head)
            }
    }
}

/// The meter's window: dark glass sunk into the housing, a reflection across its top.
private struct MeterWindow: View {
    var body: some View {
        let glass = RoundedRectangle(cornerRadius: 7, style: .continuous)
        glass.fill(Color(red: 0.07, green: 0.08, blue: 0.08).shadow(.inner(color: .black, radius: 2, y: 1)))
            .overlay {
                LinearGradient(stops: [
                    .init(color: .white.opacity(0.16), location: 0), .init(color: .white.opacity(0.04), location: 0.45),
                    .init(color: .clear, location: 0.46),
                ], startPoint: .top, endPoint: .bottom)
                .clipShape(glass)
            }
            .overlay { glass.strokeBorder(.white.opacity(0.35), lineWidth: 0.5).offset(y: 0.5).clipShape(glass) }
    }
}

private struct CoinSlot: View {
    var body: some View {
        Capsule().fill(Color.black.opacity(0.85).shadow(.inner(color: .black, radius: 1, y: 0.5)))
            .overlay { Capsule().strokeBorder(.white.opacity(0.3), lineWidth: 0.5).offset(y: 0.5) }
    }
}

// MARK: - Texture

/// A fine, fixed texture for each material, drawn once per size from a seeded generator: specks
/// for thermal paper, short fibres for envelope stock, a lattice for sign sheeting and fine
/// horizontal strokes for brushed metal.
private struct Grain: View {
    enum Kind { case thermal, fibre, sheeting, brushed }
    let kind: Kind, dark: Bool
    var body: some View {
        let kind = kind, dark = dark
        Canvas { context, size in
            var random = SeededRandom(UInt64(size.width.rounded()) &* 977 &+ UInt64(size.height.rounded()))
            func point() -> CGPoint { CGPoint(x: random.unit() * size.width, y: random.unit() * size.height) }
            switch kind {
            case .thermal, .fibre:
                var darkSpecks = Path(), lightSpecks = Path(), fibres = Path()
                for _ in 0..<Int(size.width * size.height / 7) {
                    let p = point(), s = 0.35 + random.unit() * 0.5
                    if random.next() % 3 == 0 { lightSpecks.addRect(CGRect(x: p.x, y: p.y, width: s, height: s)) }
                    else { darkSpecks.addRect(CGRect(x: p.x, y: p.y, width: s, height: s)) }
                }
                if kind == .fibre {
                    for _ in 0..<Int(size.width * size.height / 45) {
                        let p = point(), angle = random.unit() * .pi, length = 1 + random.unit() * 2
                        fibres.move(to: p)
                        fibres.addLine(to: CGPoint(x: p.x + cos(angle) * length, y: p.y + sin(angle) * length))
                    }
                    context.stroke(fibres, with: .color(.black.opacity(dark ? 0.05 : 0.035)), lineWidth: 0.3)
                }
                context.fill(darkSpecks, with: .color(.black.opacity(0.035)))
                context.fill(lightSpecks, with: .color(.white.opacity(dark ? 0.05 : 0.35)))
            case .sheeting:
                // The sealed cells of prismatic sheeting, a faint diamond lattice.
                var lattice = Path(), step: CGFloat = 4.5
                var x = -size.height
                while x < size.width + size.height {
                    lattice.move(to: CGPoint(x: x, y: 0)); lattice.addLine(to: CGPoint(x: x + size.height, y: size.height))
                    lattice.move(to: CGPoint(x: x + size.height, y: 0)); lattice.addLine(to: CGPoint(x: x, y: size.height))
                    x += step
                }
                context.stroke(lattice, with: .color(.black.opacity(dark ? 0.025 : 0.03)), lineWidth: 0.33)
            case .brushed:
                var light = Path(), shade = Path(), y: CGFloat = 0
                while y < size.height {
                    let length = size.width * (0.3 + random.unit() * 0.7), x = random.unit() * (size.width - length)
                    if random.next() % 2 == 0 { light.addRect(CGRect(x: x, y: y, width: length, height: 0.33)) }
                    else { shade.addRect(CGRect(x: x, y: y, width: length, height: 0.33)) }
                    y += 0.66
                }
                context.fill(light, with: .color(.white.opacity(dark ? 0.035 : 0.16)))
                context.fill(shade, with: .color(.black.opacity(dark ? 0.06 : 0.04)))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// SplitMix64: a tiny deterministic generator, so a texture looks the same every time it draws.
private struct SeededRandom {
    private var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func unit() -> CGFloat { CGFloat(next() >> 11) / CGFloat(1 << 53) }
}

// MARK: - Sign rules

/// What a rule's sign looks like, in the MUTCD's colours: red for no-parking rules (R8), green
/// for parking allowed with conditions (R7), black for anything else.
private struct SignRule {
    enum Symbol { case noParking, access, system(String) }
    enum Tone {
        case restrict, permit, other, none
        func legend(_ scheme: ColorScheme) -> Color {
            let dark = scheme == .dark
            return switch self {
            case .restrict: dark ? Color(red: 0.45, green: 0.02, blue: 0.04) : Color(red: 0.76, green: 0.09, blue: 0.11)
            case .permit: dark ? Color(red: 0.0, green: 0.25, blue: 0.13) : Color(red: 0.0, green: 0.46, blue: 0.25)
            case .other: Color(white: dark ? 0.08 : 0.12)
            case .none: Color(white: dark ? 0.20 : 0.40)
            }
        }
    }
    let symbol: Symbol, tone: Tone

    init(_ category: String?) {
        guard let category else { (symbol, tone) = (.system("parkingsign"), .none); return }
        (symbol, tone) = signs[category] ?? (.system("ellipsis.circle"), .other)
    }
}

private let signs: [String: (symbol: SignRule.Symbol, tone: SignRule.Tone)] = [
    "Meter & time limit": (.system("timer"), .permit), "Odd/even side": (.system("arrow.left.arrow.right"), .permit),
    "Permit only": (.system("lanyardcard"), .permit), "Registration & inspection": (.system("checkmark.seal.text.page"), .other),
    "Accessible spot": (.access, .permit), "Snow emergency": (.system("snowflake"), .restrict),
    "No parking zone": (.noParking, .restrict), "Fire hydrant": (.system("flame"), .restrict),
    "Blocking traffic": (.system("car.2"), .restrict), "Loading zone": (.system("box.truck"), .restrict),
    "Other": (.system("ellipsis.circle"), .other),
]

/// The rule's pictogram: an SF Symbol in the legend colour; for no parking the R8 mark, a black P
/// under a red circle and slash; for an accessible spot the access symbol, white on blue.
private struct SignPictogram: View {
    let symbol: SignRule.Symbol, color: Color, ink: Color, dark: Bool
    var body: some View {
        switch symbol {
        case .system(let name):
            Image(systemName: name).resizable().scaledToFit().fontWeight(.bold).foregroundStyle(color)
        case .noParking:
            GeometryReader { proxy in
                let side = min(proxy.size.width, proxy.size.height), line = max(1, side * 0.12)
                ZStack {
                    Text(verbatim: "P").font(.system(size: side * 0.72, weight: .heavy)).foregroundStyle(ink)
                    Circle().strokeBorder(color, lineWidth: line)
                    Capsule().fill(color).frame(width: line, height: side - line).rotationEffect(.degrees(-45))
                }
                .frame(width: side, height: side)
            }
        case .access:
            GeometryReader { proxy in
                let side = min(proxy.size.width, proxy.size.height)
                Image(systemName: "figure.roll").resizable().scaledToFit().fontWeight(.bold)
                    .foregroundStyle(Color(white: dark ? 0.78 : 1))
                    .padding(side * 0.14)
                    .frame(width: side, height: side)
                    .background(dark ? Color(red: 0.02, green: 0.20, blue: 0.47) : Color(red: 0.05, green: 0.30, blue: 0.66),
                                in: .rect(cornerRadius: side * 0.16, style: .continuous))
            }
        }
    }
}

// MARK: - Shapes

private let signCorner: CGFloat = 10

/// Cut square at the top (barely rounded), torn along the bottom in a fine, slightly uneven zigzag.
struct ReceiptShape: Shape {
    static let depth: CGFloat = 2.5
    func path(in rect: CGRect) -> Path {
        let teeth = max(4, Int((rect.width / 5).rounded())), step = rect.width / CGFloat(teeth)
        let edge = rect.maxY - Self.depth
        var random = SeededRandom(UInt64(teeth))
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: edge))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + 2.5))
        path.addQuadCurve(to: CGPoint(x: rect.minX + 2.5, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - 2.5, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + 2.5), control: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: edge))
        for i in stride(from: teeth * 2 - 1, through: 0, by: -1) {
            let jitter = (random.unit() - 0.5) * 0.8
            let y = i.isMultiple(of: 2) ? edge + jitter * 0.6 : rect.maxY - abs(jitter)
            path.addLine(to: CGPoint(x: rect.minX + CGFloat(i) * step / 2, y: y))
        }
        path.closeSubpath()
        return path
    }
}

/// A rounded card with a notch bitten from each side at `tear`, joined by punched perforations.
struct TicketShape: Shape {
    var tear: CGFloat
    func path(in rect: CGRect) -> Path {
        let notch: CGFloat = 3.5, pitch: CGFloat = 3.2, corner: CGFloat = 5
        let y = min(max(tear, rect.minY + corner + notch), rect.maxY - corner - notch)
        var holes = Path()
        for x in [rect.minX, rect.maxX] { holes.addEllipse(in: dot(x, y, notch)) }
        let span = rect.width - 2 * (notch + 3), count = max(1, Int(span / pitch))
        for i in 0...count { holes.addEllipse(in: dot(rect.minX + notch + 3 + span * CGFloat(i) / CGFloat(count), y, 0.7)) }
        return RoundedRectangle(cornerRadius: corner, style: .continuous).path(in: rect).subtracting(holes)
    }
}

/// A meter head: a dome over straight sides, the base gently rounded.
struct MeterShape: Shape {
    func path(in rect: CGRect) -> Path {
        let dome = min(rect.width * 0.32, rect.height * 0.45)
        return UnevenRoundedRectangle(topLeadingRadius: dome, bottomLeadingRadius: 9,
                                      bottomTrailingRadius: 9, topTrailingRadius: dome, style: .continuous).path(in: rect)
    }
}

private func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> CGRect { CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2) }

// MARK: - Layout

private extension View {
    func factPadding(bottom: CGFloat = 12) -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(EdgeInsets(top: 12, leading: 12, bottom: bottom, trailing: 12))
    }
    /// One element for VoiceOver ("Past year, 1,098 tickets") and its share of the row.
    func factCard(_ title: LocalizedStringKey, weight: CGFloat, value: Text) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(title))
            .accessibilityValue(value)
            .layoutValue(key: FactWeight.self, value: weight)
    }
}

private struct FactWeight: LayoutValueKey { static let defaultValue: CGFloat = 1 }

/// Each card's share of a row's width. The sign gets more than it used to, so its heading and
/// pictogram fit side by side; the rest are set so that the narrowest card is the same fraction
/// of each row as before (0.95 / 3.10 of the Risk row, 0.95 / 2.97 of the Parked row), and each
/// row stacks at exactly the widths and text sizes it always has.
private enum Share {
    static let fine: CGFloat = 0.977, sign: CGFloat = 1.1, ticket: CGFloat = 1.111, stay: CGFloat = 0.977
}

/// The ticket's heading, which its black band runs behind and its perforation runs under.
private struct BandFrame: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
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
