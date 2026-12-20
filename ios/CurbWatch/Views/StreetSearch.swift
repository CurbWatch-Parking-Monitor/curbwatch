import MapKit
import SwiftUI

/// Search every covered street, or pick from blocks near you, inside the panel.
struct StreetSearchPage: View {
    let model: RiskModel
    @Bindable var panel: PanelModel
    let obstruction: PanelObstruction
    @FocusState private var isSearchFocused: Bool
    @State private var matches: [StreetIndex.Match] = []
    @State private var addresses: [SearchAddress] = []
    @State private var loading = false
    @State private var selectionTask: Task<Void, Never>?
    @State private var streetError = false
    @State private var addressError = false

    private var query: String { panel.query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var origin: CLLocationCoordinate2D? { model.location.location?.coordinate ?? model.focusedBlock?.center }

    var body: some View {
        PanelPage(obstruction: obstruction, headerVerticalInset: PanelMetrics.inset) {
            HStack(spacing: 8) {
                SearchField(text: $panel.query, isFocused: $isSearchFocused) {
                    isSearchFocused = false
                    if !loading, matches.count + addresses.count != 1 { reportSearch() }
                    if !loading, addresses.count == 1 && matches.isEmpty, let only = addresses.first { choose(only) }
                    else if !loading, matches.count == 1 && addresses.isEmpty, let only = matches.first { open(only) }
                }
                CircleIconButton(symbol: "xmark", label: "Close") { panel.returnHome() }
            }
        } content: {
            VStack(alignment: .leading, spacing: 22) {
                if query.isEmpty {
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
                    if let city = model.city, !city.streets.isEmpty {
                        RowGroup(title: model.online ? "Nearby streets" : "Streets", items: city.streets) { street in
                            Button {
                                isSearchFocused = false
                                panel.open(street)
                            } label: {
                                StreetRow(street: street, peak: peakLevel(of: street))
                            }
                            .buttonStyle(RowButtonStyle())
                        }
                    }
                } else {
                    results
                }
            }
        }
        .task(id: query) { await search(query) }
        .onChange(of: query) { cancelSelection() }
        .onDisappear { cancelSelection() }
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
        if !model.localCandidates.isEmpty {
            RowGroup(title: "Near you", items: Array(model.localCandidates.prefix(5))) { candidate in
                Button {
                    choose(candidate.block)
                } label: {
                    BlockRow(block: candidate.block, result: nearbyRisk(candidate.block), distance: candidate.distance)
                }
                .buttonStyle(RowButtonStyle())
            }
        }
    }

    @ViewBuilder private var results: some View {
        let local = nearbyMatches
        if !local.isEmpty {
            RowGroup(title: "Nearest blocks", items: local) { candidate in
                Button { choose(candidate.block) } label: {
                    BlockRow(block: candidate.block, result: nearbyRisk(candidate.block), distance: candidate.distance)
                }
                .buttonStyle(RowButtonStyle())
            }
        }
        if !matches.isEmpty {
            RowGroup(title: "Covered streets", items: matches) { match in
                Button { open(match) } label: {
                    searchRow(title: match.name, detail: match.city, symbol: "road.lanes")
                }
                .buttonStyle(RowButtonStyle())
            }
        }
        if !addresses.isEmpty {
            RowGroup(title: "Addresses · Apple Maps", items: addresses) { address in
                Button { choose(address) } label: {
                    searchRow(title: address.title, detail: address.detail, symbol: "mappin.circle.fill")
                }
                .buttonStyle(RowButtonStyle())
            }
        }
        if loading || selectionTask != nil { ProgressView().frame(maxWidth: .infinity) }
        else if matches.isEmpty && addresses.isEmpty && local.isEmpty {
            ContentUnavailableView.search(text: query)
        }
        if streetError { Message("Couldn’t load street data. Check your connection and try again.") }
        if addressError { Message("Apple Maps address search is unavailable. Street names are available offline.") }
    }

    private func searchRow(title: String, detail: String, symbol: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).foregroundStyle(.tint).frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title).font(.body.weight(.semibold))
                Text(verbatim: detail).font(.footnote).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.leading)
        }
    }

    private var nearbyMatches: [BlockCandidate] {
        let key = StreetIndex.searchKey(query)
        guard !key.isEmpty else { return [] }
        return Array(model.localCandidates.lazy.filter {
            let name = StreetIndex.searchKey($0.block.streetName)
            return key.first?.isNumber == true ? (" " + name).contains(" " + key) : name.contains(key)
        }.prefix(3))
    }

    private func search(_ text: String) async {
        matches = []
        addresses = []
        streetError = false
        addressError = false
        loading = !text.isEmpty
        guard !text.isEmpty else { return }
        try? await Task.sleep(for: .milliseconds(280))
        guard !Task.isCancelled else { return }
        let point = origin ?? MKCoordinateRegion.syracuse.center
        let index = model.maps.index
        let streets = await Task.detached(priority: .userInitiated) {
            try? index?.search(text, near: point)
        }.value
        guard !Task.isCancelled else { return }
        matches = streets ?? []
        streetError = streets == nil
        if text.count >= 3 {
            do {
                let places = try await SearchAddress.lookup(text, near: origin)
                guard !Task.isCancelled else { return }
                addresses = Array(places.prefix(5))
            } catch {
                guard !Task.isCancelled else { return }
                addressError = (error as? MKError)?.code != .placemarkNotFound
            }
        }
        loading = false
    }

    private func cancelSelection() {
        selectionTask?.cancel()
        selectionTask = nil
    }

    private func reportSearch() {
        guard !query.isEmpty else { return }
        Analytics.shared.record("street_search_completed", [
            "city": model.observedCity, "matches": Analytics.count(matches.count + addresses.count)
        ])
    }

    private func open(_ match: StreetIndex.Match) {
        reportSearch()
        isSearchFocused = false
        cancelSelection()
        streetError = false
        let point = origin ?? MKCoordinateRegion.syracuse.center
        selectionTask = Task {
            do {
                guard let index = model.maps.index else { throw CityRiskMap.LoadError.missing }
                try await model.maps.prepare(code: match.code, street: match.name)
                try Task.checkCancellation()
                let preview = try await Task.detached(priority: .userInitiated) {
                    try StreetPreview(index: index, match: match, near: point)
                }.value
                guard let preview else { throw CityRiskMap.LoadError.missing }
                guard !Task.isCancelled, panel.section == .risk, panel.page == .search else { return }
                selectionTask = nil
                panel.open(preview.street, preview: preview)
            } catch {
                guard !Task.isCancelled else { return }
                selectionTask = nil
                streetError = true
            }
        }
    }

    private func choose(_ address: SearchAddress) {
        reportSearch()
        isSearchFocused = false
        cancelSelection()
        selectionTask = Task {
            // An Apple Maps address is still useful without a risk estimate.
            try? await model.maps.prepare(around: address.coordinate)
            guard !Task.isCancelled, panel.section == .risk, panel.page == .search else { return }
            selectionTask = nil
            model.showAddress(address)
            panel.returnHome()
            if panel.isBottomPanel { panel.size = .summary }
        }
    }

    private func peakLevel(of street: StreetEntry) -> RiskLevel? {
        guard let city = model.city else { return nil }
        return street.blockIDs.compactMap { city.blocks.indices.contains($0) ? model.risk(for: city.blocks[$0])?.level : nil }.max()
    }

    private func nearbyRisk(_ block: StreetBlock) -> RiskResult? {
        guard let city = model.locationMap else { return nil }
        let window = CityClock(timeZone: city.timeZone).window(startingAt: model.now, hours: model.stayHours)
        return city.activity(for: block, in: window)
    }

    private func choose(_ block: StreetBlock) {
        model.selectNearby(block)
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
        PanelPage(obstruction: obstruction, headerVerticalInset: PanelMetrics.inset) {
            HStack(spacing: 10) {
                CircleIconButton(symbol: "chevron.left", label: "Back") { panel.goBack() }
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
            }
        } content: {
            RowGroup(title: title, items: blocks) { block in
                Button {
                    if let preview = panel.streetPreview {
                        model.select(block, from: preview)
                        if panel.isBottomPanel { panel.size = .summary }
                    } else {
                        model.select(block, method: "search")
                    }
                    panel.returnHome()
                } label: {
                    BlockRow(block: block, result: result(for: block), showsStreetName: false)
                }
                .buttonStyle(RowButtonStyle())
            }
        }
    }

    private var blocks: [StreetBlock] {
        guard let city = panel.streetPreview?.map ?? model.city else { return [] }
        return street.blockIDs.compactMap { city.blocks.indices.contains($0) ? city.blocks[$0] : nil }
    }

    /// Opened from an hour picked in search's week grid, the street shows that
    /// hour, matching the busiest-streets list; otherwise your stay.
    private var pickedWindow: HourWindow? {
        guard panel.section == .risk else { return nil }
        return panel.insightSlot.map { HourWindow(weekday: $0 / 24, startHour: $0 % 24, hourCount: 1) }
    }

    private var title: LocalizedStringKey {
        if model.city?.citywide != nil || model.city?.streetsOnly == true { return "Mapped blocks" }
        guard let window = pickedWindow, let clock = model.clock else { return "Ticket activity during similar stays" }
        return "Ticket activity, \(clock.shortWeekday(window.weekday)) \(clock.hourText(window.startHour))"
    }

    private func result(for block: StreetBlock) -> RiskResult? {
        if let city = panel.streetPreview?.map {
            let clock = CityClock(timeZone: city.timeZone)
            return city.activity(for: block, in: clock.window(startingAt: model.now, hours: model.stayHours))
        }
        guard let window = pickedWindow, let city = model.city else { return model.risk(for: block) }
        return city.activity(for: block, in: window)
    }
}
