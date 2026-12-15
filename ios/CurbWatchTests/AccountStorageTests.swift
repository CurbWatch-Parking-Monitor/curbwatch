import Foundation
import Testing
@testable import CurbWatch

@MainActor
@Suite struct AccountStorageTests {
    @Test func serverGarageAndSignOut() throws {
        let data = Data("""
        {"profile":{"name":"Test","nearby":true},"current":null,
        "cars":[{"id":"10000000-0000-4000-8000-000000000000","revision":1,"state":"NY","name":"One",
        "plate":"TEST1","license_type":"PAS","tickets":[{"ticket_number":"123","description":"Test",
        "status":"Due","fine_cents":1200,"balance_cents":300,"firstSeen":1000000}]}]}
        """.utf8)
        let account = try JSONDecoder().decode(AccountStorage.self, from: data)
        let garage = VehicleStore()
        #expect(garage.accountBacked)
        #expect(garage.vehicles.isEmpty)
        garage.restore(account.cars, alerts: true)
        let first = try #require(garage.vehicles.first)
        #expect(first.displayName == "One")
        #expect(garage.tickets(for: first.id).first?.record.balanceCents == 300)
        garage.restore([], alerts: false, reset: true)
        #expect(garage.vehicles.isEmpty)
        #expect(garage.ticketsByVehicle.isEmpty)
        #expect(!garage.ticketAlertsEnabled)
    }

    @Test func restoresPendingTicketFromAnOlderGarageSnapshot() throws {
        let data = Data("""
        {"ticket_number":"CASE1","description":"Test","status_id":13,
         "status":"Status 13","fine_cents":3500,"balance_cents":4000}
        """.utf8)
        let stored = try JSONDecoder().decode(GarageTicket.self, from: data)
        let ticket = stored.saved(fallback: .now)
        #expect(ticket.status == "Adjudication pending")
        #expect(ticket.balanceCents == 4000 && !ticket.isOutstanding)
    }

    @Test func activeStayAndProfileRoundTrip() throws {
        let session = ParkingSession(blockID: 37, start: Date(timeIntervalSince1970: 1600000000), hours: 2,
                                     latitude: 43, longitude: -76, source: .blockCenter, blockKey: "block")
        let stay = AccountStay(session, city: "us-ny-syracuse", street: "Main")
        let data = try JSONEncoder().encode(stay)
        let restored = try JSONDecoder().decode(AccountStay.self, from: data)
        #expect(restored.session == session)
        let parking = ParkingStore()
        #expect(parking.session == nil)
        parking.restore(restored, preferences: DriverPreferences(remind: false, lead: 10))
        #expect(parking.session == session)
        #expect(!parking.remindersOn)
        #expect(parking.reminderLead == .ten)
        let profile = DriverProfile(name: "Test", email: "example@example.org", avatar: .icon(.meter))
        #expect(DriverPreferences.contact(profile).contact == profile)
    }

    @Test func newAccountModelStartsWithoutEarlierDriverData() {
        let model = RiskModel()
        #expect(model.readyOwner == nil)
        #expect(model.garage.accountBacked)
        #expect(model.garage.vehicles.isEmpty)
        #expect(model.parking.session == nil)
        #expect(model.profile.current == DriverProfile())
        model.profile.restore(DriverProfile(name: "First driver"))
        model.parking.restore(AccountStay(ParkingSession(blockID: 1, start: .now, hours: 1,
                                                        latitude: 43, longitude: -76), city: "us-ny-syracuse"),
                              preferences: DriverPreferences(remind: false))
        model.clearAccount()
        #expect(model.profile.current == DriverProfile())
        #expect(model.parking.session == nil)
        #expect(model.parking.remindersOn)
    }
}
