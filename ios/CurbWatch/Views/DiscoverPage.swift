import SwiftUI

struct DiscoverPage: View {
    let panel: PanelModel
    let obstruction: PanelObstruction

    var body: some View {
        PanelPage(obstruction: obstruction) {
            PanelTitle(symbol: "sparkles", caption: "Around the city", title: "Discover") { }
        } content: {
            VStack(alignment: .leading, spacing: 20) {
                Button { panel.showLeaderboard(true) } label: {
                    LeaderboardPoster()
                }
                .buttonStyle(PosterPress())
                .accessibilityHint("Compare the three most and least ticketed streets.")
                VStack(alignment: .leading, spacing: 10) {
                    Label("About the rankings", systemImage: "chart.bar.xaxis")
                        .font(.headline)
                    Text("Compare seven reported days in each city. Dates vary by city. Tap a street to see its blocks on the map and check ticket activity for your planned stay.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 6)
                .visualEffect { content, proxy in
                    let room = proxy.bounds(of: .scrollView)?.maxY ?? .infinity
                    return content.opacity(min(1, max(0, (room - 44) / 44)))
                }
            }
        }
    }
}

private struct PosterPress: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
            .opacity(configuration.isPressed ? 0.87 : 1)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}

private struct LeaderboardPoster: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                Label("Weekly", systemImage: "calendar")
                    .font(.caption.bold()).padding(.horizontal, 11).padding(.vertical, 7)
                    .background(.black.opacity(0.24), in: .capsule)
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.body.bold())
                    .frame(width: 36, height: 36)
                    .glassEffect(.regular.tint(.white.opacity(0.12)), in: .circle)
            }
            Spacer(minLength: 64)
            Text("Leaderboards")
                .font(.system(.title, design: .rounded, weight: .bold))
                .minimumScaleFactor(0.8)
            Text("Find the most and least ticketed streets.")
                .font(.subheadline.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.leading)
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 226, alignment: .leading)
        .foregroundStyle(.white)
        .background(alignment: .top) {
            ZStack(alignment: .top) {
                LinearGradient(colors: [Color(red: 0.34, green: 0.23, blue: 0.86),
                                        Color(red: 0.64, green: 0.36, blue: 0.96),
                                        Color(red: 0.99, green: 0.64, blue: 0.45)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                CityNight().frame(height: 150)
                Image(systemName: "trophy.fill")
                    .font(.system(size: 68, weight: .bold))
                    .foregroundStyle(LinearGradient(colors: [.white, .yellow, .orange],
                                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                    .shadow(color: .orange.opacity(0.6), radius: 15)
                    .shadow(color: .indigo, radius: 3, y: 5)
                    .rotationEffect(.degrees(revealed ? -7 : -18))
                    .scaleEffect(revealed ? 1 : 0.78)
                    .padding(.top, 36)
                LinearGradient(stops: [.init(color: .clear, location: 0.36),
                                       .init(color: Color(red: 0.12, green: 0.09, blue: 0.35), location: 0.7)],
                               startPoint: .top, endPoint: .bottom)
            }
        }
        .clipShape(.rect(cornerRadius: 26))
        .onAppear {
            withAnimation(reduceMotion ? nil : .spring(duration: 0.6, bounce: 0.35)) { revealed = true }
        }
    }
}

/// A small illustration, independent of the ticket counts.
private struct CityNight: View {
    var body: some View {
        Canvas { context, size in
            let heights: [CGFloat] = [70, 52, 90, 61, 47, 61, 39, 45, 53, 34, 71, 56, 99, 82, 54, 77]
            let w = size.width / CGFloat(heights.count)
            for (i, h) in heights.enumerated() {
                let x = CGFloat(i) * w
                let y = size.height - h
                let ink = Color.indigo.opacity(i.isMultiple(of: 2) ? 0.88 : 0.62)
                context.fill(Path(CGRect(x: x, y: y, width: w + 1, height: h)), with: .color(ink))
                if h > 85 {
                    context.fill(Path(CGRect(x: x + 4, y: y - 5, width: w - 8, height: 5)), with: .color(ink))
                    context.fill(Path(CGRect(x: x + w / 2, y: y - 17, width: 1, height: 12)), with: .color(ink))
                }
                for j in 0..<Int(h / 9) where (i + j) % 3 != 0 {
                    let box = CGRect(x: x + 4, y: y + 6 + CGFloat(j * 9), width: w * 0.35, height: 3)
                    context.fill(Path(box), with: .color(.yellow.opacity(0.64)))
                }
            }
            for i in 0..<25 {
                let x = size.width * CGFloat((i * 37) % 97) / 100
                let y = CGFloat((i * 29) % 61) + 8
                var star = context
                star.translateBy(x: x, y: y)
                star.rotate(by: .degrees(Double(i * 47)))
                let fill: Color = [.mint, .white, .yellow, .pink][i % 4]
                star.fill(Path(roundedRect: CGRect(x: 0, y: 0, width: 2.5, height: i.isMultiple(of: 2) ? 7 : 3),
                               cornerRadius: 1), with: .color(fill.opacity(0.8)))
            }
        }
        .accessibilityHidden(true)
    }
}

struct StreetLeaderboardPage: View {
    let maps: OfflineMaps
    let panel: PanelModel
    let obstruction: PanelObstruction
    @State private var refresh = 0

    var body: some View {
        let board = panel.discovery
        PanelPage(obstruction: obstruction, headerVerticalInset: PanelMetrics.inset) {
            VehicleSubpageHeader(title: Text("Leaderboards"),
                                 subtitle: board.usingSnapshot ? Text("Weekly snapshot") : Text("Weekly ticket counts"),
                                 onBack: { panel.goBack() }) {
                if board.loading {
                    ProgressView().frame(width: 44, height: 44)
                } else {
                    CircleIconButton(symbol: "arrow.clockwise", label: "Refresh rankings") { refresh += 1 }
                }
            }
        } content: {
            VStack(alignment: .leading, spacing: 14) {
                if board.cities.isEmpty {
                    BoardMessage(loading: board.loading, failed: board.failed) { refresh += 1 }
                } else {
                    if board.failed && !board.usingSnapshot {
                        Text("Refresh failed. Showing the last available rankings.").font(.footnote)
                    }
                    BoardResults(maps: maps, board: board, panel: panel)
                }
            }
        }
        .task(id: refresh) {
            guard panel.rankedStreet == nil else { return }
            await board.load(force: refresh > 0)
        }
    }
}

private struct BoardMessage: View {
    let loading: Bool
    let failed: Bool
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: failed ? "wifi.exclamationmark" : "trophy.fill")
                .font(.largeTitle).foregroundStyle(.orange.gradient)
            if loading {
                Text("Loading street rankings…").font(.headline)
            } else {
                Text(failed ? "Rankings unavailable" : "No published week yet").font(.headline)
                Text(failed ? "Couldn’t reach the weekly street rankings. Try again later." :
                     "Results appear when the city publishes a week of street data.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button("Try again", action: retry).buttonStyle(.glass)
            }
        }
        .multilineTextAlignment(.center)
        .padding(18).frame(maxWidth: .infinity, minHeight: 190)
        .background(Color.panelCard, in: .rect(cornerRadius: 24))
    }
}

private struct BoardResults: View {
    let maps: OfflineMaps
    @Bindable var board: StreetLeaderboard
    let panel: PanelModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var opening: String?
    @State private var mapError = false

    var body: some View {
        let selected = board.cities.first { $0.code == board.cityCode }
        let scope = selected.map { [$0] } ?? board.cities
        let rows = StreetStanding.leaders(in: scope, order: board.order)
        VStack(alignment: .leading, spacing: 14) {
            Menu {
                Picker("City", selection: $board.cityCode) {
                    Text("All cities").tag(String?.none)
                    ForEach(board.cities) { city in
                        Text(verbatim: city.name).tag(Optional(city.code))
                    }
                }
            } label: {
                HStack {
                    Image(systemName: "building.2.fill").foregroundStyle(.indigo)
                    Text(verbatim: selected?.name ?? String(localized: "All cities"))
                        .font(.subheadline.bold())
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down").font(.caption.bold())
                }
                .padding(.horizontal, 5).frame(minHeight: 32)
            }
            .buttonStyle(.glass)
            Picker("Ticket count", selection: $board.order) {
                Text("Most ticketed").tag(TicketOrder.most)
                Text("Least ticketed").tag(TicketOrder.fewest)
            }
            .pickerStyle(.segmented)
            if rows.isEmpty {
                BoardMessage(loading: board.loading, failed: board.failed) {
                    Task { await board.load(force: true) }
                }
            } else {
                ForEach(rows) { row in
                    Button { opening = row.id } label: {
                        StandingCard(row: row, order: board.order, busy: opening == row.id)
                    }
                    .buttonStyle(PosterPress())
                    .accessibilityHint("Show the street and its blocks on the map")
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 10)))
                }
                if mapError {
                    Label("Street map unavailable. Try again later.", systemImage: "map")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                RankingNote(cities: scope, usingSnapshot: board.usingSnapshot)
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.31), value: board.order)
        .animation(reduceMotion ? nil : .smooth(duration: 0.31), value: board.cityCode)
        .sensoryFeedback(.selection, trigger: board.order)
        .onChange(of: board.order) { resetSelection() }
        .onChange(of: board.cityCode) { resetSelection() }
        .task(id: opening) {
            guard let opening, let row = rows.first(where: { $0.id == opening }) else { return }
            await open(row)
        }
    }

    private func resetSelection() {
        opening = nil
        mapError = false
    }

    private func open(_ row: StreetStanding) async {
        mapError = false
        let match = StreetIndex.Match(code: row.city.code, city: row.city.name, name: row.entry.street)
        do {
            guard let index = maps.index else { throw CityRiskMap.LoadError.missing }
            try await maps.prepare(code: match.code, street: match.name)
            try Task.checkCancellation()
            let preview = try await Task.detached(priority: .userInitiated) {
                try StreetPreview(index: index, match: match)
            }.value
            guard let preview else { throw CityRiskMap.LoadError.missing }
            guard !Task.isCancelled, opening == row.id else { return }
            opening = nil
            panel.showRankedStreet(preview)
        } catch {
            guard !Task.isCancelled else { return }
            opening = nil
            mapError = true
        }
    }
}

private struct StandingCard: View {
    let row: StreetStanding
    let order: TicketOrder
    let busy: Bool

    private var ink: Color {
        order == .most ? Color(red: 0.49, green: 0.08, blue: 0.24) : Color(red: 0.01, green: 0.28, blue: 0.28)
    }

    private var colors: [Color] {
        order == .most ? [Color(red: 1, green: 0.85, blue: 0.68), Color(red: 1, green: 0.62, blue: 0.65)] :
            [Color(red: 0.77, green: 0.99, blue: 0.82), Color(red: 0.39, green: 0.87, blue: 0.87)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Text("#\(row.rank)")
                    .font(.system(.subheadline, design: .rounded, weight: .heavy))
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .foregroundStyle(.white)
                    .background(ink, in: .capsule)
                if row.tieCount > 1 {
                    Text("\(row.tieCount.formatted()) tied")
                        .font(.caption.weight(.semibold))
                }
                Spacer(minLength: 0)
                if busy { ProgressView().tint(ink) }
                else { Image(systemName: "map.fill").font(.subheadline) }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: row.entry.street)
                    .font(.system(.title3, design: .rounded, weight: .heavy))
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: row.city.name)
                    .font(.subheadline.weight(.medium))
            }
            Divider().overlay(ink.opacity(0.18))
            ViewThatFits(in: .horizontal) {
                HStack { count; Spacer(minLength: 6); period }
                VStack(alignment: .leading) { count; period }
            }
        }
        .foregroundStyle(ink)
        .multilineTextAlignment(.leading)
        .padding(15)
        .background {
            ZStack(alignment: .topTrailing) {
                LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "ticket.fill")
                    .font(.system(size: 100)).rotationEffect(.degrees(-24))
                    .foregroundStyle(.white.opacity(0.20))
                    .offset(x: 22, y: -8)
            }
            .clipShape(.rect(cornerRadius: 22))
        }
        .contentShape(.rect(cornerRadius: 22))
        .accessibilityElement(children: .combine)
    }

    private var count: some View {
        Text("^[\(row.entry.tickets) ticket](inflect: true)")
            .font(.system(.headline, design: .rounded, weight: .bold))
            .monospacedDigit()
            .contentTransition(.numericText())
            .fixedSize(horizontal: true, vertical: false)
    }

    private var period: some View {
        Text(verbatim: row.city.period ?? "")
            .font(.caption.weight(.semibold))
            .fixedSize(horizontal: true, vertical: false)
    }
}

private struct RankingNote: View {
    let cities: [CityStreetWeek]
    let usingSnapshot: Bool

    var body: some View {
        let pending = cities.filter { $0.most.isEmpty }.map(\.name)
        VStack(alignment: .leading, spacing: 8) {
            if !pending.isEmpty {
                Text("Awaiting data from \(pending.formatted(.list(type: .and))).")
                    .fontWeight(.semibold)
            }
            if usingSnapshot {
                Text("These weeks came with the app. Refresh to check for newer rankings.")
                    .fontWeight(.semibold)
            }
            Text("Each city covers seven days. Counts include all matched blocks on the street. Equal counts share a rank.")
            Text("Zero means no tickets were recorded on a previously ticketed street that week. Parking volume and restrictions vary. Always check posted signs.")
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}
