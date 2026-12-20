import CoreLocation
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

    @Test func podiumCentersTheWinnerAndKeepsCompetitionRanks() {
        let streets = StreetStanding.leaders(in: [week(uri, [30, 20, 10])], order: .most)
        let podium = StreetStanding.podiumOrder(streets)
        #expect(podium.map(\.rank) == [2, 1, 3])
        #expect(podium.map(\.id) == [streets[1].id, streets[0].id, streets[2].id])
        #expect(StreetStanding.podiumOrder(Array(streets.prefix(2))).map(\.rank) == [1, 2])
        #expect(StreetStanding.podiumOrder(Array(streets.prefix(1))).map(\.rank) == [1])
        #expect(StreetStanding.podiumOrder([]).isEmpty)

        let firstTie = StreetStanding.leaders(in: [week(uri, [9, 9, 1])], order: .most)
        #expect(StreetStanding.podiumOrder(firstTie).map(\.rank) == [1, 1, 3])
        let secondTie = StreetStanding.leaders(in: [week(uri, [9, 1, 1])], order: .most)
        #expect(StreetStanding.podiumOrder(secondTie).map(\.rank) == [2, 1, 2])
        let zeroes = StreetStanding.leaders(in: [week(uri, [0, 0, 0], tieCount: 491)], order: .fewest)
        #expect(StreetStanding.podiumOrder(zeroes).allSatisfy { $0.rank == 1 && $0.tieCount == 491 })
    }

    @Test func snapshotSharesDatesOnlyAcrossMatchingWeeks() {
        let syracuse = week(uri, [11, 8, 0])
        let dc = week("dc", [13, 8, 0])
        let nextWeek = CityStreetWeek(code: "dc", name: dc.name, startsOn: "2026-01-03",
                                      endsOn: "2026-01-09", most: dc.most, fewest: dc.fewest)
        let same = StreetStanding.leaders(in: [syracuse, dc], order: .most)
        let mixed = StreetStanding.leaders(in: [syracuse, nextWeek], order: .fewest)
        #expect(StreetStanding.sharedPeriod(same) == syracuse.period)
        #expect(StreetStanding.sharedPeriod(mixed) == nil)
        #expect(StreetStanding.sharedPeriod([]) == nil)
        #expect(StreetStanding.sharedPeriod(Array(mixed.prefix(1))) == mixed.first?.city.period)
    }

    @Test func podiumKeepsTheBoroughInTheFullStreetName() {
        let broadway = CityStreetWeek.Entry(street: "BROADWAY · Manhattan", tickets: 7, tiedStreets: 1)
        let row = StreetStanding(city: week(NYCTicketServices.code, [7]), entry: broadway, rank: 1, tieCount: 1)
        #expect(row.podiumLabels.street == "BROADWAY")
        #expect(row.entry.street == "BROADWAY · Manhattan")
        #expect(row.podiumLabels.location.contains("Manhattan"))
        #expect(row.id == "us-ny-new-york-city/BROADWAY · Manhattan")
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

    @Test func categoryFactsPreserveTheStreetAndIgnoreUnusableCounts() throws {
        let json = """
        [{"code":"ny","name":"New York City","starts_on":"2026-09-24","ends_on":"2026-09-30",
          "most":[{"street":"BROADWAY · Manhattan","tickets":2053,"tied_streets":1}],
          "fewest":[{"street":"Main","tickets":0,"tied_streets":1}],
          "facts":[{"kind":"unknown","tickets":2,"street":"Main","street_tickets":1},
                   {"kind":"sweeping","tickets":1,"street":"Main","street_tickets":2},
                   {"kind":"meter","tickets":8,"street":" ","street_tickets":3},
                   {"kind":"no_parking","tickets":8631,"street":"MERCER ST · Manhattan","street_tickets":183}]}]
        """
        let cities = try MobileAPI.decodeWeeks(Data(json.utf8))
        let items = WeeklySpotlight.highlights(for: cities)
        #expect(items.count == 1)
        let item = try #require(items.first)
        #expect(item.fact.tickets == 8631 && item.fact.streetTickets == 183)
        #expect(item.match.code == "ny" && item.match.name == "MERCER ST · Manhattan")
        #expect(item.city.endsOn == "2026-09-30")
        #expect(item.dailyAverage == 1233 && item.streetTotal == nil)
        #expect(abs(item.streetShare - 183.0 / 8631.0) < 0.000001)
        #expect(WeeklySpotlight.highlights(for: [week(uri, [2])]).isEmpty)
    }

    @Test func factDetailOnlySuppliesAnAllCategoryCountForTheSameStreet() throws {
        var city = week("ny", [200, 25, 15])
        city.facts = [.init(kind: "meter", tickets: 80, street: "Street 1", streetTickets: 12),
                      .init(kind: "sweeping", tickets: 350, street: "Street 1 · Queens", streetTickets: 12),
                      .init(kind: "loading", tickets: 30, street: "Street 2", streetTickets: 17)]
        let items = WeeklySpotlight.highlights(for: [city])
        try #require(items.count == 3)
        #expect(items[0].streetTotal == 25 && items[0].streetShare == 0.15)
        #expect(items[1].streetTotal == nil && items[2].streetTotal == nil)
    }

    @Test func weeklyFactsShowOneDateRangeOnlyWhenEveryVisibleWeekMatches() throws {
        var syracuse = week(uri, [11, 8, 0])
        syracuse.facts = [.init(kind: "meter", tickets: 62, street: "Walnut Pl", streetTickets: 5),
                          .init(kind: "loading", tickets: 20, street: "South Ave", streetTickets: 3)]
        let dc = CityStreetWeek(code: "dc", name: "Washington, DC", startsOn: "2026-01-03",
                                endsOn: "2026-01-09", most: [], fewest: [],
                                facts: [.init(kind: "restricted", tickets: 82, street: "A NW", streetTickets: 9)])
        let mixed = WeeklySpotlight.highlights(for: [syracuse, dc])
        let oneCity = WeeklySpotlight.highlights(for: [syracuse])
        let firstPeriod = try #require(syracuse.period)
        let secondPeriod = try #require(dc.period)
        #expect(firstPeriod != secondPeriod)
        #expect(CityStreetWeek.sharedPeriod(mixed.map(\.city)) == nil)
        #expect(mixed.compactMap(\.city.period) == [firstPeriod, secondPeriod, firstPeriod])
        #expect(CityStreetWeek.sharedPeriod(oneCity.map(\.city)) == firstPeriod)
    }

    @Test func factsGiveEachCityATurnAndAvoidRepeatedJokes() {
        var dc = week("dc", [9, 1, 0])
        dc.facts = [.init(kind: "restricted", tickets: 8, street: "A NW", streetTickets: 3)]
        var ny = week("ny", [8, 1, 0])
        ny.facts = [.init(kind: "no_parking", tickets: 9, street: "Main", streetTickets: 4),
                    .init(kind: "double_parking", tickets: 7, street: "First", streetTickets: 2)]
        var syracuse = week(uri, [7, 1, 0])
        syracuse.facts = [.init(kind: "meter", tickets: 6, street: "B", streetTickets: 1)]
        let items = WeeklySpotlight.highlights(for: [dc, ny, syracuse])
        #expect(items.map(\.city.code) == ["dc", "ny", uri])
        #expect(items.map(\.kind) == [.restricted, .doubleParking, .meter])
    }

    @MainActor @Test func refreshKeepsTheDatedBoardOnFailure() async {
        let board = StreetLeaderboard(snapshot: [])
        await board.load { [week(uri, [9, 3, 1])] }
        await board.load { [] }
        #expect(board.rankings.weeks.count == 1)
        await board.load(force: true) { throw URLError(.notConnectedToInternet) }
        #expect(board.failed && !board.loading)
        #expect(board.rankings.weeks.first?.code == uri)
    }

    @MainActor @Test func missingEndpointShowsDatedWeeksWhoseStreetsExistOnTheMap() async throws {
        let board = StreetLeaderboard()
        await board.load {
            #expect(!board.rankings.savedCodes.isEmpty && !board.rankings.weeks.isEmpty)
            throw MobileAPI.Failure(404, Data())
        }
        #expect(!board.loading && !board.rankings.savedCodes.isEmpty)
        let index = try MapFixture.index()
        let codes = Set(board.rankings.weeks.map(\.code))
        // Bethesda has weekday totals only. It cannot supply a dated weekly ranking.
        #expect(codes == Set([uri, "us-ny-new-york-city", "us-dc-washington"]))
        #expect(codes.isSubset(of: Set(index.coverage.map(\.code))))
        for city in board.rankings.weeks {
            #expect(city.period != nil)
            #expect(city.most.count == 3 && city.fewest.count == 3)
            #expect(city.most.map(\.tickets) == city.most.map(\.tickets).sorted(by: >))
            #expect(city.fewest.map(\.tickets) == city.fewest.map(\.tickets).sorted())
            let facts = WeeklySpotlight.highlights(for: [city])
            #expect(facts.count == 3)
            #expect(Set(facts.map(\.id)).count == 3)
            for item in facts {
                let tiles = try index.tiles(code: city.code, street: item.match.name)
                #expect(!tiles.isEmpty)
            }
            for entry in city.most + city.fewest {
                let tiles = try index.tiles(code: city.code, street: entry.street)
                #expect(!tiles.isEmpty)
            }
        }
    }

    @MainActor @Test func unpublishedWeeksKeepSnapshotUntilServerPublishes() async {
        let board = StreetLeaderboard(snapshot: [week(uri, [3, 2, 1])])
        await board.load { [week(uri, [])] }
        #expect(board.rankings.savedCodes == [uri])
        board.cityCode = uri
        board.order = .fewest
        await board.load(force: true) { [week(uri, [500, 7, 1])] }
        #expect(board.rankings.savedCodes.isEmpty && !board.failed)
        #expect(board.rankings.weeks.first?.most.first?.tickets == 500)
        #expect(board.cityCode == uri && board.order == .fewest)
        await board.load(force: true) { [] }
        #expect(board.rankings.weeks.first?.most.first?.tickets == 500 && board.failed)
    }

    @MainActor @Test func bothReportsHaveRealWeeksBeforeTheNetworkTaskStarts() {
        let board = StreetLeaderboard()
        let expected: Set<String> = [uri, "us-ny-new-york-city", "us-dc-washington"]
        #expect(board.rankings.savedCodes == expected)
        #expect(board.facts.savedCodes == expected)
        #expect(!StreetStanding.leaders(in: board.rankings.weeks, order: .most).isEmpty)
        #expect(WeeklySpotlight.highlights(for: board.facts.weeks).count == 3)
    }

    @MainActor @Test func partialPublicationKeepsIndependentWeeksAndExcludesEmptyChoices() async throws {
        // The deployed feed on Dec 15 had rankings for Syracuse alone and
        // the older schema, which lacks the facts key on every city.
        let json = """
        [
          {"code":"us-co-boulder","name":"Boulder","starts_on":null,"ends_on":null,"most":[],"fewest":[]},
          {"code":"us-ny-new-york-city","name":"NYC","starts_on":null,"ends_on":null,"most":[],"fewest":[]},
          {"code":"us-ny-syracuse","name":"Syracuse","starts_on":"2026-12-07","ends_on":"2026-12-13",
           "most":[{"street":"Walnut Pl","tickets":128,"tied_streets":1}],
           "fewest":[{"street":"Aberdeen Terr","tickets":0,"tied_streets":471}]},
          {"code":"us-dc-washington","name":"DC","starts_on":null,"ends_on":null,"most":[],"fewest":[]}
        ]
        """
        let response = try MobileAPI.decodeWeeks(Data(json.utf8))
        let saved = week("us-ny-new-york-city", [101, 50, 4])
        let dc = week("us-dc-washington", [40, 32, 1])
        var earlier = week(uri, [150, 90, 61])
        earlier.facts = [.init(kind: "restricted", tickets: 135, street: "Street 0", streetTickets: 24)]
        let board = StreetLeaderboard(snapshot: [saved, earlier, dc])
        board.cityCode = dc.code
        board.factsCityCode = uri
        await board.load { response }
        #expect(board.cityCode == dc.code && board.factsCityCode == uri)
        #expect(board.rankings.savedCodes == [saved.code, dc.code])
        #expect(board.rankings.weeks.count == 3 && board.facts.weeks.count == 1)
        #expect(board.rankings.weeks.first { $0.code == uri }?.most.first?.tickets == 128)
        #expect(board.facts.savedCodes == [uri])
        let fact = try #require(WeeklySpotlight.highlights(for: board.facts.weeks).first)
        #expect(fact.city.endsOn == earlier.endsOn)
        #expect(fact.fact.streetTickets == 24 && fact.streetTotal == 150)
        for city in board.rankings.weeks {
            for order in TicketOrder.allCases {
                #expect(!StreetStanding.leaders(in: [city], order: order).isEmpty)
            }
        }
    }

    @MainActor @Test func refreshRetainsValidBreakdownsUntilReplacementsAreReady() async throws {
        let board = StreetLeaderboard(snapshot: [])
        var initial = week(uri, [20, 5, 1])
        initial.facts = [.init(kind: "meter", tickets: 30, street: "Street 0", streetTickets: 10)]
        await board.load { [initial] }
        var next = CityStreetWeek(code: uri, name: "Syracuse", startsOn: "2026-01-03", endsOn: "2026-01-09",
                                  most: week(uri, [50, 9, 1]).most, fewest: initial.fewest)
        next.facts = [.init(kind: "unrecognized", tickets: 70, street: "Street 0", streetTickets: 30)]
        await board.load(force: true) { [next] }
        #expect(board.facts.weeks.first?.endsOn == initial.endsOn)
        #expect(board.facts.savedCodes == [uri] && board.rankings.savedCodes.isEmpty)
        next.facts = [.init(kind: "meter", tickets: 70, street: "Street 0", streetTickets: 30)]
        await board.load(force: true) { [next] }
        #expect(board.facts.savedCodes.isEmpty && board.facts.weeks.first?.endsOn == next.endsOn)
        await board.load(force: true) { [initial] }
        let item = try #require(WeeklySpotlight.highlights(for: board.facts.weeks).first)
        #expect(item.streetTotal == 50 && item.fact.streetTickets == 30)
        #expect(board.rankings.weeks.first?.endsOn == next.endsOn)
    }

    @MainActor @Test func spotlightUsesGPSRatherThanTheBundledMapOrInspectedStreet() async throws {
        let model = RiskModel(maps: OfflineMaps(index: try MapFixture.index()))
        await model.prepareCity()
        #expect(model.spotlightCityCode == nil)
        let syracuse = CLLocation(latitude: 43.0445, longitude: -76.144)
        let vienna = CLLocation(latitude: 38.90, longitude: -77.27)
        #expect(model.spotlightCity(near: syracuse) == uri)
        #expect(model.spotlightCity(near: vienna) == nil)
        let street = try #require(try StreetPreview(index: MapFixture.index(), match: StreetIndex.Example.broadway.match))
        let block = try #require(street.map.blocks.first)
        model.select(block, from: street)
        #expect(model.displayedCityCode == NYCTicketServices.code)
        #expect(model.spotlightCity(near: syracuse) == uri)
        #expect(model.spotlightCity(near: vienna) == nil)
    }

    @MainActor @Test func expandedDiscoverUsesOnlyLocalFactsAndRotatesOnPublication() {
        var city = week(uri, [9, 3])
        city.facts = [
            .init(kind: "meter", tickets: 8, street: "Street 0", streetTickets: 5),
            .init(kind: "loading", tickets: 6, street: "Street 1", streetTickets: 3)
        ]
        let newer = CityStreetWeek(code: "dc", name: "DC", startsOn: "2026-01-03", endsOn: "2026-01-09",
                                   most: city.most, fewest: city.fewest)
        let board = StreetLeaderboard(snapshot: [newer, city])
        #expect(board.spotlight(for: nil) == nil)
        #expect(board.spotlight(for: "other") == nil)
        #expect(board.spotlight(for: "dc")?.city.code == "dc")
        guard case .fact(let local)? = board.spotlight(for: uri) else {
            Issue.record("Expected a local category story")
            return
        }
        #expect(local.city.code == uri)
        city.facts?.reverse()
        let next = CityStreetWeek(code: uri, name: city.name, startsOn: newer.startsOn, endsOn: newer.endsOn,
                                  most: city.most, fewest: city.fewest, facts: city.facts)
        guard case .fact(let reordered)? = StreetLeaderboard(snapshot: [city]).spotlight(for: uri),
              case .fact(let later)? = StreetLeaderboard(snapshot: [next]).spotlight(for: uri) else {
            Issue.record("Expected a story for each published week")
            return
        }
        #expect(reordered.id == local.id)
        #expect(later.kind != local.kind)
    }

    @MainActor @Test func spotlightOpensItsOwnBreakdownAndReturnsStraightToDiscover() throws {
        var city = week(uri, [9, 3])
        city.facts = [.init(kind: "meter", tickets: 7, street: "Walnut Pl", streetTickets: 3)]
        let story = try #require(StreetLeaderboard(snapshot: [city]).spotlight(for: uri))
        let panel = PanelModel()
        panel.showSection(.discover)
        panel.discovery.factsCityCode = "dc"
        panel.discovery.cityCode = "ny"
        panel.size = .summary
        panel.openSpotlight(story)
        #expect(!panel.canGoBack)
        panel.size = .full
        panel.openSpotlight(story)
        #expect(panel.discoverPage == .facts && panel.discoverReport == nil)
        let fact = try #require(panel.selectedFact)
        #expect(fact.city.code == uri && fact.fact.streetTickets == 3)
        panel.showRankedStreet(try #require(try StreetPreview(index: MapFixture.index(), match: fact.match)))
        panel.completeBack()
        #expect(panel.selectedFact?.id == fact.id)
        panel.completeBack()
        #expect(panel.discoverPage == nil && !panel.canGoBack)
        #expect(panel.discovery.cityCode == "ny" && panel.discovery.factsCityCode == "dc")
    }

    @MainActor @Test func spotlightDoesNotMixOldFactsWithNewRankingsOrInventAStory() async throws {
        var city = week(uri, [9, 3])
        city.facts = [.init(kind: "meter", tickets: 7, street: "Street 0", streetTickets: 3)]
        let board = StreetLeaderboard(snapshot: [city])
        let next = CityStreetWeek(code: uri, name: city.name, startsOn: "2026-01-03", endsOn: "2026-01-09",
                                  most: [.init(street: "Street 0", tickets: 12, tiedStreets: 2)],
                                  fewest: city.fewest)
        await board.load { [next] }
        let story = try #require(board.spotlight(for: uri))
        guard case .ranking(let winner) = story else {
            Issue.record("Expected the newer ranking")
            return
        }
        #expect(winner.city.endsOn == next.endsOn && winner.tieCount == 2)
        let panel = PanelModel()
        panel.showSection(.discover)
        panel.size = .full
        panel.discovery.order = .fewest
        panel.openSpotlight(story)
        #expect(panel.discoverPage == .leaderboard && panel.discovery.cityCode == uri)
        #expect(panel.discovery.order == .most)
        panel.completeBack()
        #expect(!panel.canGoBack)
        var empty = week(uri, [0])
        empty.facts = [.init(kind: "meter", tickets: 1, street: "Street 0", streetTickets: 2)]
        #expect(StreetLeaderboard(snapshot: [empty]).spotlight(for: uri) == nil)
        #expect(StreetLeaderboard(snapshot: []).spotlight(for: nil) == nil)
    }

    @MainActor @Test func eachDiscoverPageOwnsItsStreetAndBackStack() throws {
        let match = StreetIndex.Match(code: uri, city: "Syracuse", name: "Walnut Pl")
        let preview = try #require(try StreetPreview(index: MapFixture.index(), match: match))
        for destination in [PanelModel.DiscoverDestination.leaderboard, .facts] {
            let panel = PanelModel()
            panel.size = .peek
            panel.showSection(.discover)
            #expect(panel.size == .summary && !panel.canGoBack)
            panel.showDiscoverPage(destination)
            #expect(panel.discoverPage == destination && panel.canGoBack)
            panel.showRankedStreet(preview)
            #expect(panel.openStreet == preview.street)
            panel.completeBack()
            #expect(panel.discoverPage == destination && panel.rankedStreet == nil)
            panel.goBack()
            #expect(panel.section == .discover && !panel.canGoBack)
            panel.showDiscoverPage(destination)
            panel.showRankedStreet(preview)
            panel.showSection(.discover)
            #expect(panel.discoverPage == nil && panel.openStreet == nil)
        }
    }

    @MainActor @Test func jokeOpensDetailsBeforeTheStreetAndBackReturnsToTheSameWeek() throws {
        var city = week(uri, [150, 90, 75])
        city.facts = [.init(kind: "restricted", tickets: 135, street: "Walnut Pl", streetTickets: 24)]
        let item = try #require(WeeklySpotlight.highlights(for: [city]).first)
        let preview = try #require(try StreetPreview(index: MapFixture.index(), match: item.match))
        let panel = PanelModel()
        panel.size = .full
        panel.showSection(.discover)
        panel.discovery.factsCityCode = uri
        panel.showDiscoverPage(.facts)
        panel.openFact(item)
        #expect(panel.size == .full && panel.openStreet == nil)
        #expect(panel.selectedFact?.id == item.id && panel.canGoBack)
        panel.showRankedStreet(preview)
        #expect(panel.openStreet == preview.street)
        panel.completeBack()
        #expect(panel.openStreet == nil && panel.selectedFact?.city.period == city.period)
        #expect(panel.selectedFact?.fact.streetTickets == 24)
        panel.goBack()
        #expect(panel.selectedFact == nil && panel.discoverPage == .facts)
        #expect(panel.discovery.factsCityCode == uri)
        panel.goBack()
        #expect(!panel.canGoBack)
    }

    @MainActor @Test func leavingDiscoverClearsDetailsAndIgnoresLateJokeTaps() throws {
        var city = week(uri, [60])
        city.facts = [.init(kind: "meter", tickets: 4, street: "Walnut Pl", streetTickets: 4)]
        let item = try #require(WeeklySpotlight.highlights(for: [city]).first)
        #expect(item.streetShare == 1 && item.dailyAverage > 0 && item.dailyAverage < 1)
        let panel = PanelModel()
        panel.showSection(.discover)
        panel.showDiscoverPage(.facts)
        panel.openFact(item)
        panel.showSection(.discover)
        #expect(panel.selectedFact == nil && panel.discoverPage == nil)
        panel.showDiscoverPage(.leaderboard)
        panel.openFact(item)
        #expect(panel.selectedFact == nil && panel.discoverPage == .leaderboard)
        panel.showDiscoverPage(.facts)
        panel.openFact(item)
        panel.returnHome()
        #expect(panel.selectedFact == nil)
    }

    @MainActor @Test func factsIncludeCitiesOffThePodiumAndPreserveBothFilters() async {
        let panel = PanelModel()
        let board = panel.discovery
        let ny = week("ny", [30, 20, 10])
        var syracuse = CityStreetWeek(code: uri, name: "Syracuse", startsOn: "2027-01-01", endsOn: "2027-01-07",
                                      most: week(uri, [3, 2, 1]).most, fewest: week(uri, [3, 2, 1]).fewest)
        syracuse.facts = [.init(kind: "meter", tickets: 3, street: "Street 0", streetTickets: 1)]
        await board.load { [ny, syracuse] }
        #expect(StreetStanding.leaders(in: board.rankings.weeks, order: .most).allSatisfy { $0.city.code == "ny" })
        #expect(WeeklySpotlight.highlights(for: board.facts.weeks).first?.city.code == uri)
        panel.showSection(.discover)
        panel.showDiscoverPage(.leaderboard)
        board.cityCode = "ny"
        board.order = .fewest
        panel.goBack()
        panel.showDiscoverPage(.facts)
        #expect(board.factsCityCode == nil)
        board.factsCityCode = uri
        panel.goBack()
        panel.showDiscoverPage(.leaderboard)
        #expect(board.cityCode == "ny" && board.order == .fewest)
        await board.load(force: true) { [ny] }
        #expect(board.cityCode == "ny" && board.factsCityCode == nil)
    }
}
