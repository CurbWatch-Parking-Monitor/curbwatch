import CoreLocation
import Foundation
import Testing
@testable import CurbWatch

@Suite struct CityInsightsTests {
    let timeZone = TimeZone(identifier: "America/New_York")!
    /// Friday 10 AM.
    let friday10 = CityInsights.slot(weekday: 4, hour: 10)

    private func block(_ id: Int, street: Int, name: String, masks: [Int: UInt64]) -> StreetBlock {
        var slots = [UInt64](repeating: 0, count: 168)
        for (slot, mask) in masks { slots[slot] = mask }
        let line = [CLLocationCoordinate2D(latitude: 43.04, longitude: -76.13), CLLocationCoordinate2D(latitude: 43.041, longitude: -76.13)]
        return StreetBlock(
            id: id, streetID: street, streetName: name, number: 100 * (id + 1), from: "A", to: "B",
            lines: [line], ticketCount: 1, typicalFine: 30, topCategories: [], masks: slots
        )
    }

    private func city(_ blocks: [StreetBlock], categories: [CategoryTotal] = [], weeks: Int = 52) -> CityRiskMap {
        let streets = Dictionary(grouping: blocks, by: \.streetID)
            .sorted { $0.key < $1.key }
            .map { StreetEntry(id: $0.key, name: $0.value[0].streetName, blockIDs: $0.value.map(\.id)) }
        return CityRiskMap(
            city: "Test", timeZone: timeZone, weeks: weeks,
            coverageStart: Date(timeIntervalSince1970: 0), coverageEnd: Date(timeIntervalSince1970: 86_400 * 364),
            attribution: "Test", blocks: blocks, streets: streets, categoryTotals: categories
        )
    }

    @Test func blockWeekUsesOnlyTheChosenBlockAndHour() {
        let sundayNight = CityInsights.slot(weekday: 6, hour: 23)
        let selected = block(0, street: 0, name: "Oak St", masks: [friday10: 0b11001, sundayNight: 0b0011])
        let other = block(1, street: 0, name: "Oak St", masks: [friday10: 0b1111])
        let map = city([selected, other], weeks: 4)
        let friday = map.hourlyRisk(for: selected, at: friday10)
        #expect(friday.window == HourWindow(weekday: 4, startHour: 10, hourCount: 1))
        #expect(friday.chance == 0.5)
        #expect(map.hourlyRisk(for: selected, at: friday10 + 1).chance == 0)
        #expect(map.hourlyRisk(for: selected, at: sundayNight).ticketedDays == 2)
        #expect(map.hourlyRisk(for: selected, at: 0).ticketedDays == 0)
    }

    @Test @MainActor func exploreStartsWithCityAndRegularSearchStartsNearby() {
        let panel = PanelModel()
        panel.query = "Oak"
        panel.insightSlot = friday10
        panel.openSearch(cityFirst: true)
        #expect(panel.showsCityFirst)
        #expect(panel.size == .full)
        #expect(panel.insightSlot == nil)
        #expect(panel.query.isEmpty)
        panel.openSearch()
        #expect(!panel.showsCityFirst)
    }

    @Test func activityCountsTicketedBlockDays() {
        let insights = CityInsights(city: city([
            block(0, street: 0, name: "Oak St", masks: [friday10: 0b1011]),
            block(1, street: 1, name: "Elm St", masks: [friday10: 0b0001]),
        ]))
        #expect(insights.slotActivity[friday10] == 4)
        #expect(insights.peakActivity == 4)
        #expect(insights.intensity(at: friday10) == 1)
        #expect(insights.intensity(at: friday10 + 1) == 0)
    }

    @Test func intensityUsesASquareRootScale() {
        let insights = CityInsights(city: city([
            block(0, street: 0, name: "Oak St", masks: [friday10: 0b1111, friday10 + 1: 0b0001]),
        ]))
        #expect(insights.intensity(at: friday10 + 1) == 0.5)
    }

    @Test func datesOutsideTheCoverageAreIgnored() {
        let insights = CityInsights(city: city([
            block(0, street: 0, name: "Oak St", masks: [friday10: 0b1111_0001]),
        ], weeks: 4))
        #expect(insights.slotActivity[friday10] == 1)
        #expect(insights.busiestStreets(at: friday10).first?.ticketedDays == 1)
    }

    @Test func aStreetCountsEachDateOnceAcrossItsBlocks() {
        // Both Oak St blocks were ticketed on the most recent Friday; one also a week before.
        let insights = CityInsights(city: city([
            block(0, street: 0, name: "Oak St", masks: [friday10: 0b01]),
            block(1, street: 0, name: "Oak St", masks: [friday10: 0b11]),
        ]))
        let oak = try! #require(insights.busiestStreets(at: friday10).first)
        #expect(oak.street.name == "Oak St")
        #expect(oak.ticketedDays == 2)
        #expect(oak.comparableDays == 52)
        #expect(oak.level == .low)
    }

    @Test func busiestStreetsAreRankedThenNamedAndCapped() {
        var blocks = [
            block(0, street: 0, name: "Pine St", masks: [friday10: 0b1]),
            block(1, street: 1, name: "Ash St", masks: [friday10: 0b1]),
            block(2, street: 2, name: "Main St", masks: [friday10: 0b111]),
        ]
        for id in 3..<9 {
            blocks.append(block(id, street: id, name: "Street \(id)", masks: [friday10: 0b1]))
        }
        blocks.append(block(9, street: 9, name: "Quiet St", masks: [friday10 + 1: 0b1]))
        let busiest = CityInsights(city: city(blocks)).busiestStreets(at: friday10)
        #expect(busiest.map(\.street.name) == ["Main St", "Ash St", "Pine St", "Street 3", "Street 4"])
        #expect(busiest.count == CityInsights.streetsPerHour)
    }

    @Test func quietHoursHaveNoBusyStreets() {
        let insights = CityInsights(city: city([block(0, street: 0, name: "Oak St", masks: [:])]))
        #expect(insights.busiestStreets(at: friday10).isEmpty)
        #expect(insights.busiestStreets(at: 500).isEmpty)
        #expect(insights.intensity(at: friday10) == 0)
    }

    @Test func categoriesAreSortedWithShares() {
        let insights = CityInsights(city: city([], categories: [
            CategoryTotal(name: "Meter & time limit", count: 30),
            CategoryTotal(name: "Snow emergency", count: 0),
            CategoryTotal(name: "Odd/even side", count: 50),
            CategoryTotal(name: "Fire hydrant", count: 20),
        ]))
        #expect(insights.categories.map(\.name) == ["Odd/even side", "Meter & time limit", "Fire hydrant"])
        #expect(insights.categories.map(\.share) == [0.5, 0.3, 0.2])
    }

    @Test func snapshotTotalsEachKindAcrossBlocks() throws {
        let json = """
        {"version":1,"city":"Test","timeZone":"America/New_York","weeks":52,
         "coverageStart":"2025-12-11","coverageEnd":"2026-12-09","attribution":"Test",
         "categories":["Meter & time limit","Odd/even side","Other"],
         "streets":[{"name":"Oak St","blocks":[
           {"block":100,"from":"A","to":"B","lines":[[-76.13,43.04,-76.13,43.041]],"tickets":5,"cats":[[1,3],[0,2]]},
           {"block":200,"from":"B","to":"C","lines":[[-76.13,43.041,-76.13,43.042]],"tickets":4,"cats":[[1,4],[9,1]]}
         ]}]}
        """
        let snapshot = try JSONDecoder().decode(RiskSnapshot.self, from: Data(json.utf8))
        let map = try CityRiskMap(snapshot: snapshot)
        #expect(map.categoryTotals == [
            CategoryTotal(name: "Meter & time limit", count: 2),
            CategoryTotal(name: "Odd/even side", count: 7),
            CategoryTotal(name: "Other", count: 0),
        ])
    }

    @Test func bundledCityHasAWeekdayMorningPeak() throws {
        let insights = CityInsights(city: try CityRiskMap.loadBundled())
        let peak = try #require(insights.slotActivity.indices.max { insights.slotActivity[$0] < insights.slotActivity[$1] })
        #expect(peak / 24 < 5)  // Monday to Friday
        #expect(!insights.categories.isEmpty)
        #expect(!insights.busiestStreets(at: peak).isEmpty)
    }
}
