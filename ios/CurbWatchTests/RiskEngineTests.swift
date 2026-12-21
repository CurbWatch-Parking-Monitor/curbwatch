import CryptoKit
import CoreLocation
import Foundation
import Testing
@testable import CurbWatch

@Suite struct RiskEngineTests {
    let timeZone = TimeZone(identifier: "America/New_York")!

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    /// A one-block city whose newest complete day is Wednesday 9 Dec 2026.
    private func city(masks: [Int: UInt64], ticketCount: Int = 1, weeks: Int = 52) -> (CityRiskMap, StreetBlock) {
        var slots = [UInt64](repeating: 0, count: 168)
        for (slot, mask) in masks { slots[slot] = mask }
        let line = [CLLocationCoordinate2D(latitude: 43.04, longitude: -76.13), CLLocationCoordinate2D(latitude: 43.041, longitude: -76.13)]
        let block = StreetBlock(
            id: 0, streetID: 0, streetName: "Test St", number: 100, from: "A", to: "B",
            lines: [line], ticketCount: ticketCount, typicalFine: 30, topCategories: [], masks: slots
        )
        let map = CityRiskMap(
            city: "Test", timeZone: timeZone, weeks: weeks,
            coverageStart: date(2025, 12, 11, 0), coverageEnd: date(2026, 12, 9, 0),
            attribution: "Test", blocks: [block], streets: [StreetEntry(id: 0, name: "Test St", blockIDs: [0])]
        )
        return (map, block)
    }

    @Test func serverLevelIsIndependentOfHistoricalPercentage() {
        let (map, original) = city(masks: [:])
        // Exercise two isolated entries in the 4,200-window stream, including its last byte.
        var runs = Data()
        for offset in [(3 * 24 + 14) * 25, 4199] {
            let previous = offset == 4199 ? (3 * 24 + 14) * 25 + 1 : 0
            var zeros = offset - previous
            while zeros > 0 {
                let n = min(255, zeros)
                runs.append(contentsOf: [UInt8(n), 0])
                zeros -= n
            }
            runs.append(contentsOf: [1, 133])
        }
        let block = StreetBlock(id: 0, streetID: 0, streetName: "Waverly Ave", number: 200, from: "", to: "",
                                lines: original.lines, ticketCount: 50, typicalFine: nil, topCategories: [],
                                masks: [], windows: runs)
        #expect(map.risk(for: block, in: .init(weekday: 3, startHour: 14, hourCount: 2)).ticketedDays == 0)
        for window in [HourWindow(weekday: 3, startHour: 14, hourCount: 1),
                       HourWindow(weekday: 6, startHour: 23, hourCount: 25)] {
            let result = map.risk(for: block, in: window)
            #expect(result.level == .high)
            #expect(result.ticketedDays == 5)
            #expect(result.chance == 5.0 / 52.0)
        }
    }

    @Test func noBlockHistoryDiffersFromAnEmptyHour() {
        let window = HourWindow(weekday: 0, startHour: 9, hourCount: 1)
        let (empty, unobserved) = city(masks: [:], ticketCount: 0)
        #expect(empty.activity(for: unobserved, in: window) == nil)
        let (short, limited) = city(masks: [10: 1], weeks: 3)
        #expect(short.activity(for: limited, in: window) == nil)
        let (map, observed) = city(masks: [10: 1], weeks: 4)
        #expect(map.activity(for: observed, in: window)?.chance == 0)
    }

    @Test func coverageEndIsWednesday() {
        #expect(city(masks: [:]).0.endWeekday == 2)
    }

    @Test(arguments: [
        // (hour, minute, stay hours) -> (start hour, hour count)
        (14, 5, 1, 14, 1),   // 2:05–3:05 is mostly the 2 PM hour
        (14, 50, 1, 15, 1),  // 2:50–3:50 is mostly the 3 PM hour
        (14, 30, 2, 14, 3),  // 2:30–4:30 touches three hours by 30+ minutes
        (9, 0, 4, 9, 4),
    ])
    func stayCoversTheRightHours(hour: Int, minute: Int, stay: Int, start: Int, count: Int) {
        let window = CityClock(timeZone: timeZone).window(startingAt: date(2026, 12, 10, hour, minute), hours: stay)
        #expect(window.weekday == 3)  // Thursday
        #expect(window.startHour == start)
        #expect(window.hourCount == count)
    }

    @Test func lateStayRollsIntoTomorrow() {
        let window = CityClock(timeZone: timeZone).window(startingAt: date(2026, 12, 10, 23, 50), hours: 1)
        #expect(window == HourWindow(weekday: 4, startHour: 0, hourCount: 1))
    }

    @Test func multiHourStayCountsEachDateOnce() {
        // Thursday 2 PM and 3 PM were both ticketed on the most recent Thursday, 3 PM also a week before.
        let (map, block) = city(masks: [3 * 24 + 14: 0b01, 3 * 24 + 15: 0b11])
        let result = map.risk(for: block, in: HourWindow(weekday: 3, startHour: 14, hourCount: 2))
        #expect(result.ticketedDays == 2)
        #expect(result.comparableDays == 52)
    }

    @Test func overnightStayAlignsDatesAcrossTheWeekBoundary() {
        // Wednesday is the newest weekday, so the most recent Thursday (bit 0) is the
        // day after the *second* most recent Wednesday (bit 1).
        let wednesday11PM = 2 * 24 + 23, thursdayMidnight = 3 * 24 + 0
        let window = HourWindow(weekday: 2, startHour: 23, hourCount: 2)

        let sameNight = city(masks: [wednesday11PM: 0b10, thursdayMidnight: 0b01])
        #expect(sameNight.0.risk(for: sameNight.1, in: window).ticketedDays == 1)

        let differentNights = city(masks: [wednesday11PM: 0b01, thursdayMidnight: 0b01])
        #expect(differentNights.0.risk(for: differentNights.1, in: window).ticketedDays == 2)
    }

    @Test func overnightStayAwayFromTheBoundaryNeedsNoShift() {
        // Thursday night into Friday: both are older than Wednesday, bits line up.
        let (map, block) = city(masks: [3 * 24 + 23: 0b01, 4 * 24 + 0: 0b01])
        let result = map.risk(for: block, in: HourWindow(weekday: 3, startHour: 23, hourCount: 2))
        #expect(result.ticketedDays == 1)
    }

    @Test(arguments: [(0.0, RiskLevel.low), (0.24, .low), (0.25, .moderate), (0.59, .moderate), (0.6, .high)])
    func levelsUseBackendCutoffs(chance: Double, level: RiskLevel) {
        #expect(RiskLevel(chance: chance) == level)
    }

    @Test func matcherFindsNearestBlock() {
        let (map, _) = city(masks: [:])
        let near = map.candidates(near: CLLocationCoordinate2D(latitude: 43.0405, longitude: -76.1302), within: 75)
        #expect(near.count == 1)
        #expect((near.first?.distance ?? 99) < 20)
        #expect(map.candidates(near: CLLocationCoordinate2D(latitude: 43.05, longitude: -76.13), within: 75).isEmpty)
    }

    /// An hour's range reads "11 PM – 12 AM", never with the two dates, even across midnight.
    @Test(arguments: [9, 11, 22, 23])
    func hourRangesShowHoursOnly(hour: Int) {
        let clock = CityClock(timeZone: timeZone)
        let start = date(2026, 12, 12, hour)
        let text = clock.hourRangeText(start..<start.addingTimeInterval(3600))
        #expect(!text.contains("2026"))
        #expect(!text.contains("12/1"))
        #expect(!text.contains("Dec"))
        #expect(text.count <= 16)
    }
}
