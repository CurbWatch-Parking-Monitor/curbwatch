import Foundation
import Testing
@testable import CurbWatch

@Suite struct StreetLeaderboardTests {
    private let uri = "us-ny-syracuse"

    private func week(_ code: String, _ values: [Int], tieCount: Int = 1) -> CityStreetWeek {
        let entries = values.enumerated().map {
            CityStreetWeek.Entry(street: "Street \($0.offset)", tickets: $0.element,
                                 tiedStreets: $0.element == 0 ? tieCount : 1)
        }
        return CityStreetWeek(code: code, name: code, startsOn: "2025-12-27", endsOn: "2026-01-02",
                              most: entries, fewest: entries.reversed())
    }

    @Test func combinedBoardRespectsCompetitionRanksAndCityBoundaries() {
        let cities = [week("ny", [12, 8, 0]), week("dc", [12, 3, 0]), week("syr", [9, 1, 0])]
        let most = StreetStanding.leaders(in: cities, order: .most)
        #expect(most.map(\.rank) == [1, 1, 3])
        #expect(most.map(\.tieCount) == [2, 2, 1])
        #expect(most.map(\.entry.tickets) == [12, 12, 9])
        #expect(Set(most.map(\.id)).count == 3)
        let one = StreetStanding.leaders(in: [cities[2]], order: .fewest)
        #expect(one.map(\.entry.tickets) == [0, 1, 9])
    }

    @Test func zeroTiesIncludeStreetsOutsideTopThree() {
        let cities = [week("ny", [0, 0, 0], tieCount: 105), week("syr", [8, 4, 0]), week("dc", [2, 1, 0])]
        let rows = StreetStanding.leaders(in: cities, order: .fewest)
        #expect(Set(rows.map(\.city.code)) == ["ny", "syr", "dc"])
        #expect(rows.allSatisfy { $0.rank == 1 && $0.tieCount == 107 })
        #expect(StreetStanding.leaders(in: [], order: .most).isEmpty)
    }

    @Test func decodesPublicResponseAndRequiresASevenDayWindow() throws {
        let json = """
        [{"code":"ny","name":"NY","starts_on":"2025-12-27","ends_on":"2026-01-02",
          "most":[{"street":"Main","tickets":2,"tied_streets":1}],
          "fewest":[{"street":"Main","tickets":2,"tied_streets":1}]},
         {"code":"dc","name":"DC","starts_on":null,"ends_on":null,"most":[],"fewest":[]}]
        """
        let decoded = try MobileAPI.decodeWeeks(Data(json.utf8))
        #expect(decoded[0].period != nil)
        #expect(decoded[1].period == nil)
        #expect(decoded[0].most.first?.tickets == 2)
        for invalid in [json.replacing("2025-12-27", with: "2025-12-26"),
                        json.replacing("\"tickets\":2", with: "\"tickets\":-1"),
                        json.replacing("\"code\":\"dc\"", with: "\"code\":\"ny\"")] {
            #expect(throws: (any Error).self) { try MobileAPI.decodeWeeks(Data(invalid.utf8)) }
        }
    }

    @MainActor @Test func refreshKeepsTheDatedBoardOnFailure() async {
        let board = StreetLeaderboard()
        await board.load { [week(uri, [9, 3, 1])] }
        await board.load { [] }
        #expect(board.cities.count == 1)
        await board.load(force: true) { throw URLError(.notConnectedToInternet) }
        #expect(board.failed && !board.loading)
        #expect(board.cities.first?.code == uri)
    }

    @MainActor @Test func missingEndpointShowsDatedWeeksWhoseStreetsExistOnTheMap() async throws {
        let board = StreetLeaderboard()
        await board.load {
            #expect(board.usingSnapshot && !board.cities.isEmpty)
            throw MobileAPI.Failure(404, Data())
        }
        #expect(!board.loading && board.usingSnapshot)
        let index = try MapFixture.index()
        let codes = Set(board.cities.map(\.code))
        // Bethesda has weekday totals only. It cannot supply a dated weekly ranking.
        #expect(codes == Set([uri, "us-ny-new-york-city", "us-dc-washington"]))
        #expect(codes.isSubset(of: Set(index.coverage.map(\.code))))
        for city in board.cities {
            #expect(city.period != nil)
            #expect(city.most.count == 3 && city.fewest.count == 3)
            #expect(city.most.map(\.tickets) == city.most.map(\.tickets).sorted(by: >))
            #expect(city.fewest.map(\.tickets) == city.fewest.map(\.tickets).sorted())
            for entry in city.most + city.fewest {
                let tiles = try index.tiles(code: city.code, street: entry.street)
                #expect(!tiles.isEmpty)
            }
        }
    }

    @MainActor @Test func unpublishedWeeksKeepSnapshotUntilServerPublishes() async {
        let board = StreetLeaderboard()
        await board.load { [week(uri, [])] }
        #expect(board.usingSnapshot)
        board.cityCode = uri
        board.order = .fewest
        await board.load(force: true) { [week(uri, [500, 7, 1])] }
        #expect(!board.usingSnapshot && !board.failed)
        #expect(board.cities.first?.most.first?.tickets == 500)
        #expect(board.cityCode == uri && board.order == .fewest)
        await board.load(force: true) { [] }
        #expect(!board.usingSnapshot && board.cities.first?.most.first?.tickets == 500)
    }

    @MainActor @Test func navigationFromRailToBoardAndStreetAndBack() throws {
        let panel = PanelModel()
        panel.size = .peek
        panel.showSection(.discover)
        #expect(panel.size == .summary && !panel.canGoBack)
        panel.showLeaderboard(true)
        #expect(panel.showsLeaderboard && panel.canGoBack)
        let match = StreetIndex.Match(code: uri, city: "Syracuse", name: "Walnut Pl")
        let preview = try #require(try StreetPreview(index: MapFixture.index(), match: match))
        panel.showRankedStreet(preview)
        #expect(panel.openStreet == preview.street)
        panel.completeBack()
        #expect(panel.showsLeaderboard && panel.rankedStreet == nil)
        panel.completeBack()
        #expect(panel.section == .discover && !panel.canGoBack)
        panel.showLeaderboard(true)
        panel.showSection(.discover)
        #expect(!panel.showsLeaderboard)
    }
}
