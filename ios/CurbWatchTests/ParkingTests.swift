import CoreLocation
import Foundation
import Testing
@testable import CurbWatch

@Suite struct ParkingTests {
    let timeZone = TimeZone(identifier: "America/New_York")!
    var clock: CityClock { CityClock(timeZone: timeZone) }

    /// Thursday 10 Dec 2026, in Syracuse time.
    private func thursday(_ hour: Int, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: hour, minute: minute))!
    }

    /// A one-block city where Thursday's 4 PM hour was ticketed on 16 of the last 52
    /// Thursdays (moderate), plus any other Thursday hours given.
    private func city(thursdayHours: [Int: UInt64] = [:]) -> (CityRiskMap, StreetBlock) {
        var slots = [UInt64](repeating: 0, count: 168)
        slots[3 * 24 + 16] = 0xFFFF
        for (hour, mask) in thursdayHours { slots[3 * 24 + hour] = mask }
        let line = [CLLocationCoordinate2D(latitude: 43.04, longitude: -76.13), CLLocationCoordinate2D(latitude: 43.041, longitude: -76.13)]
        let block = StreetBlock(
            id: 0, streetID: 0, streetName: "Test St", number: 100, from: "A", to: "B",
            lines: [line], ticketCount: 1, typicalFine: 30, topCategories: [], masks: slots
        )
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let map = CityRiskMap(
            city: "Test", timeZone: timeZone, weeks: 52,
            coverageStart: calendar.date(from: DateComponents(year: 2025, month: 12, day: 11))!,
            coverageEnd: calendar.date(from: DateComponents(year: 2026, month: 12, day: 9))!,
            attribution: "Test", blocks: [block], streets: [StreetEntry(id: 0, name: "Test St", blockIDs: [0])]
        )
        return (map, block)
    }

    private func session(from start: Date, hours: Int) -> ParkingSession {
        ParkingSession(blockID: 0, start: start, hours: hours, latitude: 43.04, longitude: -76.13)
    }

    @Test func lateInTheHourAdviceStillUsesTheCurrentHour() {
        let (map, block) = city()
        let now = thursday(16, 50)
        let current = map.activity(for: block, in: clock.currentHour(at: now))
        #expect(current?.ticketedDays == 16)
        #expect(current?.level == .moderate)
        #expect(map.activity(for: block, in: clock.window(startingAt: now, hours: 1))?.ticketedDays == 0)
        #expect(clock.currentHour(at: thursday(23, 59)) == HourWindow(weekday: 3, startHour: 23, hourCount: 1))
    }

    @Test func findsTheHourTicketingPicksUp() throws {
        let (map, block) = city()
        let rise = try #require(map.riskRise(for: block, from: thursday(14, 10), to: thursday(17, 10), clock: clock))
        #expect(rise.start == thursday(16))
        #expect(rise.result.level == .moderate)
        #expect(rise.result.ticketedDays == 16)
    }

    @Test func ignoresARiseInTheLastQuarterHourOfTheStay() {
        let (map, block) = city()
        #expect(map.riskRise(for: block, from: thursday(14, 10), to: thursday(16, 10), clock: clock) == nil)
    }

    @Test func noRiseWhenTheStayStartsAsBusy() {
        // Already moderate at 2 PM, so 4 PM is no change worth a warning.
        let (map, block) = city(thursdayHours: [14: 0xFFFF])
        #expect(map.riskRise(for: block, from: thursday(14, 10), to: thursday(17, 10), clock: clock) == nil)
    }

    @Test func remindsBeforeTheRiseAndAroundTheEnd() {
        let (map, block) = city()
        let reminders = ParkingReminders.make(
            for: session(from: thursday(14, 10), hours: 3), block: block, city: map, clock: clock, now: thursday(14, 10)
        )
        #expect(reminders.map(\.id) == ParkingReminders.ids)
        #expect(reminders.map(\.date) == [thursday(15, 45), thursday(16, 55), thursday(17, 10)])
    }

    @Test(arguments: ParkingReminders.Lead.allCases)
    func onlyAdvanceWarningChangesWithLead(_ lead: ParkingReminders.Lead) throws {
        let (map, block) = city()
        let stay = session(from: thursday(14, 10), hours: 3)
        let reminders = ParkingReminders.make(
            for: stay, block: block, city: map, clock: clock, now: stay.start, lead: lead
        )
        let expected = stay.end.addingTimeInterval(-TimeInterval(lead.rawValue * 60))
        #expect(reminders.map(\.date) == [thursday(15, 45), expected, stay.end])
        let warning = try #require(reminders.first { $0.id == "parking.ending" })
        #expect(warning.title.contains(String(lead.rawValue)))

        let remaining = ParkingReminders.make(
            for: stay, block: block, city: map, clock: clock, now: expected, lead: lead
        )
        #expect(remaining.map(\.id) == ["parking.ended"])
    }

    @MainActor @Test func reminderChoiceSurvivesRelaunchAndSettingsSwitch() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let parking = ParkingStore(defaults: defaults, notifications: TestNotifications()) { try ParkingHistory(inMemory: true) }
        #expect(parking.remindersOn)
        #expect(parking.reminderLead == .fifteen)
        parking.setRemindersOn(true, lead: .thirty)
        parking.setRemindersOn(false)
        let reopened = ParkingStore(defaults: defaults, notifications: TestNotifications()) { try ParkingHistory(inMemory: true) }
        #expect(!reopened.remindersOn)
        reopened.setRemindersOn(true)
        #expect(reopened.reminderLead == .thirty)
    }

    @Test func dropsRemindersThatHavePassed() {
        let (map, block) = city()
        let reminders = ParkingReminders.make(
            for: session(from: thursday(14, 10), hours: 3), block: block, city: map, clock: clock, now: thursday(16, 58)
        )
        #expect(reminders.map(\.id) == ["parking.ended"])
    }
}

@MainActor
private final class TestNotifications: ParkingNotifications {
    var permission: ParkingStore.Alerts = .denied
    var pending: [ParkingReminder] = []
    var prompts = 0
    var replacements = 0

    var bannersEnabled = false

    func status() async -> (authorization: ParkingStore.Alerts, bannersEnabled: Bool) {
        (permission, bannersEnabled)
    }

    func requestAccess() async -> Bool {
        prompts += 1
        return false
    }

    func replace(with reminders: [ParkingReminder]) {
        replacements += 1
        pending = reminders
    }
}

@MainActor
struct ParkingStoreTests {
    private func session(start: Date = .now) -> ParkingSession {
        ParkingSession(blockID: 1, start: start, hours: 2, latitude: 43, longitude: -76)
    }

    @Test func returningFromSettingsRestoresTheCurrentStayOnce() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let center = TestNotifications()
        let store = ParkingStore(defaults: defaults, notifications: center) { try ParkingHistory(inMemory: true) }
        let stay = session()
        store.park(stay)
        let reminder = ParkingReminder(id: "parking.ended", date: stay.end, title: "End", body: "")
        await store.refreshAlerts { [reminder] }
        #expect(store.alerts == .denied)
        #expect(center.pending.isEmpty)
        center.permission = .allowed
        await store.refreshAlerts { [reminder] }
        #expect(store.alerts == .allowed)
        #expect(center.pending == [reminder])
        let count = center.replacements
        #expect(!store.bannersEnabled)
        center.bannersEnabled = true
        await store.refreshAlerts { [reminder] }
        #expect(store.bannersEnabled)
        #expect(center.replacements == count)
        center.permission = .denied
        await store.refreshAlerts { [reminder] }
        #expect(center.pending.isEmpty)
        #expect(center.prompts == 0)
    }

    @Test func foregroundNeverPromptsOrRevivesDisabledExpiredOrEndedTimers() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let center = TestNotifications()
        let store = ParkingStore(defaults: defaults, notifications: center) { try ParkingHistory(inMemory: true) }
        var rebuilds = 0
        let build = { () -> [ParkingReminder] in
            rebuilds += 1
            return []
        }
        store.park(session())
        center.permission = .unknown
        await store.refreshAlerts(reminders: build)
        store.setRemindersOn(false)
        center.permission = .allowed
        await store.refreshAlerts(reminders: build)
        store.setRemindersOn(true)
        store.park(session(start: .now.addingTimeInterval(-10800)))
        center.permission = .denied
        await store.refreshAlerts(reminders: build)
        center.permission = .allowed
        await store.refreshAlerts(reminders: build)
        store.leave()
        center.permission = .denied
        await store.refreshAlerts(reminders: build)
        center.permission = .allowed
        await store.refreshAlerts(reminders: build)
        #expect(rebuilds == 0)
        #expect(center.prompts == 0)
    }

    @Test func extendingRestartingAndLeavingRetainSeparateStays() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = try ParkingHistory(inMemory: true)
        let store = ParkingStore(defaults: defaults, notifications: TestNotifications()) { history }
        var first = session(start: Date.now.addingTimeInterval(-14400))
        first.source = .blockCenter
        store.park(first)
        store.extend(byHours: 1)
        let resumed = ParkingStore(defaults: defaults, notifications: TestNotifications()) { history }
        #expect(resumed.session?.hours == 3)
        var second = session()
        second.source = .gps
        resumed.park(second)
        resumed.leave()
        #expect(resumed.session == nil)
        let records = try history.records()
        try #require(records.count == 2)
        #expect(records[0].hours == 3)
        #expect(records[0].leftAt == nil)
        #expect(records[0].locationSource == "blockCenter")
        #expect(records[1].leftAt != nil)
        #expect(records[1].session == second)
        #expect(records.allSatisfy { !$0.isCurrent })
    }

    @Test func oldTimerMigratesOnceAndLosesOnlyItsPin() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let old = session(start: Date(timeIntervalSince1970: 1_700_000_000))
        defaults.set(try JSONEncoder().encode(old), forKey: "parking.session")
        let history = try ParkingHistory(inMemory: true)
        for _ in 0..<2 {
            let restored = ParkingStore(defaults: defaults, notifications: TestNotifications()) { history }
            #expect(restored.session == nil)
            #expect(!restored.historyUnavailable)
        }
        #expect(defaults.data(forKey: "parking.session") == nil)
        let records = try history.records()
        try #require(records.count == 1)
        #expect(records[0].session == old)
        #expect(records[0].locationSource == "unknown")
        #expect(records[0].leftAt == nil)
    }

    @Test func databaseFailurePreservesTheLegacyPin() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let data = try JSONEncoder().encode(session())
        defaults.set(data, forKey: "parking.session")
        let store = ParkingStore(defaults: defaults, notifications: TestNotifications()) {
            throw CocoaError(.fileReadNoPermission)
        }
        #expect(store.historyUnavailable)
        #expect(defaults.data(forKey: "parking.session") == data)
    }
}
