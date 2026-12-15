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
