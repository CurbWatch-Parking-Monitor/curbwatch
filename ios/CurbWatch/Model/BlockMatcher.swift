import CoreLocation
import Foundation

struct BlockCandidate: Identifiable, Equatable, Sendable {
    let block: StreetBlock
    /// Metres from the point to the nearest part of the block.
    let distance: Double
    var id: Int { block.id }
}

extension CityRiskMap {
    private static let metresPerDegree = 111_195.0

    /// Blocks within `radius` metres of a point, nearest first. Same flat-earth
    /// segment distance as the web app (frontend/src/location/matching.js).
    func candidates(near point: CLLocationCoordinate2D, within radius: Double) -> [BlockCandidate] {
        let longitudeScale = Self.metresPerDegree * cos(point.latitude * .pi / 180)
        let latitudePad = radius / Self.metresPerDegree
        let longitudePad = radius / max(longitudeScale, 1)
        var results: [BlockCandidate] = []
        for block in blocks {
            guard point.latitude >= block.minLatitude - latitudePad,
                  point.latitude <= block.maxLatitude + latitudePad,
                  point.longitude >= block.minLongitude - longitudePad,
                  point.longitude <= block.maxLongitude + longitudePad
            else { continue }
            var nearest = Double.infinity
            for line in block.lines {
                for index in 1..<line.count {
                    nearest = min(nearest, Self.distance(from: point, to: line[index - 1], line[index], scale: longitudeScale))
                }
            }
            if nearest <= radius {
                results.append(BlockCandidate(block: block, distance: nearest))
            }
        }
        return results.sorted { $0.distance < $1.distance }
    }

    private static func distance(
        from point: CLLocationCoordinate2D,
        to start: CLLocationCoordinate2D,
        _ end: CLLocationCoordinate2D,
        scale: Double
    ) -> Double {
        let x = (start.longitude - point.longitude) * scale
        let y = (start.latitude - point.latitude) * metresPerDegree
        let dx = (end.longitude - start.longitude) * scale
        let dy = (end.latitude - start.latitude) * metresPerDegree
        let length = dx * dx + dy * dy
        let along = length > 0 ? max(0, min(1, -(x * dx + y * dy) / length)) : 0
        return hypot(x + along * dx, y + along * dy)
    }
}


/// A session-only GPS decision. Block offsets change when Nearby refreshes,
/// so rematch by the stable key (or by street and number for the legacy snapshot).
struct BlockMemory {
    let block: StreetBlock
    let confirmed: Bool
    private var distantFix: Date?

    init(_ block: StreetBlock, confirmed: Bool) {
        self.block = block
        self.confirmed = confirmed
    }

    func match(in map: CityRiskMap) -> StreetBlock? {
        map.blocks.first {
            if let key = block.key { return $0.key == key }
            return $0.streetName == block.streetName && $0.number == block.number && $0.key == nil
        }
    }

    /// Distance is measured from the road, not from a single position on it.
    /// Two good readings prevent a single GPS jump from prompting another choice.
    mutating func hasLeft(distance: Double, accuracy: Double, at time: Date) -> Bool {
        guard (0...50).contains(accuracy) else { return false }
        guard distance > (confirmed ? 125 : 55) + accuracy else {
            distantFix = nil
            return false
        }
        if let distantFix { return time.timeIntervalSince(distantFix) >= 2 }
        distantFix = time
        return false
    }
}
