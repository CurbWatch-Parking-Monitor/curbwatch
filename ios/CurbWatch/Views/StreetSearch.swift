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
                if panel.query.isEmpty, !model.nearby.isEmpty {
                    RowGroup(title: "Near you", items: Array(model.nearby.prefix(5))) { candidate in
                        Button {
                            choose(candidate.block)
                        } label: {
                            BlockRow(block: candidate.block, result: model.risk(for: candidate.block), distance: candidate.distance)
                        }
                        .buttonStyle(RowButtonStyle())
                    }
                }
                if streets.isEmpty {
                    ContentUnavailableView.search(text: panel.query)
                        .padding(.top, 24)
                } else {
                    RowGroup(title: panel.query.isEmpty ? "All streets" : "Streets", items: streets) { street in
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
    }

    private var streets: [StreetEntry] {
        guard let city = model.city else { return [] }
        let trimmed = panel.query.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? city.streets : city.streets.filter { $0.name.localizedStandardContains(trimmed) }
    }

    private func peakLevel(of street: StreetEntry) -> RiskLevel? {
        guard let city = model.city else { return nil }
        return street.blockIDs.compactMap { model.risk(for: city.blocks[$0])?.level }.max()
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
            RowGroup(title: "Chance of a ticket for your stay", items: blocks) { block in
                Button {
                    model.select(block)
                    panel.returnHome()
                } label: {
                    BlockRow(block: block, result: model.risk(for: block), showsStreetName: false)
                }
                .buttonStyle(RowButtonStyle())
            }
        }
    }

    private var blocks: [StreetBlock] {
        guard let city = model.city else { return [] }
        return street.blockIDs.map { city.blocks[$0] }
    }
}
