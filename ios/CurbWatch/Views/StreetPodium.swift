import SwiftUI

extension StreetStanding {
    /// Use the classic 2–1–3 arrangement only for a sole winner. Equal counts
    /// keep the same medal and elevation, including ties beyond the first three.
    static func podiumOrder(_ leaders: [Self]) -> [Self] {
        guard leaders.count == 3, leaders[0].rank != leaders[1].rank else { return leaders }
        return [leaders[1], leaders[0], leaders[2]]
    }

    /// NYC encodes the borough in the street key. Show it in the location
    /// line while retaining the exact key for map lookups.
    var podiumLabels: (street: String, location: String) {
        if city.code == NYCTicketServices.code, let split = entry.street.range(of: " · ") {
            let borough = String(entry.street[split.upperBound...])
            return (String(entry.street[..<split.lowerBound]), String(localized: "\(borough), NYC"))
        }
        return (entry.street, city.name)
    }
}

struct StreetPodium: View {
    let rows: [StreetStanding]
    let opening: String?
    let select: (StreetStanding) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var burst = false

    var body: some View {
        // Make room for larger headers by reducing the decorative metalwork.
        let compact = typeSize.isAccessibilitySize
        HStack(alignment: .bottom, spacing: 7) {
            ForEach(StreetStanding.podiumOrder(rows)) { row in
                Button { select(row) } label: {
                    PodiumStep(row: row, busy: opening == row.id, compact: compact)
                }
                .buttonStyle(PosterPress())
                .accessibilityLabel("Rank \(row.rank), \(row.podiumLabels.street), \(row.podiumLabels.location)")
                .accessibilityValue("^[\(row.entry.tickets) ticket](inflect: true), \(row.city.period ?? "")")
                .accessibilityHint("Show this street on the map")
                .accessibilitySortPriority(Double(4 - row.rank))
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 3)
        .frame(maxWidth: .infinity, minHeight: compact ? 122 : 202, alignment: .bottom)
        .background {
            if !reduceMotion {
                MedalBurst(progress: burst ? 1 : 0)
                    .animation(.linear(duration: 1.12).delay(0.18), value: burst)
                    .allowsHitTesting(false)
            }
        }
        .onAppear { burst = true }
        .accessibilityElement(children: .contain)
    }
}

/// Shared by the stage, the ticket stubs and the Discover illustration.
enum LeaderboardPalette {
    static let midnight = Color(red: 0.055, green: 0.085, blue: 0.14)
    static let slate = Color(red: 0.16, green: 0.225, blue: 0.32)
    static let mist = Color(red: 0.45, green: 0.57, blue: 0.68)
    static let dusk = Color(red: 0.55, green: 0.43, blue: 0.49)
    static let gold = MedalFinish(rank: 1)
}

/// Satin finishes keep the rank colors distinct against the same blue glass.
struct MedalFinish {
    let highlight: Color
    let metal: Color
    let shade: Color

    init(rank: Int) {
        switch rank {
        case 1:
            highlight = Color(red: 1, green: 0.956, blue: 0.83)
            metal = Color(red: 0.89, green: 0.734, blue: 0.455)
            shade = Color(red: 0.33, green: 0.215, blue: 0.095)
        case 2:
            highlight = Color(red: 0.94, green: 0.965, blue: 0.99)
            metal = Color(red: 0.705, green: 0.771, blue: 0.84)
            shade = Color(red: 0.205, green: 0.26, blue: 0.335)
        default:
            highlight = Color(red: 0.995, green: 0.875, blue: 0.795)
            metal = Color(red: 0.815, green: 0.57, blue: 0.445)
            shade = Color(red: 0.345, green: 0.195, blue: 0.145)
        }
    }

    var tint: Color { metal.mix(with: highlight, by: 0.35) }

    var rim: LinearGradient {
        LinearGradient(colors: [metal, highlight, metal, shade.mix(with: metal, by: 0.48), tint],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

private struct PodiumStep: View {
    let row: StreetStanding
    let busy: Bool
    let compact: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var raised = false

    var body: some View {
        let finish = MedalFinish(rank: row.rank)
        let visible = raised || reduceMotion
        let delay = Double(3 - row.rank) * 0.085
        VStack(spacing: 0) {
            RankMedal(rank: row.rank, finish: finish, shine: raised && !reduceMotion)
                .scaleEffect((visible ? 1 : 0.55) * (compact ? 0.56 : 1))
                .frame(height: compact ? (row.rank == 1 ? 34 : 21) : nil)
                .padding(.bottom, 1)
            Text(verbatim: row.podiumLabels.street)
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.68)
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.42), radius: 2, y: 1)
                .padding(.horizontal, 2)
                .frame(height: compact ? 24 : 33)
            ZStack(alignment: .top) {
                PodiumPlinth(finish: finish)
                if busy {
                    ProgressView().tint(.white).padding(.top, compact ? 18 : 26)
                } else {
                    VStack(spacing: 0) {
                        Text(row.entry.tickets, format: .number)
                            .font(.system(compact ? .title3 : .title2, design: .rounded, weight: .heavy))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                        Text(row.entry.tickets == 1 ? "ticket" : "tickets")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(finish.highlight)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.4), radius: 2, y: 1)
                    .padding(.horizontal, 3)
                    .padding(.top, compact ? 12 : (row.rank == 1 ? 22 : 15))
                }
            }
            .frame(height: compact ? 57 : (row.rank == 1 ? 94 : row.rank == 2 ? 80 : 66))
        }
        .dynamicTypeSize(...DynamicTypeSize.large)
        .padding(.vertical, compact ? 1 : 4)
        .frame(maxWidth: .infinity)
        .contentShape(.rect)
        .offset(y: visible ? 0 : 36)
        .opacity(visible ? 1 : 0)
        .animation(reduceMotion ? nil : .spring(duration: 0.54, bounce: 0.23).delay(delay), value: raised)
        .onAppear { raised = true }
    }
}

private struct RankMedal: View {
    let rank: Int
    let finish: MedalFinish
    let shine: Bool

    var body: some View {
        let size: CGFloat = rank == 1 ? 50 : 38
        ZStack {
            Circle().fill(finish.shade).offset(y: 2)
            Circle().fill(finish.rim)
                .strokeBorder(finish.highlight.opacity(0.9), lineWidth: 0.8)
            Circle().fill(LinearGradient(colors: [finish.metal, finish.highlight, finish.metal],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
                .strokeBorder(finish.shade.opacity(0.58), lineWidth: 1)
                .padding(4)
            Text(rank, format: .number)
                .font(.system(size: size * 0.62, weight: .black, design: .rounded))
                .foregroundStyle(finish.shade)
                .shadow(color: .white.opacity(0.58), radius: 0, y: 1)
            LinearGradient(colors: [.clear, .white.opacity(0.58), .clear],
                           startPoint: .leading, endPoint: .trailing)
                .frame(width: size * 0.5, height: size)
                .rotationEffect(.degrees(24))
                .offset(x: shine ? size : -size)
                .animation(.easeInOut(duration: 0.56).delay(0.38 + Double(rank) * 0.08), value: shine)
                .mask(Circle().frame(width: size, height: size))
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.24), radius: 4, y: 3)
        .shadow(color: finish.metal.opacity(rank == 1 ? 0.29 : 0.16), radius: 14)
        .overlay(alignment: .topTrailing) {
            Image(systemName: "sparkle")
                .font(.system(size: 13)).foregroundStyle(.white)
                .shadow(color: finish.highlight.opacity(0.5), radius: 3)
                .offset(x: 1, y: -1)
        }
        .overlay(alignment: .top) {
            if rank == 1 {
                Image(systemName: "crown.fill")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(finish.rim)
                    .shadow(color: finish.metal.opacity(0.28), radius: 5)
                    .offset(y: -17)
            }
        }
        .padding(.top, rank == 1 ? 16 : 0)
    }
}

/// Complete the lower ellipse so the podium can hover over the sheet.
private struct PodiumPlinth: View {
    let finish: MedalFinish

    var body: some View {
        // Reflect the metal at the lip and sides. The front stays dark
        // behind the number, regardless of which medal is above it.
        let glass = LeaderboardPalette.midnight.mix(with: finish.metal, by: 0.10)
        let edge = glass.mix(with: finish.metal, by: 0.36)
        ZStack(alignment: .top) {
            PodiumDrum()
                .fill(LinearGradient(colors: [edge, glass, glass, edge],
                                     startPoint: .leading, endPoint: .trailing))
                .overlay {
                    PodiumDrum().fill(LinearGradient(stops: [
                        .init(color: finish.tint.opacity(0.38), location: 0),
                        .init(color: finish.metal.opacity(0.08), location: 0.38),
                        .init(color: glass.opacity(0.36), location: 0.86),
                        .init(color: finish.metal.opacity(0.16), location: 1)
                    ], startPoint: .top, endPoint: .bottom))
                }
                .overlay { PodiumDrum().stroke(finish.rim.opacity(0.65), lineWidth: 0.85) }
                .padding(.top, 7)
            Ellipse()
                .fill(LinearGradient(colors: [finish.tint, edge, finish.metal],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay { Ellipse().strokeBorder(finish.highlight.opacity(0.78), lineWidth: 1) }
                .frame(height: 14)
                .shadow(color: finish.metal.opacity(0.24), radius: 5)
        }
        .shadow(color: .black.opacity(0.34), radius: 7, y: 5)
    }
}

private struct PodiumDrum: Shape {
    func path(in rect: CGRect) -> Path {
        let edge = rect.maxY - 7
        var path = Path()
        path.move(to: rect.origin)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: edge))
        path.addCurve(to: CGPoint(x: rect.minX, y: edge),
                      control1: CGPoint(x: rect.maxX, y: edge + 9.33),
                      control2: CGPoint(x: rect.minX, y: edge + 9.33))
        path.closeSubpath()
        return path
    }
}

/// Each report has its own full-sheet backdrop. Fade it only when crossing
/// between the report and the regular panel (Discover or the street map).
struct DiscoverSheetBackdrop: View {
    let destination: PanelModel.DiscoverDestination?
    let opacity: CGFloat

    var body: some View {
        PanelBackdrop()
            .overlay {
                if let destination, opacity > 0 {
                    Group {
                        switch destination {
                        case .leaderboard: DiscoverSky()
                        case .facts: NerdsBackdrop()
                        }
                    }
                    .opacity(opacity)
                    .transition(.opacity)
                }
            }
    }
}

/// Anchor the broad washes and pinpoints to the top of the sheet so they
/// stay behind the podium as the panel grows to reveal the snapshot.
private struct DiscoverSky: View {
    var body: some View {
        ZStack(alignment: .top) {
            LeaderboardPalette.midnight
            Canvas { context, size in
                let bounds = Path(CGRect(origin: .zero, size: size))
                context.fill(bounds, with: .linearGradient(
                    Gradient(colors: [LeaderboardPalette.slate, LeaderboardPalette.midnight]),
                    startPoint: .zero, endPoint: CGPoint(x: 0, y: 600)))
                context.fill(bounds, with: .radialGradient(
                    Gradient(colors: [LeaderboardPalette.mist.opacity(0.57), .clear]),
                    center: CGPoint(x: 0, y: 12), startRadius: 0, endRadius: 455))
                context.fill(bounds, with: .radialGradient(
                    Gradient(colors: [LeaderboardPalette.dusk.opacity(0.46), .clear]),
                    center: CGPoint(x: size.width, y: 156), startRadius: 0, endRadius: 385))

                for i in 0..<40 {
                    let x = size.width * CGFloat((i * 173) % 307) / 307
                    let y = 131 + CGFloat((i * i * 67 + i * 37 + 13) % 211)
                    let radius: CGFloat = i.isMultiple(of: 7) ? 1 : 0.65
                    let rect = CGRect(x: x, y: y, width: radius * 2, height: radius * 2)
                    let opacity = i.isMultiple(of: 5) ? 0.46 : 0.20
                    context.fill(Path(ellipseIn: rect), with: .color(.white.opacity(opacity)))
                }
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

/// Each piece launches slightly later and at its own angle. A single animated
/// value drives the whole burst and stops drawing once the paper has faded.
@Animatable
private struct MedalBurst: View {
    var progress: CGFloat

    var body: some View {
        let time = progress
        Canvas { context, size in
            guard time > 0, time < 1 else { return }
            let colors = [LeaderboardPalette.gold.tint, Color.white, LeaderboardPalette.gold.highlight]
            for i in 0..<20 {
                let t = (time - CGFloat(i % 5) * 0.028) / 0.86
                guard t > 0, t < 1 else { continue }
                let sign: CGFloat = i.isMultiple(of: 2) ? 1 : -1
                let travel = CGFloat(45 + (i * 73) % 159)
                let speed = CGFloat(247 + (i * 29) % 143)
                let x = size.width / 2 + sign * (15 + travel * t)
                let y = size.height * 0.56 - speed * t + 286 * t * t
                var piece = context
                piece.translateBy(x: x, y: y)
                piece.rotate(by: .degrees(Double(i) * 43 + Double(t) * 350))
                piece.opacity = min(0.70, Double(t * 10), Double((1 - t) * 3))
                let paper = CGRect(x: -1.4, y: -3, width: 2.8, height: 4 + CGFloat(i % 5))
                piece.fill(Path(roundedRect: paper, cornerRadius: 1), with: .color(colors[i % colors.count]))
            }
        }
    }
}
