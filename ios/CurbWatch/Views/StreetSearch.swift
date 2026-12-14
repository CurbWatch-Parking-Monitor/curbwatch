import SwiftUI

/// Search every covered street, or pick from blocks near you, inside the panel.
struct StreetSearchPage: View {
    let model: RiskModel
    @Bindable var panel: PanelModel
    let obstruction: PanelObstruction
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        PanelPage(obstruction: obstruction) {
            HStack(spacing: 8) {
                SearchField(text: $panel.query, isFocused: $isSearchFocused) {
                    if streets.count == 1, let only = streets.first { panel.open(only) }
                }
                CircleIconButton(symbol: "xmark", label: "Close") { panel.returnHome() }
                    .padding(.trailing, -4)
            }
        } content: {
            VStack(alignment: .leading, spacing: 22) {
                if panel.query.isEmpty {
                    if !panel.showsCityFirst { nearby }
                    if let insights = model.insights, let clock = model.clock {
                        CityInsightsSections(
                            insights: insights, clock: clock, now: model.now,
                            weekFirst: panel.showsCityFirst, pickedSlot: $panel.insightSlot
                        ) { street in
                            isSearchFocused = false
                            panel.open(street)
                        }
                    }
                    if panel.showsCityFirst { nearby }
                }
                if model.truncated { Text("Showing the nearest 250 blocks.").font(.footnote) }
                if streets.isEmpty {
                    ContentUnavailableView.search(text: panel.query)
                        .padding(.top, 24)
                } else {
                    RowGroup(title: model.online ? "Nearby streets" : "Streets", items: streets) { street in
                        Button {
                            isSearchFocused = false
                            panel.open(street)
                        } label: {
                            StreetRow(street: street, peak: peakLevel(of: street))
                        }
                        .buttonStyle(RowButtonStyle())
                    }
                }
            }
        }
        // Typing needs the room: tapping the field takes the panel to full height,
        // and pulling the panel back down puts the keyboard away.
        .onChange(of: isSearchFocused) { _, focused in
            if focused { panel.size = .full }
        }
        .onChange(of: panel.size) { _, size in
            if size != .full { isSearchFocused = false }
        }
        // The insights, and their picked hour, are only for browsing without a query.
        .onChange(of: panel.query.isEmpty) { _, isEmpty in
            if !isEmpty { panel.insightSlot = nil }
        }
    }

    @ViewBuilder
    private var nearby: some View {
        if !model.nearby.isEmpty {
            RowGroup(title: "Near you", items: Array(model.nearby.prefix(5))) { candidate in
                Button {
                    choose(candidate.block)
                } label: {
                    BlockRow(block: candidate.block, result: model.risk(for: candidate.block), distance: candidate.distance)
                }
                .buttonStyle(RowButtonStyle())
            }
        }
    }

    private var streets: [StreetEntry] {
        guard let city = model.city else { return [] }
        let trimmed = panel.query.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? city.streets : city.streets.filter { $0.name.localizedStandardContains(trimmed) }
    }

    private func peakLevel(of street: StreetEntry) -> RiskLevel? {
        guard let city = model.city else { return nil }
        return street.blockIDs.compactMap { city.blocks.indices.contains($0) ? model.risk(for: city.blocks[$0])?.level : nil }.max()
    }

    private func choose(_ block: StreetBlock) {
        model.select(block)
        panel.returnHome()
    }
}

/// Every block of one street, with its risk for your stay.
struct StreetBlocksPage: View {
    let model: RiskModel
    let panel: PanelModel
    let street: StreetEntry
    let obstruction: PanelObstruction

    var body: some View {
        PanelPage(obstruction: obstruction) {
            HStack(spacing: 6) {
                CircleIconButton(symbol: "chevron.left", label: "Back") { panel.goBack() }
                    .padding(.leading, -4)
                VStack(alignment: .leading, spacing: 1) {
                    Text(street.name)
                        .font(.title3.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text("^[\(street.blockIDs.count) block](inflect: true)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                CircleIconButton(symbol: "xmark", label: "Close") { panel.returnHome() }
                    .padding(.trailing, -4)
            }
        } content: {
            RowGroup(title: title, items: blocks) { block in
                Button {
                    model.select(block)
                    panel.returnHome()
                } label: {
                    BlockRow(block: block, result: result(for: block), showsStreetName: false)
                }
                .buttonStyle(RowButtonStyle())
            }
        }
    }

    private var blocks: [StreetBlock] {
        guard let city = model.city else { return [] }
        return street.blockIDs.compactMap { city.blocks.indices.contains($0) ? city.blocks[$0] : nil }
    }

    /// Opened from an hour picked in search's week grid, the street shows that
    /// hour, matching the busiest-streets list; otherwise your stay.
    private var pickedWindow: HourWindow? {
        panel.insightSlot.map { HourWindow(weekday: $0 / 24, startHour: $0 % 24, hourCount: 1) }
    }

    private var title: LocalizedStringKey {
        guard let window = pickedWindow, let clock = model.clock else { return "Ticket activity during similar stays" }
        return "Ticket activity, \(clock.shortWeekday(window.weekday)) \(clock.hourText(window.startHour))"
    }

    private func result(for block: StreetBlock) -> RiskResult? {
        guard let window = pickedWindow, let city = model.city else { return model.risk(for: block) }
        return city.activity(for: block, in: window)
    }
}
