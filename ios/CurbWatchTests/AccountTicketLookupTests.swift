import Foundation
import Testing
@testable import CurbWatch

@MainActor
@Suite struct AccountTicketLookupTests {
    @Test func guestsCannotCheckPlates() async {
        let session = Session()
        session.isAvailable = false
        let store = VehicleStore(fileURL: VehicleTestSupport.temporaryFile(), portal: session)
        await #expect(throws: VehicleStoreError.signInRequired) {
            try await store.lookUp(plate: "TEST123")
        }
        #expect(store.vehicles.isEmpty)
    }

    @MainActor private final class Session: TicketSearching {
        var isAvailable = true
        var signOutDuringRequest = false
        func search(plate: String) async throws -> [PortalTicket] {
            if signOutDuringRequest { isAvailable = false }
            return []
        }
        func lookUp(plate: String) async throws -> [PortalTicket] { try await search(plate: plate) }
        func endSession() async {}
    }

    @Test func signOutDiscardsIncomingResultsAndInvalidatesPriorChecks() async throws {
        let session = Session()
        let store = VehicleStore(fileURL: VehicleTestSupport.temporaryFile(), portal: session)
        let previous = try await store.lookUp(plate: "TEST123")
        session.signOutDuringRequest = true
        await #expect(throws: VehicleStoreError.signInRequired) {
            try await store.lookUp(plate: "TEST456")
        }
        #expect(throws: VehicleStoreError.signInRequired) {
            try store.add(previous, kind: .car, nickname: nil, state: .newYork, confirmedNoTickets: true)
        }
        #expect(store.vehicles.isEmpty)
    }

    @Test func fullGarageRejectsNewSavesBeforeEnrolling() async throws {
        let store = VehicleStore(fileURL: VehicleTestSupport.temporaryFile(), portal: Session())
        for i in 1...5 {
            let result = try await store.lookUp(plate: "TEST\(i)")
            try store.add(result, kind: .car, nickname: nil, state: .newYork, confirmedNoTickets: true)
        }
        let draft = VehicleDraft(plate: "TEST6")
        await draft.runCheck(in: store)
        draft.confirmedNoTickets = true
        await #expect(throws: VehicleStoreError.garageFull) {
            try await draft.saveAndMonitor(in: store) { _ in
                Issue.record("A full garage must not start account monitoring.")
            }
        }
        #expect(store.vehicles.count == 5)
        store.remove(try #require(store.vehicles.first).id)
        _ = try await draft.saveAndMonitor(in: store) { _ in }
        #expect(store.vehicle(withPlate: "TEST6") != nil)
    }

    @Test func registrationLimitsExplainWhatToDo() {
        let full = Data(#"{"code":"plate_capacity","detail":"Stop monitoring one plate."}"#.utf8)
        let rate = Data(#"{"code":"plate_add_limit","detail":"Try again in 30 minutes."}"#.utf8)
        #expect(MobileAPI.Failure(409, full).errorDescription == "Stop monitoring one plate.")
        #expect(MobileAPI.Failure(429, rate).errorDescription == "Try again in 30 minutes.")
    }

    @Test func decodesServerTicketsAndRejectsIncompleteResponses() throws {
        let text = """
        {"tickets":[{"ticket_number":"CASE1","issued_at":"2024-11-04T14:30:00+00:00",
         "description":"Parking violation","location_name":"WAVERLY AVE","location_id":"39",
         "fine_cents":2500,"surcharge_cents":0,"additional_fees_cents":0,"balance_cents":2500,
         "status_id":"96","status":"Open"}]}
        """
        for response in [text, text.replacingOccurrences(of: "\"96\"", with: "96")] {
            let result = try AccountTicketLookup.tickets(from: Data(response.utf8))
            let ticket = try #require(result.first)
            #expect(ticket.number == "CASE1")
            #expect(ticket.statusID == 96)
            #expect(ticket.balanceCents == 2500)
            #expect(ticket.issuedAt == VehicleTestSupport.utc("2024-11-04T14:30:00+00:00"))
        }
        #expect(try AccountTicketLookup.tickets(from: Data(#"{"tickets":[]}"#.utf8)).isEmpty)
        #expect(throws: DecodingError.self) {
            try AccountTicketLookup.tickets(from: Data(#"{"tickets":[{}]}"#.utf8))
        }
    }
}
