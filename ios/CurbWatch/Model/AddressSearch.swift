import MapKit

/// Only a selected street needs geometry. Its IDs belong to this preview,
/// never to the nearby GPS snapshot.
struct StreetPreview: Sendable {
    let code: String
    let map: CityRiskMap
    let street: StreetEntry

    /// Only promote a block that can actually show the duration dial. Its
    /// historical total is independent of the hour when someone takes the tour.
    var busiestTimedBlock: StreetBlock? {
        guard map.weeks >= 4 else { return nil }
        return map.blocks.lazy.filter {
            $0.streetID == street.id && $0.ticketCount > 0 && ($0.windows != nil || $0.masks.contains { $0 != 0 })
                && !$0.from.isEmpty && !$0.to.isEmpty
        }.max { $0.ticketCount < $1.ticketCount }
    }

    @MainActor static func load(_ match: StreetIndex.Match, maps: OfflineMaps,
                                near origin: CLLocationCoordinate2D? = nil) async throws -> Self {
        guard let index = maps.index else { throw CityRiskMap.LoadError.missing }
        try await maps.prepare(code: match.code, street: match.name)
        try Task.checkCancellation()
        let preview = try await Task.detached(priority: .userInitiated) {
            try StreetPreview(index: index, match: match, near: origin)
        }.value
        try Task.checkCancellation()
        guard maps.index === index, let preview else { throw CityRiskMap.LoadError.missing }
        return preview
    }

    init?(index: StreetIndex, match: StreetIndex.Match, near origin: CLLocationCoordinate2D? = nil) throws {
        guard let map = try index.street(match), var street = map.streets.first else { return nil }
        self.code = match.code
        self.map = map
        let nearest = origin.map { map.candidates(near: $0, within: 2_000).map(\.id) } ?? []
        if !nearest.isEmpty {
            let included = Set(nearest)
            street.blockIDs = nearest + street.blockIDs.filter { !included.contains($0) }
        }
        self.street = street
    }
}

struct SearchAddress: Identifiable, Equatable, Sendable {
    let title: String
    let detail: String
    let latitude: Double
    let longitude: Double
    var id: String { "\(latitude)/\(longitude)/\(title)" }
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }

    // Avoid assigning a cross street's risk when the building is near a corner.
    func matches(_ street: String) -> Bool {
        let base = street.components(separatedBy: " · ")[0]
        let name = StreetIndex.searchKey(base)
        guard !name.isEmpty else { return false }
        let address = StreetIndex.searchKey(title + " " + detail)
        return " \(address) ".contains(" \(name) ")
    }

    @MainActor static func lookup(_ text: String, near origin: CLLocationCoordinate2D?) async throws -> [Self] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        request.resultTypes = .address
        // A region gives nearby results a preference, without restricting the search.
        if let origin {
            request.region = MKCoordinateRegion(center: origin, latitudinalMeters: 12_000, longitudinalMeters: 12_000)
        }
        let response = try await MKLocalSearch(request: request).start()
        var seen = Set<String>()
        return response.mapItems.compactMap { item in
            guard let title = item.address?.shortAddress ?? item.name else { return nil }
            let point = item.location.coordinate
            let result = Self(title: title, detail: item.address?.fullAddress ?? item.addressRepresentations?.cityWithContext ?? "",
                              latitude: point.latitude, longitude: point.longitude)
            return seen.insert(result.id).inserted ? result : nil
        }
    }
}
