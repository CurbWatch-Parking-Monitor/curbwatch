import CryptoKit
import MapKit
import Testing
@testable import CurbWatch

@Suite struct StreetTileTests {
    private actor Requests {
        private(set) var count = 0
        func record() { count += 1 }
    }

    private func fixture() -> (MapRelease.Part, Data) {
        let raw = Data("[{\"name\":\"Waverly Ave\",\"blocks\":[]}]".utf8)
        let hash = SHA256.hash(data: raw).map { String(format: "%02x", $0) }.joined()
        return (MapRelease.Part(hash: hash, length: raw.count, size: raw.count, streets: ["Waverly Ave"],
                                bounds: [-76.14, 43, -76.13, 43.1]), raw)
    }

    @Test func repeatedAndSimultaneousRequestsReuseTheSameFile() async throws {
        let (tile, bytes) = fixture()
        let requests = Requests()
        let disk = MapStorage(token: UUID().uuidString) { path in
            #expect(path == "maps/files/" + tile.hash + "/")
            await requests.record()
            try await Task.sleep(for: .milliseconds(30))
            return bytes
        }
        async let first: Void = disk.part(tile, install: true)
        async let second: Void = disk.part(tile, install: false)
        _ = try await (first, second)
        try await disk.part(tile, install: true)
        #expect(try disk.cached(tile) == bytes)
        #expect(await requests.count == 1)
        await disk.close()
        #expect(throws: (any Error).self) { try disk.cached(tile) }
    }

    @Test func rejectsWrongContentAndTruncationBeforeCaching() async throws {
        let (tile, bytes) = fixture()
        for invalid in [Data(repeating: 0, count: bytes.count), Data(bytes.prefix(4)), Data()] {
            let disk = MapStorage(token: UUID().uuidString) { _ in invalid }
            await #expect(throws: CityRiskMap.LoadError.self) { try await disk.part(tile, install: true) }
            #expect(await disk.fileNames().isEmpty)
            await disk.close()
        }
    }

    @MainActor @Test func coldStartAndInterruptedUpdatePreserveCompleteCities() async throws {
        let (part, bytes) = fixture()
        let index = try MapFixture.index()
        let header = try #require(index.releases[OfflineMaps.syracuse]?.header)
        let release = MapRelease(code: OfflineMaps.syracuse, revision: "first", header: header, files: [part])
        struct Catalog: Encodable { let version = 1; let cities: [MapRelease] }
        let catalog = try JSONEncoder().encode(Catalog(cities: [release]))
        let token = UUID().uuidString
        let disk = MapStorage(token: token) { path in path == "maps/catalog/" ? catalog : bytes }
        let maps = OfflineMaps()
        await maps.restore(disk)
        await maps.sync(manual: true)
        #expect(maps.installed[release.code]?.revision == "first")
        let cold = OfflineMaps()
        let isolated = MapStorage(token: UUID().uuidString) { _ in throw URLError(.notConnectedToInternet) }
        #expect(throws: (any Error).self) { try isolated.cached(part) }
        let offline = MapStorage(token: token) { _ in throw URLError(.notConnectedToInternet) }
        await cold.restore(offline)
        await cold.sync(manual: true)
        #expect(cold.index?.releases[release.code]?.revision == "first")
        #expect(try offline.cached(part) == bytes)
        await cold.remove()
        #expect(!cold.requested && cold.installed.isEmpty)
        await disk.close()
    }

    @Test func mapsAreTestResourcesOnly() throws {
        #expect(Bundle.main.url(forResource: "syracuse-risk", withExtension: "json") == nil)
        #expect(Bundle.main.url(forResource: "streets", withExtension: "sqlite") == nil)
        #expect(try MapFixture.index().coverage.count == 8)
    }

    @Test func oneNeighborhoodAndOneStreetUseSubsetsOfCityData() throws {
        let index = try MapFixture.index()
        let code = NYCTicketServices.code
        let rect = StreetIndex.region(at: .init(latitude: 40.758, longitude: -73.978))
        let all = try index.tiles(code: code)
        let near = try index.tiles(code: code, in: rect)
        let avenue = try index.tiles(code: code, street: "5 AVE · Manhattan")
        #expect(!near.isEmpty && near.count < all.count)
        #expect(!avenue.isEmpty && avenue.count < all.count)
        #expect(try index.tiles(code: DCTicketServices.code, in: rect).isEmpty)
    }
}
