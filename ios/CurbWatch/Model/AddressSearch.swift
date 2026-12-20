import MapKit

/// Only a selected street needs geometry. Its IDs belong to this preview,
/// never to the nearby GPS snapshot.
struct StreetPreview: Sendable {
    let code: String
    let map: CityRiskMap
    let street: StreetEntry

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
