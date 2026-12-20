import Foundation
@testable import CurbWatch

final class MapFixture {
    static let root = Bundle(for: MapFixture.self).bundleURL.appending(path: "map-fixtures")
    static func index() throws -> StreetIndex {
        let data = try Data(contentsOf: root.appending(path: "catalog.json"))
        let cities = try JSONDecoder().decode([MapRelease].self, from: data)
        return StreetIndex(cities: cities) { try Data(contentsOf: root.appending(path: $0.hash)) }
    }
}

extension CityRiskMap {
    static func loadBundled() throws -> CityRiskMap {
        let url = MapFixture.root.appending(path: "syracuse-risk.json")
        return try CityRiskMap(snapshot: JSONDecoder().decode(RiskSnapshot.self, from: Data(contentsOf: url)))
    }
}
