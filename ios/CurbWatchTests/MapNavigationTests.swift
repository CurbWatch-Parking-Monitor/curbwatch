import MapKit
import Testing
@testable import CurbWatch

@Suite struct MapNavigationTests {
    let syracuse = CLLocationCoordinate2D(latitude: 43.0445, longitude: -76.144)
    let midtown = CLLocationCoordinate2D(latitude: 40.758, longitude: -73.978)

    @MainActor @Test func locationGapSeparatesWeakFixesFromMissingHistory() {
        #expect(RiskModel.locationGap(accuracy: -1, hasNearbyBlocks: false) == .uncertain)
        #expect(RiskModel.locationGap(accuracy: 140, hasNearbyBlocks: false) == .uncertain)
        #expect(RiskModel.locationGap(accuracy: 60, hasNearbyBlocks: true) == .betweenBlocks)
        #expect(RiskModel.locationGap(accuracy: 8, hasNearbyBlocks: false) == .noLocalHistory)
    }

    @Test func outOfAreaSuggestionsUseRealStreetsAndKeepLocalDataEmpty() throws {
        let point = CLLocationCoordinate2D(latitude: 38.90, longitude: -77.27)
        let index = try MapFixture.index()
        #expect(try index.neighborhood(at: point) == nil)
        let streets = StreetIndex.Example.suggestions(near: point, index: index)
        #expect(Set(streets.prefix(2).map(\.match.code)) == [DCTicketServices.code, MontgomeryTicketServices.code])
        #expect(StreetIndex.Example.suggestions(near: midtown, index: index).first?.match.code == NYCTicketServices.code)
        #expect(StreetIndex.Example.suggestions(near: syracuse, index: index).first?.match.code == "us-ny-syracuse")
        for example in streets {
            let preview = try #require(try StreetPreview(index: MapFixture.index(), match: example.match))
            #expect(!preview.street.blockIDs.isEmpty)
            #expect(preview.street.name == example.match.name)
        }
    }

    @MainActor @Test func examplesGoBackToTheirActualStartingPage() async throws {
        let index = try MapFixture.index()
        let example = try #require(StreetIndex.Example.suggestions(near: syracuse, index: index).first)
        let preview = try await StreetPreview.load(example.match, maps: OfflineMaps(index: index))
        let panel = PanelModel()
        panel.open(preview.street, preview: preview)
        try await Task.sleep(for: .milliseconds(30))
        #expect(panel.page == .street(preview.street))
        #expect(panel.parentPage == .home)
        panel.completeBack()
        #expect(panel.page == .home && panel.streetPreview == nil)
        panel.openSearch()
        try await Task.sleep(for: .milliseconds(30))
        panel.open(preview.street, preview: preview)
        try await Task.sleep(for: .milliseconds(30))
        #expect(panel.parentPage == .search)
        panel.completeBack()
        #expect(panel.page == .search && panel.streetPreview == nil)
    }

    @Test func streetDirectoryWorksOutsideTheGPSCity() throws {
        let index = try MapFixture.index()
        let matches = try index.search("Fifth Avenue", near: syracuse)
        let alternate = try index.search("5th Ave.", near: syracuse)
        #expect(!matches.contains { $0.name.hasPrefix("15 AVE") })
        #expect(matches.map(\.id) == alternate.map(\.id))
        let match = try #require(matches.first { $0.name == "5 AVE · Manhattan" })
        let qualified = try index.search("Fifth Avenue, Manhattan, NY", near: syracuse)
        #expect(qualified.first?.name == match.name)
        let preview = try #require(try StreetPreview(index: MapFixture.index(), match: match, near: midtown))
        #expect(preview.map.streets.count == 1)
        let nearest = try #require(preview.map.candidates(near: midtown, within: 2_000).first)
        #expect(preview.street.blockIDs.first == nearest.id)
        #expect(try index.search("Salina", near: syracuse).first?.code == "us-ny-syracuse")
        #expect(try index.search("5th Ave", near: .init(latitude: 38.9, longitude: -77.02)).first?.code == DCTicketServices.code)
    }

    @Test func wideRegionDrawsOnlyOneCity() throws {
        let index = try MapFixture.index()
        let point = MKMapPoint(midtown)
        let view = MKMapRect(x: point.x - 5_000_000, y: point.y - 5_000_000, width: 10_000_000, height: 10_000_000)
        let city = try #require(index.visible(in: view))
        #expect(city.code == NYCTicketServices.code)
        let window = HourWindow(weekday: 3, startHour: 9, hourCount: 2)
        var count = 0
        var outside = false
        try index.draw(in: view, window: window, overrides: [:]) { _, bytes in
            count += 1
            StreetIndex.readLines(bytes) { points in
                if let first = points.first, !city.bounds.insetBy(dx: -1, dy: -1).contains(first) { outside = true }
            }
        }
        #expect(count > 10_000)
        #expect(!outside)
    }

    @MainActor @Test func addressMatchKeepsThePinAndDoesNotInventRisk() async throws {
        let model = RiskModel(maps: OfflineMaps(index: try MapFixture.index()))
        await model.prepareCity()
        let street = try #require(try MapFixture.index().search("Fifth Avenue", near: syracuse).first { $0.name == "5 AVE · Manhattan" })
        let preview = try #require(try StreetPreview(index: MapFixture.index(), match: street, near: midtown))
        let block = preview.map.blocks[preview.street.blockIDs[0]]
        let coordinate = block.lines[0][0]
        let address = SearchAddress(title: "Fifth Avenue", detail: "New York, NY",
                                    latitude: coordinate.latitude, longitude: coordinate.longitude)
        model.showAddress(address)
        #expect(model.focusedBlock?.streetName == street.name)
        #expect(model.searchedAddress == address)
        #expect(model.ticketCity == "us-ny-syracuse")
        let other = SearchAddress(title: "Out of coverage", detail: "Boston, MA", latitude: 42.36, longitude: -71.06)
        model.showAddress(other)
        #expect(model.phase == .address(other))
        #expect(model.focusedBlock == nil)
        model.followLocation()
        #expect(model.searchedAddress == nil)
    }

    @Test func confirmedBlockSurvivesRefreshAndGPSJitter() throws {
        let index = try MapFixture.index()
        let (_, map) = try #require(try index.neighborhood(at: midtown))
        let block = try #require(map.candidates(near: midtown, within: 200).first?.block)
        var memory = BlockMemory(block, confirmed: true)
        let (_, smaller) = try #require(try index.neighborhood(at: block.lines[0][0], radius: 150))
        #expect(memory.match(in: smaller)?.key == block.key)
        func left(distance: Double, accuracy: Double, at time: Date) -> Bool {
            memory.hasLeft(distance: distance, accuracy: accuracy, at: time)
        }
        let now = Date.now
        #expect(!left(distance: 90, accuracy: 10, at: now))
        #expect(!left(distance: 300, accuracy: 300, at: now))
        #expect(!left(distance: 200, accuracy: 10, at: now))
        #expect(!left(distance: 10, accuracy: 8, at: now.addingTimeInterval(3)))
        #expect(!left(distance: 200, accuracy: 8, at: now.addingTimeInterval(6)))
        #expect(left(distance: 205, accuracy: 8, at: now.addingTimeInterval(9)))
    }

    @MainActor @Test func parkedDragDoesNotChangeRestingHeight() async throws {
        let panel = PanelModel()
        panel.showSection(.parked)
        panel.size = .full
        panel.noteBottomInset(34, atHeight: 625)
        panel.size = .summary
        let target = panel.summaryHeight
        for height in stride(from: target + 2, through: 610, by: 2) {
            panel.noteBottomInset(33, atHeight: height)
        }
        panel.noteBottomInset(33.5, atHeight: target)
        try await Task.sleep(for: .milliseconds(300))
        #expect(panel.summaryHeight == target)
        #expect(panel.bottomInset == 34)
    }
}
