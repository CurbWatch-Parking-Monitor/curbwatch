import Foundation
import Testing
import UserNotifications
@testable import CurbWatch

@MainActor
@Suite struct TicketAlertTests {
    typealias Support = VehicleTestSupport
    let fixtures = VehicleStoreTests()

    @MainActor
    final class Inbox {
        var events: [TicketAlert] = []
        var unavailable = false

        func receive(_ alert: TicketAlert, for vehicle: Vehicle) async throws {
            #expect(alert.vehicleID == vehicle.id)
            events.append(alert)
            if unavailable { throw PortalError.offline }
        }
    }

    let inbox = Inbox()

    func open() -> VehicleStore {
        let clock = fixtures.clock
        return VehicleStore(fileURL: fixtures.file, portal: fixtures.portal, notify: inbox.receive, now: { clock.now })
    }

    @Test func existingTicketsAreABaselineAndOnlyMeaningfulChangesNotify() async throws {
        let store = open()
        var issued = Support.ticket("ABC", status: 1)
        issued.status = "Issued"
        let car = try await fixtures.addCar(store, tickets: [issued])
        #expect(!store.ticketAlertsEnabled)
        store.setTicketAlerts(true)
        let other = try await fixtures.addCar(store, plate: "OTHER2", tickets: [Support.ticket("XYZ")])
        #expect(inbox.events.isEmpty)

        issued.balanceCents += 1000
        await fixtures.portal.then(car.plate, .success([issued]))
        fixtures.clock.advance(VehicleStore.minimumRefreshInterval)
        #expect(await store.refresh(car.id) == .checked(new: 0, updated: 1))
        #expect(inbox.events.isEmpty)

        let sustained = Support.ticket("ABC", status: 16)
        let new = Support.ticket("NEW", status: 1)
        await fixtures.portal.then(car.plate, .success([sustained, new, new]))
        await fixtures.portal.then(other.plate, .success([Support.ticket("XYZ", status: 12)]))
        fixtures.clock.advance(VehicleStore.minimumRefreshInterval)
        await store.refreshAll()
        #expect(inbox.events.map(\.number) == ["ABC", "NEW", "XYZ"])
        #expect(inbox.events.map(\.vehicleID) == [car.id, car.id, other.id])
        #expect(inbox.events.map(\.previousStatus) == ["Issued", nil, "Paid in full"])
        #expect(inbox.events.map(\.status) == ["Adjudication sustained", "Status 1", "Adjudication dismissed"])
        let request = try #require(inbox.events.first).request(for: car)
        #expect(request.content.body.contains("Issued"))
        #expect(request.content.body.contains("Adjudication sustained"))
        #expect(TicketAlert.destination(for: request) == TicketRef(vehicleID: car.id, number: "ABC"))

        let reopened = open()
        #expect(reopened.ticketAlertsEnabled)
        await fixtures.portal.then(car.plate, .success([sustained, new]))
        fixtures.clock.advance(VehicleStore.minimumRefreshInterval)
        await reopened.refresh(car.id)
        #expect(inbox.events.count == 3)
    }

    @Test func staleAndManualChecksShareOneNotification() async throws {
        let store = open()
        let car = try await fixtures.addCar(store, tickets: [], nickname: nil)
        store.setTicketAlerts(true)
        await fixtures.portal.then(car.plate, .success([Support.ticket("NEW")]))
        fixtures.clock.advance(VehicleStore.automaticRefreshInterval)
        await fixtures.portal.hold()
        async let auto = store.refreshIfStale()
        await fixtures.portal.waitForCalls(2)
        async let manual = store.refreshAll()
        await fixtures.portal.release()
        _ = await (auto, manual)
        #expect(inbox.events.map(\.number) == ["NEW"])
        let request = try #require(inbox.events.first).request(for: car)
        #expect(request.trigger == nil)
        #expect(!request.content.title.contains(car.plate))
        #expect(request.content.title.contains("123"))
    }

    @Test func failedHandoffRetriesWithSameIdentifierAndNoExtraSearch() async throws {
        let store = open()
        let car = try await fixtures.addCar(store, tickets: [])
        store.setTicketAlerts(true)
        inbox.unavailable = true
        await fixtures.portal.then(car.plate, .success([Support.ticket("NEW")]))
        fixtures.clock.advance(VehicleStore.minimumRefreshInterval)
        await store.refresh(car.id)
        let first = try #require(inbox.events.first)
        inbox.unavailable = false
        await open().refreshIfStale()
        await open().refreshIfStale()
        #expect(inbox.events == [first, first])
        #expect(await fixtures.portal.calls.count == 2)
    }

    @Test func disablingOrDeletingClearsPendingAlerts() async throws {
        let store = open()
        let car = try await fixtures.addCar(store, tickets: [])
        store.setTicketAlerts(true)
        inbox.unavailable = true
        await fixtures.portal.then(car.plate, .success([Support.ticket("ONE")]))
        fixtures.clock.advance(VehicleStore.minimumRefreshInterval)
        await store.refresh(car.id)
        store.setTicketAlerts(false)
        await fixtures.portal.then(car.plate, .success([Support.ticket("TWO")]))
        fixtures.clock.advance(VehicleStore.minimumRefreshInterval)
        await store.refresh(car.id)
        #expect(!open().ticketAlertsEnabled)
        store.setTicketAlerts(true)
        await store.refreshIfStale()
        #expect(inbox.events.map(\.number) == ["ONE"])
        await fixtures.portal.then(car.plate, .success([Support.ticket("THREE")]))
        fixtures.clock.advance(VehicleStore.minimumRefreshInterval)
        await store.refresh(car.id)
        store.remove(car.id)
        let reopened = open()
        #expect(!reopened.monitorsTickets)
        #expect(reopened.ticketAlertsEnabled)
        await reopened.refreshIfStale()
        #expect(inbox.events.map(\.number) == ["ONE", "THREE"])
    }

    @Test func settingsCanOptInBeforeAddingAnyPlates() async throws {
        let store = open()
        store.setTicketAlerts(true)
        #expect(open().ticketAlertsEnabled)
        #expect(!store.monitorsTickets)
        let car = try await fixtures.addCar(store)
        #expect(store.monitorsTickets)
        #expect(inbox.events.isEmpty)
        store.remove(car.id)
        #expect(!store.monitorsTickets)
    }

    @Test func comparesLabelsWhenThePortalOmitsIDs() {
        var original = Support.ticket("ABC", status: nil)
        original.status = "Issued"
        var updated = original
        let id = UUID()
        updated.status = " issued "
        #expect(TicketAlert(vehicleID: id, previous: original, current: updated) == nil)
        updated.status = "Sustained"
        #expect(TicketAlert(vehicleID: id, previous: original, current: updated)?.previousStatus == "Issued")
        updated.status = "Unknown"
        #expect(TicketAlert(vehicleID: id, previous: original, current: updated) == nil)
    }
}
