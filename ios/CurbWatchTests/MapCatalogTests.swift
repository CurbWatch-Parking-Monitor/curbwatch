import CryptoKit
import MapKit
import Testing
@testable import CurbWatch

@Suite struct MapCatalogTests {
    private let noon = HourWindow(weekday: 0, startHour: 12, hourCount: 1)

    // A compressed table covering 4,200 windows, including a recurring high
    // period with just three tickets on distinct comparable days.
    private func packed(_ byte: UInt8) -> String {
        var data = Data()
        for _ in 0..<16 { data.append(contentsOf: [255, byte]) }
        data.append(contentsOf: [120, byte])
        return data.base64EncodedString()
    }

    private func publication(windows: String? = nil) throws -> (MapRelease, Data) {
        let bytes = Data("""
            [{"name":"Market St","blocks":[{"key":"\(UUID().uuidString)","block":100,"from":"A","to":"B",
            "lines":[[-81.01,40.01,-81.011,40.01]],"tickets":9,"windows":"\(windows ?? packed(131))"}]}]
            """.utf8)
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let catalog = Data("""
            {"code":"test-city","revision":"new",
            "header":{"version":1,"city":"Testville, OH","timeZone":"America/New_York","weeks":52,
            "coverageStart":"2025-12-15","coverageEnd":"2026-12-13","attribution":"Test","categories":[]},
            "files":[{"hash":"\(hash)","bounds":[-81.02,40,-81,40.02],"size":210,"length":\(bytes.count),"streets":["Market St"]},
            {"hash":"\(String(repeating: "0", count: 64))","bounds":[-81.3,40.2,-81.28,40.22],
            "size":200,"length":200,"streets":["Other Ave"]}]}
            """.utf8)
        return (try JSONDecoder().decode(MapRelease.self, from: catalog), bytes)
    }

    @Test func publishedCityIsSearchableAndOnlyVisibleFilesAreNeeded() async throws {
        let (city, data) = try publication()
        let disk = MapStorage(token: UUID().uuidString) { _ in data }
        let index = StreetIndex(cities: [city]) { try disk.cached($0) }
        let origin = CLLocationCoordinate2D(latitude: 40.01, longitude: -81.01)
        let matches = try index.search("Market Street, Testville", near: origin)
        let match = try #require(matches.first { $0.code == "test-city" })
        let rect = StreetIndex.region(at: origin, radius: 100)
        let visible = try index.tiles(code: city.code, in: rect)
        #expect(visible.count == 1)
        let file = try #require(visible.first)
        let bad = MapStorage(token: UUID().uuidString) { _ in Data(repeating: 0, count: data.count) }
        await #expect(throws: CityRiskMap.LoadError.self) { try await bad.part(file, install: false) }
        try await disk.prepare(visible, install: false)
        let map = try #require(try index.street(match))
        let neighborhood = try #require(try index.neighborhood(at: origin))
        #expect(neighborhood.0 == city.code)
        let result = try #require(map.activity(for: map.blocks[0], in: noon))
        #expect(result.ticketedDays == 3)
        #expect(result.level == .high)
        #expect(result.chance == 3.0 / 52)
        var colors = [Int]()
        try index.draw(in: rect, activeCity: city.code, window: noon, overrides: [:]) { level, bytes in
            StreetIndex.readLines(bytes) { _ in colors.append(level) }
        }
        #expect(colors == [RiskLevel.high.rawValue])
        try await disk.clear()
    }

    @Test func invalidWindowTablesDoNotBecomeLowRisk() {
        for encoded in ["AA==", "AAE=", "AwA=", packed(192), packed(64)] {
            #expect(throws: CityRiskMap.LoadError.self) {
                let (city, bytes) = try publication(windows: encoded)
                let index = StreetIndex(cities: [city]) { _ in bytes }
                _ = try index.readMap(code: city.code, street: "Market St")
            }
        }
    }

    @Test func coloradoAndBuffaloAreInTheOfflineDirectory() throws {
        let index = try MapFixture.index()
        let origin = CLLocationCoordinate2D(latitude: 39.74, longitude: -104.99)
        for (code, street) in [(ColoradoParking.denver, "N Tejon St"), (ColoradoParking.boulder, "Pearl St"),
                               (ColoradoParking.springs, "N Tejon St"), (BuffaloTicketServices.code, "Main St")] {
            let matches = try index.search(street, near: origin)
            let match = try #require(matches.first { $0.code == code })
            let map = try #require(try index.street(match))
            #expect(!map.blocks.isEmpty)
            if code == BuffaloTicketServices.code {
                #expect(map.weeks > 0)
                #expect(map.blocks.contains { map.activity(for: $0, in: noon) != nil })
            } else {
                #expect(map.timeZone.identifier == "America/Denver")
                #expect(map.blocks.allSatisfy { map.activity(for: $0, in: noon) == nil })
                if code == ColoradoParking.denver {
                    #expect(map.blocks.contains { $0.sweeping != nil })
                    #expect((map.citywide?.total ?? 0) > 0)
                } else {
                    #expect(map.streetsOnly)
                }
            }
        }
    }

    @Test func localMatchingUsesTheRightCityWithoutAServer() throws {
        let index = try MapFixture.index()
        let places: [(String, Double, Double)] = [
            (ColoradoParking.boulder, 40.017, -105.279),
            (ColoradoParking.springs, 38.834, -104.823),
            (ColoradoParking.denver, 39.740, -104.990),
            (BuffaloTicketServices.code, 42.886, -78.878),
            (DCTicketServices.code, 38.902, -77.032),
            (NYCTicketServices.code, 40.758, -73.978),
            (MontgomeryTicketServices.code, 38.981, -77.094),
            ("us-ny-syracuse", 43.0445, -76.144)
        ]
        for (code, latitude, longitude) in places {
            let point = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            let result = try #require(RiskModel.storedNeighborhood(at: point, index: index), "Missing \(code)")
            #expect(result.0 == code)
            #expect(!result.1.candidates(near: point, within: 250).isEmpty, "No matches for \(code)")
        }
        let vienna = CLLocationCoordinate2D(latitude: 38.90, longitude: -77.27)
        #expect(RiskModel.storedNeighborhood(at: vienna, index: index) == nil)
    }

    @MainActor @Test func parkedDenverClockSurvivesBrowsingNewYork() async throws {
        let index = try MapFixture.index()
        let model = RiskModel(maps: OfflineMaps(index: index))
        await model.prepareCity()
        let match = StreetIndex.Match(code: ColoradoParking.denver, city: "Denver, CO", name: "N TEJON ST")
        let map = try #require(try index.street(match))
        let block = try #require(map.blocks.first)
        let session = ParkingSession(blockID: block.id, start: .now, hours: 2,
                                     latitude: block.center.latitude, longitude: block.center.longitude,
                                     blockKey: block.key)
        model.parking.restore(AccountStay(session, city: ColoradoParking.denver), preferences: DriverPreferences())
        let nyc = try #require(try StreetPreview(index: index, match: StreetIndex.Example.broadway.match))
        model.select(nyc.map.blocks[0], from: nyc)
        #expect(model.clock?.calendar.timeZone.identifier == "America/New_York")
        #expect(model.parkingClock?.calendar.timeZone.identifier == "America/Denver")
        #expect(model.parkingOutlook?.block.key == block.key)
        #expect(model.parkingOutlook?.stay == nil)
    }
}

extension MapCatalogTests {
    @Test func onlyVerifiedPartsPaintWhileDownloadsArrive() async throws {
        let local = try MapFixture.index()
        let code = NYCTicketServices.code
        let release = try #require(local.releases[code])
        let rect = StreetIndex.region(at: .init(latitude: 40.758, longitude: -73.978), radius: 1_000)
        let files = try local.tiles(code: code, in: rect)
        let first = try #require(files.first)
        let disk = MapStorage(token: UUID().uuidString) { path in
            guard let file = files.first(where: { path.contains($0.hash) }) else { throw CityRiskMap.LoadError.invalid }
            return try Data(contentsOf: MapFixture.root.appending(path: file.hash))
        }
        let live = StreetIndex(cities: [release]) { try disk.cached($0) }
        func count(_ index: StreetIndex) throws -> Int {
            var hits = 0
            try index.draw(in: rect, activeCity: code, window: noon, overrides: [:]) { _, _ in hits += 1 }
            return hits
        }
        #expect(try count(live) == 0)
        try await disk.part(first, install: false)
        let expected = try count(local)
        #expect(expected > 0)
        #expect(try count(live) <= expected)
        try await disk.prepare(files, install: false)
        #expect(try count(live) == expected)
        try await disk.clear()
    }

    @Test func exposedMapFocusChoosesTheCityAtTheTopOfThePanel() throws {
        let index = try MapFixture.index()
        let bethesda = MKMapPoint(CLLocationCoordinate2D(latitude: 38.981, longitude: -77.094))
        let dc = CLLocationCoordinate2D(latitude: 38.898, longitude: -77.026)
        let area = StreetIndex.region(at: dc, radius: 14_000)
        #expect(index.visible(in: area, focus: bethesda)?.code == MontgomeryTicketServices.code)
        #expect(index.visible(in: area, focus: MKMapPoint(dc))?.code == DCTicketServices.code)
    }
}

extension MapCatalogTests {
    /// Run the production MapKit renderer, including projection, path batching
    /// and neutral street styling. A successful SQL lookup alone isn't enough.
    @MainActor @Test func streetOverlayPaintsPixelsAtDifferentZoomLevels() throws {
        for (lat, lon) in [(38.981, -77.094), (38.898, -77.026), (40.758, -73.978),
                           (43.0445, -76.144), (42.886, -78.878), (40.017, -105.279),
                           (38.834, -104.823), (39.740, -104.990)] {
            let point = CLLocationCoordinate2D(latitude: lat, longitude: lon)
            let index = try MapFixture.index()
            let area = try #require(index.visible(in: StreetIndex.region(at: point)))
            let layer = StreetLayer(index: index, area: area, window: noon, custom: true, overrides: [:])
            let renderer = StreetRenderer(layer)
            for radius in [350.0, 2_000, 350] {
                let mapRect = StreetIndex.region(at: point, radius: radius)
                let projected = renderer.rect(for: mapRect)
                let side = 320
                let scale = CGFloat(side) / projected.width
                let canvas = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                                    bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                canvas.scaleBy(x: scale, y: scale)
                canvas.translateBy(x: -projected.minX, y: -projected.minY)
                renderer.draw(mapRect, zoomScale: scale, in: canvas)
                let bytes = try #require(canvas.data).assumingMemoryBound(to: UInt8.self)
                let painted = stride(from: 3, to: side * side * 4, by: 4).filter { bytes[$0] > 32 }.count
                #expect(painted > 100, "Faint or missing overlay for \(area.code) at \(radius) m")
            }
        }
    }
}
