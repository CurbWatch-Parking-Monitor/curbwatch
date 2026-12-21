import SwiftUI

/// A sheet of dot paper, right out to the edges of the panel.
struct NerdsBackdrop: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let paper = dark ? Color(red: 0.075, green: 0.125, blue: 0.13)
                         : Color(red: 0.975, green: 0.97, blue: 0.935)
        Canvas { context, size in
            var dots = Path()
            for x in stride(from: 10.0, through: size.width, by: 18) {
                for y in stride(from: 9.0, through: size.height, by: 18) {
                    dots.addEllipse(in: CGRect(x: x, y: y, width: 1.7, height: 1.7))
                }
            }
            context.fill(dots, with: .color(dark ? .mint.opacity(0.18) : .black.opacity(0.13)))
        }
        .background(paper)
        .accessibilityHidden(true)
    }
}

private let ink = Color(red: 0.075, green: 0.12, blue: 0.14)

private struct FactWeekHeader: View {
    let title: LocalizedStringKey
    let period: String?

    var body: some View {
        let heading = Label(title, systemImage: "calendar")
            .font(.system(.subheadline, design: .rounded, weight: .bold))
        let dates = (period.map { Text(verbatim: $0) } ?? Text("Dates vary by city"))
            .font(.caption.weight(.semibold))
            .opacity(0.8)
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                heading.fixedSize()
                Spacer(minLength: 0)
                dates.fixedSize()
            }
            VStack(alignment: .leading, spacing: 3) {
                heading
                dates
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct WeeklyFacts: View {
    let items: [WeeklySpotlight]
    let filteredByCity: Bool
    let select: (WeeklySpotlight) -> Void

    var body: some View {
        let period = CityStreetWeek.sharedPeriod(items.map(\.city))
        VStack(alignment: .leading, spacing: 13) {
            FactWeekHeader(title: "Weekly stats", period: period)
                .padding(.horizontal, 3)
                .accessibilityAddTraits(.isHeader)
            ForEach(items) { item in
                Button { select(item) } label: {
                    JokeRow(item: item, location: filteredByCity ? item.fact.street : item.city.name,
                            period: period == nil ? item.city.period : nil)
                }
                .buttonStyle(PosterPress())
                .accessibilityHint("Show the weekly ticket breakdown")
            }
        }
    }
}

private struct JokeRow: View {
    let item: WeeklySpotlight
    let location: String
    let period: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let stacked = typeSize >= .xxLarge
        HStack(spacing: 12) {
            if !stacked { FactSticker(kind: item.kind) }
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    if stacked { Image(systemName: item.kind.symbol).accessibilityHidden(true) }
                    Text(verbatim: location)
                        .font(.system(.caption, design: .monospaced, weight: .semibold))
                        .textCase(.uppercase)
                        .tracking(0.4)
                }
                .foregroundStyle(ink.opacity(0.74))
                Text(item.kind.punchline)
                    .font(.system(.title2, design: .rounded, weight: .heavy))
                    .tracking(-0.45)
                if let period {
                    Label { Text(verbatim: period) } icon: { Image(systemName: "calendar") }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ink.opacity(0.8))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            Image(systemName: "arrow.right")
                .font(.system(size: 16, weight: .bold))
                .frame(width: 33, height: 33)
                .background(.white.opacity(0.6), in: .circle)
                .accessibilityHidden(true)
        }
        .multilineTextAlignment(.leading)
        .foregroundStyle(ink)
        .padding(16)
        .frame(minHeight: 110)
        .background(item.kind.paper, in: .rect(cornerRadius: 24))
        .contentShape(.rect(cornerRadius: 24))
        .accessibilityElement(children: .combine)
    }
}

private extension WeeklySpotlight.Kind {
    var title: LocalizedStringKey {
        switch self {
        case .noParking: "No-parking tickets"
        case .restricted: "Restricted-zone tickets"
        case .doubleParking: "Double-parking tickets"
        case .sweeping: "Street-cleaning tickets"
        case .alternate: "Alternate-side tickets"
        case .meter: "Meter & time-limit tickets"
        case .rush: "Rush-hour tickets"
        case .loading: "Loading-zone tickets"
        case .hydrant: "Fire hydrant tickets"
        case .registration: "Registration & inspection tickets"
        }
    }

    var punchline: LocalizedStringKey {
        switch self {
        case .noParking, .restricted: "You can’t park there."
        case .doubleParking: "The second row is for passengers."
        case .sweeping: "The broom had dibs."
        case .alternate: "Even the streets take sides."
        case .meter: "Just five more minutes, right?"
        case .rush: "Everyone’s in a hurry but the car."
        case .loading: "Still loading…"
        case .hydrant: "Reserved for the big red truck."
        case .registration: "The sticker had an expiration date."
        }
    }

    var paper: Color {
        switch self {
        case .noParking, .restricted, .hydrant: Color(red: 1, green: 0.86, blue: 0.48)
        case .meter, .doubleParking, .rush: Color(red: 0.62, green: 0.92, blue: 0.82)
        case .sweeping, .loading: Color(red: 0.66, green: 0.83, blue: 1)
        case .alternate, .registration: Color(red: 1, green: 0.73, blue: 0.62)
        }
    }

    var symbol: String {
        switch self {
        case .noParking, .restricted: "parkingsign"
        case .doubleParking: "car.side.fill"
        case .sweeping: "wind"
        case .alternate: "arrow.left.arrow.right"
        case .meter: "timer"
        case .rush: "speedometer"
        case .loading: "shippingbox.fill"
        case .hydrant: "drop.fill"
        case .registration: "doc.text.fill"
        }
    }
}

/// Small die-cut drawings. The same illustration identifies the joke on both pages.
private struct FactSticker: View {
    let kind: WeeklySpotlight.Kind

    var body: some View {
        ZStack {
            Circle().fill(.white)
                .shadow(color: ink.opacity(0.2), radius: 1.5, y: 2)
            switch kind {
            case .noParking, .restricted:
                Image(systemName: "parkingsign")
                    .font(.system(size: 27, weight: .black))
                Circle().strokeBorder(lineWidth: 5).padding(4).foregroundStyle(.red)
                Capsule().fill(.red).frame(width: 41, height: 5).rotationEffect(.degrees(45))
            case .doubleParking:
                VStack(spacing: -1) {
                    Image(systemName: kind.symbol).offset(x: -3)
                    Image(systemName: kind.symbol).offset(x: 3).foregroundStyle(.orange)
                }
                .font(.system(size: 18, weight: .semibold))
            case .meter:
                RoundedRectangle(cornerRadius: 2).frame(width: 12, height: 7).offset(y: -20)
                Circle().strokeBorder(lineWidth: 3.5).padding(7).offset(y: 2)
                Circle().trim(from: 0.75, to: 1)
                    .stroke(.orange, lineWidth: 10).frame(width: 15, height: 15).offset(y: 2)
                Capsule().frame(width: 3, height: 14).offset(y: -6)
                    .rotationEffect(.degrees(52)).offset(y: 2)
                Circle().frame(width: 6, height: 6).offset(y: 2)
            case .sweeping:
                ZStack {
                    Capsule().frame(width: 5, height: 27).offset(y: -8)
                    UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: 2,
                                           bottomTrailingRadius: 2, topTrailingRadius: 6)
                        .fill(.orange).frame(width: 23, height: 16).offset(y: 11)
                    Capsule().frame(width: 20, height: 4).offset(y: 4)
                    HStack(spacing: 5) {
                        ForEach(0..<3) { _ in Capsule().frame(width: 2, height: 7) }
                    }.offset(y: 16)
                }
                .rotationEffect(.degrees(43))
                Image(systemName: "sparkle").font(.system(size: 12)).offset(x: -8, y: -12)
            default:
                Image(systemName: kind.symbol)
                    .font(.system(size: 24, weight: .bold))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(ink, .orange)
            }
        }
        .foregroundStyle(ink)
        .frame(width: 54, height: 54)
        .rotationEffect(.degrees(kind == .meter ? 11 : -10))
        .accessibilityHidden(true)
    }
}

struct FactDetailPage: View {
    let panel: PanelModel
    let item: WeeklySpotlight
    let obstruction: PanelObstruction
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        PanelPage(obstruction: obstruction, headerVerticalInset: 15) {
            HStack(spacing: 12) {
                CircleIconButton(symbol: "chevron.left", label: "Back") { panel.goBack() }
                Text(typeSize.isAccessibilitySize ? "Data for nerds" : item.kind.punchline)
                    .font(.system(.title3, design: .rounded, weight: .bold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.78)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                if typeSize < .xxLarge { FactSticker(kind: item.kind) }
            }
        } content: {
            VStack(alignment: .leading, spacing: 14) {
                // At large accessibility sizes the headline should scroll away
                // instead of taking up the entire fixed header.
                if typeSize.isAccessibilitySize {
                    Text(item.kind.punchline)
                        .font(.system(.title2, design: .rounded, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                }
                cityTotals
                ReportStreetLink(panel: panel) { opening, select in
                    streetButton(loading: opening != nil) { select(item.match) }
                }
                Label("These counts cover one week. The map shows a year of tickets by block.", systemImage: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(.primary.opacity(0.72))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var cityTotals: some View {
        let layout = typeSize >= .xLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                                        : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        return VStack(alignment: .leading, spacing: 8) {
            FactWeekHeader(title: "Weekly total", period: item.city.period)
            Text(verbatim: item.city.name).font(.subheadline.bold())
            layout {
                Text(item.fact.tickets, format: .number)
                    .font(.system(.largeTitle, design: .rounded, weight: .heavy))
                    .fontWidth(.expanded)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .layoutPriority(1)
                Text(item.kind.title)
                    .font(.system(.headline, design: .rounded, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider().overlay(ink.opacity(0.18))
            layout {
                Label("Daily average citywide", systemImage: "chart.bar")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(item.dailyAverage, format: .number.precision(.fractionLength(0...1)))
                    .fontWeight(.bold)
                    .monospacedDigit()
            }
            .font(.subheadline.weight(.medium))
        }
        .foregroundStyle(ink)
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(item.kind.paper, in: .rect(cornerRadius: 24))
        .accessibilityElement(children: .combine)
    }

    private func streetButton(loading: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Top mapped street")
                            .font(.system(.caption, design: .monospaced, weight: .semibold))
                            .textCase(.uppercase)
                            .tracking(0.4)
                            .foregroundStyle(.primary.opacity(0.72))
                        Text(verbatim: item.fact.street)
                            .font(.system(.title3, design: .rounded, weight: .bold))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if loading {
                        ProgressView()
                    } else {
                        Image(systemName: "map.fill")
                            .font(.system(size: 17))
                            .foregroundStyle(ink)
                            .frame(width: 38, height: 38)
                            .background(item.kind.paper, in: .circle)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    streetCount
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("\(item.streetShare, format: .percent.precision(.significantDigits(1...3))) of that week’s citywide total for this violation")
                        .font(.subheadline)
                        .foregroundStyle(.primary.opacity(0.74))
                        .fixedSize(horizontal: false, vertical: true)
                    ShareBar(share: item.streetShare)
                }
                if let total = item.streetTotal {
                    Divider()
                    LabeledContent("All violations here that week", value: total.formatted())
                        .font(.subheadline)
                }
                Label("See blocks on the map", systemImage: "arrow.up.right")
                    .font(.subheadline.bold())
            }
            .multilineTextAlignment(.leading)
            .padding(18)
            .background(.background, in: .rect(cornerRadius: 24))
            .contentShape(.rect(cornerRadius: 24))
        }
        .buttonStyle(PosterPress())
        .disabled(loading)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Show the featured street on the map")
    }

    private var streetCount: Text {
        if item.fact.tickets == 1 {
            Text("The only ticket for this violation was issued here.")
        } else if item.fact.streetTickets == 1 {
            Text("One of those tickets was issued here.")
        } else {
            Text("**\(item.fact.streetTickets, format: .number)** of those tickets were issued here.")
        }
    }
}

private struct ShareBar: View {
    let share: Double
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    var body: some View {
        GeometryReader { proxy in
            Capsule().fill(.primary.opacity(0.11))
                .overlay(alignment: .leading) {
                    Rectangle().fill(scheme == .dark ? Color.mint : Color(red: 0.0, green: 0.42, blue: 0.39))
                        .frame(width: proxy.size.width * (appeared || reduceMotion ? share : 0))
                }
                .clipShape(.capsule)
        }
        .frame(height: 10)
        .onAppear {
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.52)) { appeared = true }
        }
        .accessibilityHidden(true)
    }
}
