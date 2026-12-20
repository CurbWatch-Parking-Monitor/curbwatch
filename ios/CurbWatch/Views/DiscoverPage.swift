import SwiftUI

struct DiscoverPage: View {
    let panel: PanelModel
    let obstruction: PanelObstruction
    let cityCode: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        PanelPage(obstruction: obstruction) {
            PanelTitle(symbol: "sparkles", caption: "Your city & friends", title: "Discover") { }
        } content: {
            let gap = PanelMetrics.reportGap
            let layout = typeSize >= .xxLarge
                ? AnyLayout(VStackLayout(spacing: gap))
                : AnyLayout(HStackLayout(spacing: gap))
            VStack(alignment: .leading, spacing: gap) {
                layout {
                    Button { panel.showDiscoverPage(.leaderboard) } label: {
                        DiscoverPoster(destination: .leaderboard)
                    }
                    Button { panel.showDiscoverPage(.facts) } label: {
                        DiscoverPoster(destination: .facts)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .buttonStyle(PosterPress())
                .tourTarget(.discover)

                layout {
                    Button { panel.community = .friends } label: {
                        CommunityCapsule(title: "Friends", fillsWidth: true) { FriendCards() }
                    }
                    .accessibilityHint("Add friends, compare streaks and join challenges.")
                    Button { panel.community = .wrapped } label: {
                        CommunityCapsule(title: "Wrapped", fillsWidth: true) { WrappedReceipt() }
                    }
                    .accessibilityHint("See your parking year in one receipt.")
                }
                .buttonStyle(.plain)

                DiscoverFooter(panel: panel, cityCode: cityCode)
            }
        }
    }
}

struct PosterPress: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
            .opacity(configuration.isPressed ? 0.87 : 1)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}

private extension PanelModel.DiscoverDestination {
    var title: LocalizedStringKey {
        switch self {
        case .leaderboard: "Leaderboards"
        case .facts: "Data for nerds"
        }
    }
}

/// When larger type stacks the posters, place the artwork beside the
/// title so both reports stay within reach of the tour spotlight.
private struct DiscoverPoster: View {
    let destination: PanelModel.DiscoverDestination
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var revealed = false

    private var rankings: Bool { destination == .leaderboard }

    var body: some View {
        let stacked = typeSize >= .xxLarge
        let layout = stacked
            ? AnyLayout(HStackLayout(spacing: 12))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
        layout {
            if !typeSize.isAccessibilitySize {
                Image(systemName: rankings ? "trophy.fill" : "eyeglasses")
                    .font(.system(size: rankings ? 41 : 39, weight: .bold))
                    .foregroundStyle(LinearGradient(
                        colors: rankings ? [LeaderboardPalette.gold.highlight, LeaderboardPalette.gold.metal] :
                            [.white, Color(red: 0.50, green: 0.91, blue: 0.84)],
                        startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay {
                        if rankings {
                            Image(systemName: "star.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(LeaderboardPalette.gold.shade.opacity(0.46))
                                .offset(y: -8)
                        }
                    }
                    .shadow(color: .black.opacity(0.28), radius: 4, y: 4)
                    .rotationEffect(.degrees(revealed ? -9 : -16))
                    .scaleEffect((revealed ? 1 : 0.86) * (stacked ? 0.74 : 1))
                    .frame(width: stacked ? 50 : nil, height: 54)
                    .accessibilityHidden(true)
            }
            if !stacked { Spacer(minLength: 1) }
            VStack(alignment: .leading, spacing: 4) {
                Text(destination.title)
                    .font(.system(.headline, design: .rounded, weight: .bold))
                    .minimumScaleFactor(0.85)
                Text(rankings ? "Streets ranked by ticket count." : "Weekly stats with punchlines.")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.84))
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.trailing, stacked ? 16 : 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .overlay(alignment: .topTrailing) {
            Image(systemName: "arrow.up.right")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white.opacity(0.84))
                .accessibilityHidden(true)
        }
        .multilineTextAlignment(.leading)
        .padding(14)
        .frame(minHeight: stacked ? 100 : PanelMetrics.reportHeight)
        .foregroundStyle(.white)
        .background { ReportSkyline(rankings: rankings) }
        .clipShape(.rect(cornerRadius: 22))
        .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.14), lineWidth: 1) }
        .contentShape(.rect(cornerRadius: 22))
        .accessibilityElement(children: .combine)
        .onAppear {
            withAnimation(reduceMotion ? nil : .spring(duration: 0.55, bounce: 0.25)) { revealed = true }
        }
    }
}

private struct ReportSkyline: View {
    let rankings: Bool

    var body: some View {
        let base = rankings ? Color(red: 0.105, green: 0.145, blue: 0.24)
                            : Color(red: 0.045, green: 0.20, blue: 0.235)
        let glow = rankings ? Color(red: 0.78, green: 0.55, blue: 0.41)
                            : Color(red: 0.22, green: 0.60, blue: 0.62)
        ZStack(alignment: .top) {
            base
            ZStack {
                LinearGradient(colors: [rankings ? LeaderboardPalette.slate : base, glow],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                if rankings {
                    CityNight()
                } else {
                    TicketGraph()
                }
                LinearGradient(colors: [base.opacity(0.60), .clear],
                               startPoint: .leading, endPoint: .trailing)
                LinearGradient(stops: [.init(color: .clear, location: 0.38),
                                       .init(color: base, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .frame(height: 108)
        }
        .accessibilityHidden(true)
    }
}

/// Decorative bars on the facts poster.
private struct TicketGraph: View {
    var body: some View {
        Canvas { context, size in
            let heights: [CGFloat] = [14, 20, 12, 35, 23, 16, 39, 27, 45, 38, 24, 48, 72, 52, 83, 62, 48, 53]
            let step = size.width / CGFloat(heights.count)
            for (i, height) in heights.enumerated() {
                let x = CGFloat(i) * step
                let rect = CGRect(x: x, y: size.height - height, width: step - 4, height: height + 6)
                context.fill(Path(roundedRect: rect, cornerRadius: 5),
                             with: .linearGradient(Gradient(colors: [.mint.opacity(0.55), .cyan.opacity(0.12)]),
                                                   startPoint: rect.origin, endPoint: CGPoint(x: x, y: size.height)))
            }
        }
        .accessibilityHidden(true)
    }
}

/// A small illustration, independent of the ticket counts.
private struct CityNight: View {
    var body: some View {
        Canvas { context, size in
            let heights: [CGFloat] = [54, 49, 52, 40, 55, 39, 47, 55, 40, 66, 52, 86, 61, 57, 43, 63]
            let w = size.width / CGFloat(heights.count)
            for (i, h) in heights.enumerated() {
                let x = CGFloat(i) * w
                let y = size.height - h
                let ink = LeaderboardPalette.midnight.opacity(i.isMultiple(of: 2) ? 0.88 : 0.62)
                context.fill(Path(CGRect(x: x, y: y, width: w + 1, height: h)), with: .color(ink))
                if h > 85 {
                    context.fill(Path(CGRect(x: x + 4, y: y - 5, width: w - 8, height: 5)), with: .color(ink))
                    context.fill(Path(CGRect(x: x + w / 2, y: y - 17, width: 1, height: 12)), with: .color(ink))
                }
                for j in 0..<Int(h / 9) where (i + j) % 3 != 0 {
                    let box = CGRect(x: x + 4, y: y + 6 + CGFloat(j * 9), width: w * 0.35, height: 3)
                    context.fill(Path(box), with: .color(LeaderboardPalette.gold.tint.opacity(0.64)))
                }
            }
            for (x, y) in [(0.41, 0.28), (0.52, 0.17), (0.60, 0.34), (0.79, 0.38), (0.32, 0.12)] {
                let dot = CGRect(x: size.width * x, y: size.height * y, width: 1.6, height: 1.6)
                context.fill(Path(ellipseIn: dot), with: .color(.white.opacity(0.72)))
            }
        }
        .accessibilityHidden(true)
    }
}

struct DiscoverReportPage: View {
    let panel: PanelModel
    let destination: PanelModel.DiscoverDestination
    let obstruction: PanelObstruction
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var scheme
    @State private var refresh = 0

    var body: some View {
        @Bindable var board = panel.discovery
        let report = destination == .leaderboard ? board.rankings : board.facts
        let code = destination == .leaderboard ? $board.cityCode : $board.factsCityCode
        // A bottom tab bar leaves less room for the stage at the middle detent.
        // Use the same header spacing at both heights so the podium stays put.
        let inset: CGFloat = typeSize.isAccessibilitySize ? 8 : (panel.hasBottomTabs ? 14 : 20)
        PanelPage(obstruction: obstruction, headerVerticalInset: inset) {
            HStack(spacing: 10) {
                CircleIconButton(symbol: "chevron.left", label: "Back") { panel.goBack() }
                ReportCityMenu(destination: destination, cities: report.weeks, code: code)
                Spacer(minLength: 0)
                if board.loading {
                    ProgressView().frame(width: 44, height: 44)
                } else {
                    CircleIconButton(symbol: "arrow.clockwise", label: "Refresh weekly data") { refresh += 1 }
                }
            }
        } content: {
            VStack(alignment: .leading, spacing: 14) {
                if report.weeks.isEmpty {
                    BoardMessage(loading: board.loading, failed: board.failed,
                                 needsCategories: destination == .facts) { refresh += 1 }
                } else {
                    ReportResults(panel: panel, destination: destination, report: report, code: code.wrappedValue)
                }
            }
        }
        // Only the podium has a permanent night sky.
        .environment(\.colorScheme, destination == .leaderboard ? .dark : scheme)
        .task(id: refresh) {
            guard panel.rankedStreet == nil, panel.selectedFact == nil else { return }
            await board.load(force: refresh > 0)
        }
    }
}

/// Keep the city control in reach when the breakdown scrolls.
private struct ReportCityMenu: View {
    let destination: PanelModel.DiscoverDestination
    let cities: [CityStreetWeek]
    @Binding var code: String?

    var body: some View {
        let city = cities.first { $0.code == code }
        Menu {
            Picker("City", selection: $code) {
                Text("All cities").tag(String?.none)
                ForEach(cities) { city in
                    Text(verbatim: city.name).tag(Optional(city.code))
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(destination.title)
                    .font(destination == .facts ? .system(.title3, design: .rounded, weight: .bold) : .title3.bold())
                    .foregroundStyle(.primary)
                HStack(spacing: 5) {
                    Text(verbatim: city?.name ?? String(localized: "All cities"))
                    Image(systemName: "chevron.down").font(.caption2.bold())
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(destination == .facts ? Color.primary.opacity(0.72) : Color.white.opacity(0.82))
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .frame(minHeight: 44, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(cities.isEmpty)
        .accessibilityHint("Choose a city")
    }
}

private struct BoardMessage: View {
    let loading: Bool
    let failed: Bool
    var needsCategories = false
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: failed ? "wifi.exclamationmark" : (needsCategories ? "eyeglasses" : "trophy.fill"))
                .font(.largeTitle).foregroundStyle(.orange.gradient)
            if loading {
                Text("Loading weekly data…").font(.headline)
            } else {
                Text(failed ? "Weekly data unavailable" :
                     (needsCategories ? "No weekly breakdown yet" : "No published week yet")).font(.headline)
                Text(failed ? "Couldn’t reach the weekly data. Try again later." :
                     (needsCategories ? "There’s no weekly breakdown by violation for this city yet." :
                      "Results appear when the city publishes a week of street data."))
                    .font(.subheadline).foregroundStyle(.secondary)
                Button("Try again", action: retry).buttonStyle(.glass)
            }
        }
        .multilineTextAlignment(.center)
        .padding(18).frame(maxWidth: .infinity, minHeight: 190)
        .background(.black.opacity(0.20), in: .rect(cornerRadius: 24))
    }
}

/// Both reports use the same weekly feed and street navigation, but each has
/// its own city selection. Only the leaderboard reads the ranking order.
private struct ReportResults: View {
    let panel: PanelModel
    let destination: PanelModel.DiscoverDestination
    let report: WeeklyReport
    let code: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let board = panel.discovery
        let cities = report.weeks.filter { code == nil || $0.code == code }
        VStack(alignment: .leading, spacing: 14) {
            switch destination {
            case .leaderboard:
                ReportStreetLink(panel: panel) { opening, select in
                    LeaderboardResults(board: board, cities: cities, opening: opening, select: select)
                }
            case .facts:
                WeeklyFacts(items: WeeklySpotlight.highlights(for: cities),
                            filteredByCity: code != nil, select: panel.openFact)
            }
            ReportNote(destination: destination, cities: cities, savedCodes: report.savedCodes, failed: board.failed)
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.31), value: code)
    }
}

/// Share map preparation, cancellation and retry feedback between the podium
/// and a single fact. Reading the list of jokes never downloads street tiles.
struct ReportStreetLink<Content: View>: View {
    @Environment(OfflineMaps.self) private var maps
    let panel: PanelModel
    @ViewBuilder let content: (String?, @escaping (StreetIndex.Match) -> Void) -> Content
    @State private var opening: StreetIndex.Match?
    @State private var mapError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            content(opening?.id) { opening = $0 }
            if mapError {
                Label("Street map unavailable. Try again later.", systemImage: "map")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .onChange(of: panel.discovery.cityCode) { resetSelection() }
        .onChange(of: panel.discovery.order) { resetSelection() }
        .task(id: opening?.id) {
            if let opening { await open(opening) }
        }
    }

    private func resetSelection() {
        opening = nil
        mapError = false
    }

    private func open(_ match: StreetIndex.Match) async {
        mapError = false
        do {
            let preview = try await StreetPreview.load(match, maps: maps)
            guard !Task.isCancelled, opening?.id == match.id else { return }
            opening = nil
            panel.showRankedStreet(preview)
        } catch {
            guard !Task.isCancelled else { return }
            opening = nil
            mapError = true
        }
    }
}

extension StreetStanding {
    /// A board can compare several cities, each publishing at its own pace.
    /// Only group the dates when the displayed streets cover the very same week.
    static func sharedPeriod(_ rows: [Self]) -> String? {
        CityStreetWeek.sharedPeriod(rows.map(\.city))
    }
}

private struct LeaderboardResults: View {
    @Bindable var board: StreetLeaderboard
    let cities: [CityStreetWeek]
    let opening: String?
    let select: (StreetIndex.Match) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let rows = StreetStanding.leaders(in: cities, order: board.order)
        VStack(alignment: .leading, spacing: 8) {
            Picker("Ticket count", selection: $board.order) {
                Text("Most ticketed").tag(TicketOrder.most)
                Text("Least ticketed").tag(TicketOrder.fewest)
            }
            .pickerStyle(.segmented)
            // Keep white labels readable through the system's translucent selection.
            .background(LeaderboardPalette.midnight.opacity(0.68), in: .capsule)
            if rows.isEmpty {
                BoardMessage(loading: board.loading, failed: board.failed) {
                    Task { await board.load(force: true) }
                }
            } else {
                StreetPodium(rows: rows, opening: opening, select: open)
                    .id(rows.map(\.id) + [board.order.rawValue])
                    .transition(.opacity)
                WeeklySnapshot(rows: rows, opening: opening, select: open)
                    .padding(.top, 12)
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.31), value: board.order)
        .sensoryFeedback(.selection, trigger: board.order)
    }

    private func open(_ row: StreetStanding) {
        select(StreetIndex.Match(code: row.city.code, city: row.city.name, name: row.entry.street))
    }
}

private struct ReportNote: View {
    let destination: PanelModel.DiscoverDestination
    let cities: [CityStreetWeek]
    let savedCodes: Set<String>
    let failed: Bool

    var body: some View {
        let saved = cities.filter { savedCodes.contains($0.code) }.map(\.name)
        VStack(alignment: .leading, spacing: 10) {
            if failed {
                Label("Refresh failed. Showing the last available data.", systemImage: "clock.arrow.circlepath")
            } else if !saved.isEmpty {
                if saved.count == cities.count {
                    Label(destination == .leaderboard ? "Saved snapshot. Refresh to check for newer rankings." :
                          "Saved weekly breakdowns. Refresh to check for newer data.", systemImage: "clock.arrow.circlepath")
                } else {
                    Label("Using saved weeks for \(saved.formatted(.list(type: .and))).",
                          systemImage: "clock.arrow.circlepath")
                }
            }
            if destination == .leaderboard {
                DisclosureGroup("How rankings work") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Each city covers seven days. Counts include all matched blocks on the street. Equal counts share a rank.")
                        Text("Zero means no tickets were recorded on a previously ticketed street that week. Parking volume and restrictions vary. Always check posted signs.")
                    }
                    .padding(.top, 6)
                }
                .fontWeight(.medium)
                .tint(.white)
            }
        }
        .font(.footnote)
        .foregroundStyle(destination == .leaderboard ? Color.white.opacity(0.82) : Color.primary.opacity(0.72))
        .fixedSize(horizontal: false, vertical: true)
    }
}
