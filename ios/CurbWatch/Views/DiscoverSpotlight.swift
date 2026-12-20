import SwiftUI

/// Keep the four main destinations in place. Only the expanded page asks
/// for weekly data, and it shares the reports' existing cache and refresh.
struct DiscoverFooter: View {
    let panel: PanelModel
    let cityCode: String?
    @Environment(\.isPanelFull) private var expanded
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let story = expanded ? panel.discovery.spotlight(for: cityCode) : nil
        let refresh = expanded && cityCode != nil && phase == .active && panel.discoverPage == nil
        VStack(alignment: .leading, spacing: 0) {
            if let story {
                Divider()
                Button { panel.openSpotlight(story) } label: {
                    SpotlightLabel(story: story)
                }
                .buttonStyle(PosterPress())
                .accessibilityHint(story.hint)
            } else {
                Label("Report dates vary by city. Tap a street to explore its blocks.", systemImage: "calendar")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .visualEffect { content, proxy in
                        let room = proxy.bounds(of: .scrollView)?.maxY ?? .infinity
                        return content.opacity(min(1, max(0, (room - 44) / 44)))
                    }
            }
        }
        .padding(.top, 12)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: story != nil)
        .task(id: refresh) {
            if refresh { await panel.discovery.load() }
        }
    }
}

/// One editorial line on the panel itself, without a third illustrated card.
private struct SpotlightLabel: View {
    let story: DiscoverSpotlight

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "lightbulb.fill")
                    .foregroundStyle(.orange.gradient)
                    .accessibilityHidden(true)
                Text("Weekly spotlight")
                Spacer(minLength: 6)
                Image(systemName: "chevron.forward")
                    .font(.caption.bold())
                    .accessibilityHidden(true)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)

            story.headline
                .font(.system(.title3, design: .rounded))
                .foregroundStyle(.primary)
                .lineSpacing(2)

            if let period = story.city.period {
                Text("\(story.city.name) · \(period)")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .multilineTextAlignment(.leading)
        .padding(.vertical, 16)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

private extension DiscoverSpotlight {
    var hint: LocalizedStringKey {
        switch self {
        case .fact: "Show the weekly ticket breakdown"
        case .ranking: "Show this city’s street rankings"
        }
    }

    var headline: Text {
        switch self {
        case .fact(let item):
            let fact = item.fact
            let category = Text(item.kind.ticketType)
            if fact.tickets == 1 {
                return Text("The city’s only \(category) ticket was issued on **\(fact.street)**.")
            }
            if fact.streetTickets == 1 {
                return Text("**1 of \(fact.tickets, format: .number)** \(category) tickets was issued on **\(fact.street)**.")
            }
            return Text("**\(fact.streetTickets, format: .number) of \(fact.tickets, format: .number)** \(category) tickets were issued on **\(fact.street)**.")
        case .ranking(let row):
            let count = row.entry.tickets
            if row.tieCount > 1 {
                return Text("**\(row.entry.street)** tied for the most tickets with **\(count, format: .number)**.")
            }
            return Text("**\(row.entry.street)** led the city with **^[\(count, format: .number) ticket](inflect: true)**.")
        }
    }
}

private extension WeeklySpotlight.Kind {
    var ticketType: LocalizedStringKey {
        switch self {
        case .noParking: "no-parking"
        case .restricted: "restricted-zone"
        case .doubleParking: "double-parking"
        case .sweeping: "street-cleaning"
        case .alternate: "alternate-side"
        case .meter: "meter and time-limit"
        case .rush: "rush-hour"
        case .loading: "loading-zone"
        case .hydrant: "fire hydrant"
        case .registration: "registration and inspection"
        }
    }
}
