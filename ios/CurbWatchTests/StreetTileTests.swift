import Compression
import CryptoKit
import MapKit
import Testing
@testable import CurbWatch

@Suite struct StreetTileTests {
    private actor Requests {
        private(set) var count = 0
        func record() { count += 1 }
    }

    private func fixture() throws -> (StreetTile, Data) {
        // Unique bytes keep this test isolated from previous runs and real map data.
        let raw = Data(UUID().uuidString.utf8)
        let digest = SHA256.hash(data: raw).withUnsafeBytes(StreetTile.key)
        let tile = StreetTile(id: 0, digest: digest, size: raw.count, bundled: false)
        var packed = Data(count: 256)
        let count = packed.withUnsafeMutableBytes { output in
            raw.withUnsafeBytes { input in
                compression_encode_buffer(output.baseAddress!.assumingMemoryBound(to: UInt8.self), output.count,
                                          input.baseAddress!.assumingMemoryBound(to: UInt8.self), input.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        try #require(count > 0)
        return (tile, packed.prefix(count))
    }

    @Test func repeatedAndSimultaneousRequestsReuseTheSameFile() async throws {
        let (tile, packed) = try fixture()
        let file = StreetTile.folder.appending(path: tile.digest)
        defer { try? FileManager.default.removeItem(at: file) }
        let requests = Requests()
        let downloads = StreetDownloads { name in
            #expect(name == tile.digest)
            await requests.record()
            try await Task.sleep(for: .milliseconds(30))
            return packed
        }
        async let first: Void = downloads.load([tile])
        async let second: Void = downloads.load([tile])
        _ = try await (first, second)
        try await downloads.load([tile])
        #expect(try Data(contentsOf: file) == packed)
        #expect(tile.cached()?.count == tile.size)
        #expect(await requests.count == 1)
    }

    @Test func rejectsWrongContentAndTruncationBeforeCaching() async throws {
        let (tile, packed) = try fixture()
        let (_, other) = try fixture()
        for invalid in [other, Data(packed.prefix(4)), Data()] {
            let downloads = StreetDownloads { _ in invalid }
            await #expect(throws: CityRiskMap.LoadError.self) { try await downloads.load([tile]) }
            #expect(tile.cached() == nil)
            #expect(!FileManager.default.fileExists(atPath: StreetTile.folder.appending(path: tile.digest).path))
        }
    }

    @Test func oneNeighborhoodAndOneStreetUseSubsetsOfCityData() throws {
        let index = try StreetIndex()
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
