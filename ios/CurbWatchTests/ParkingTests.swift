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

    @MainActor @Test func reminderChoiceComesFromTheAccount() {
        let parking = ParkingStore(notifications: TestNotifications())
        #expect(parking.remindersOn)
        #expect(parking.reminderLead == .fifteen)
        parking.setRemindersOn(true, lead: .thirty)
        parking.setRemindersOn(false)
        let reopened = ParkingStore(notifications: TestNotifications())
        #expect(reopened.remindersOn && reopened.reminderLead == .fifteen)
        reopened.restore(nil, preferences: DriverPreferences(remind: false, lead: 30))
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
        let center = TestNotifications()
        let store = ParkingStore(notifications: center)
        let stay = session()
        store.restore(AccountStay(stay, city: "us-ny-syracuse"), preferences: DriverPreferences())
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
        let center = TestNotifications()
        let store = ParkingStore(notifications: center)
        var rebuilds = 0
        let build = { () -> [ParkingReminder] in
            rebuilds += 1
            return []
        }
        store.restore(AccountStay(session(), city: "us-ny-syracuse"), preferences: DriverPreferences())
        center.permission = .unknown
        await store.refreshAlerts(reminders: build)
        store.setRemindersOn(false)
        center.permission = .allowed
        await store.refreshAlerts(reminders: build)
        store.setRemindersOn(true)
        store.restore(AccountStay(session(start: .now.addingTimeInterval(-10800)), city: "us-ny-syracuse"), preferences: DriverPreferences())
        center.permission = .denied
        await store.refreshAlerts(reminders: build)
        center.permission = .allowed
        await store.refreshAlerts(reminders: build)
        store.restore(nil, preferences: DriverPreferences())
        center.permission = .denied
        await store.refreshAlerts(reminders: build)
        center.permission = .allowed
        await store.refreshAlerts(reminders: build)
        #expect(rebuilds == 0)
        #expect(center.prompts == 0)
    }

    @Test func extendingRestartingAndLeavingUseConfirmedStays() async throws {
        let store = ParkingStore(signedIn: { 1 }, saveChange: { $0 }, notifications: TestNotifications())
        let first = AccountStay(session(), city: "us-ny-syracuse")
        store.restore(first, preferences: DriverPreferences(), owner: 1)
        var extended = first
        extended.hours += 1
        store.submit(extended)
        while store.writing { await Task.yield() }
        #expect(store.active?.client_id == first.client_id)
        #expect(store.session?.hours == 3)
        var second = AccountStay(session(), city: first.city)
        second.replaces = first.client_id
        store.submit(second)
        while store.writing { await Task.yield() }
        #expect(store.active?.client_id == second.client_id)
        second.current = false
        second.left_at = Date.now.ISO8601Format()
        store.submit(second)
        while store.writing { await Task.yield() }
        #expect(store.session == nil)
    }

    @Test func expiredPinDismissalDoesNotReportDeparture() async {
        let store = ParkingStore(signedIn: { 1 }, saveChange: { change in
            #expect(!change.current)
            #expect(change.left_at == nil)
            return change
        }, notifications: TestNotifications())
        let old = session(start: Date(timeIntervalSince1970: 1_700_000_000))
        store.restore(AccountStay(old, city: "us-ny-syracuse"), preferences: DriverPreferences(), owner: 1)
        store.dismissOldPin()
        while store.writing { await Task.yield() }
        #expect(store.session == nil)
    }

    @Test func failedSaveNeverBecomesAStayOnRelaunch() async {
        let store = ParkingStore(signedIn: { 1 }, saveChange: { _ in
            throw URLError(.notConnectedToInternet)
        }, notifications: TestNotifications())
        store.restore(nil, preferences: DriverPreferences(), owner: 1)
        store.submit(AccountStay(session(), city: "us-ny-syracuse"))
        while store.writing { await Task.yield() }
        #expect(store.saveNotice != nil)
        #expect(store.session == nil)
        let reopened = ParkingStore(signedIn: { 1 }, notifications: TestNotifications())
        reopened.restore(nil, preferences: DriverPreferences(), owner: 1)
        #expect(reopened.session == nil && !reopened.writing)
    }
}
