import SwiftUI

/// Repeat the date on each ticket only when the cities cover different weeks.
struct WeeklySnapshot: View {
    let rows: [StreetStanding]
    let opening: String?
    let select: (StreetStanding) -> Void

    var body: some View {
        let period = StreetStanding.sharedPeriod(rows)
        VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Label("Weekly snapshot", systemImage: "calendar")
                        .font(.system(.headline, design: .rounded, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    if let period {
                        Text(verbatim: period)
                            .font(.caption.weight(.semibold))
                            .multilineTextAlignment(.trailing)
                            .foregroundStyle(.white.opacity(0.9))
                    }
                }
                if rows.count > 1, rows.last?.rank == 1, let first = rows.first {
                    Text("\(first.tieCount.formatted()) streets tied for first")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.86))
                }
            }
            .padding(.horizontal, 3)
            .padding(.bottom, 2)
            ForEach(rows) { row in
                Button { select(row) } label: {
                    RankedTicket(row: row, includePeriod: period == nil, busy: opening == row.id)
                }
                .buttonStyle(PosterPress())
                .accessibilityHint("Show the street and its blocks on the map")
            }
        }
    }
}

private struct RankedTicket: View {
    let row: StreetStanding
    let includePeriod: Bool
    let busy: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let color = MedalFinish(rank: row.rank).tint
        let stub: CGFloat = 53
        let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                                          : AnyLayout(HStackLayout(spacing: 6))
        HStack(spacing: 12) {
            Text(row.rank, format: .number.precision(.integerLength(2)))
                .font(.system(.title2, design: .rounded, weight: .black))
                .foregroundStyle(color)
                .lineLimit(1).minimumScaleFactor(0.5)
                .frame(width: stub)
                .accessibilityLabel("Rank \(row.rank)")
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: row.podiumLabels.street)
                        .font(.subheadline.bold())
                    Text(verbatim: row.podiumLabels.location)
                        .foregroundStyle(.white.opacity(0.8))
                    if includePeriod, let period = row.city.period {
                        Text(verbatim: period).foregroundStyle(.white.opacity(0.8))
                    }
                }
                .font(.caption.weight(.medium))
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: typeSize >= .xxLarge ? .leading : .trailing, spacing: 0) {
                    Text(row.entry.tickets, format: .number)
                        .font(.system(.title3, design: .rounded, weight: .bold))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text(row.entry.tickets == 1 ? "ticket" : "tickets")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.82))
                }
                .fixedSize()
            }
            if busy {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: "chevron.right")
                    .font(.caption.bold())
                    .foregroundStyle(.white.opacity(0.72))
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(.white)
        .multilineTextAlignment(.leading)
        .padding(.trailing, 12)
        .padding(.vertical, 11)
        .frame(minHeight: 60)
        .background { TicketPaper(color: color, stub: stub) }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}
