import Foundation
import Testing
@testable import CurbWatch

@MainActor
@Suite struct AccountTicketHistoryTests {
    @Test func guestsCannotEnroll() {
        let session = Session()
        session.isAvailable = false
        let store = VehicleStore(fileURL: VehicleTestSupport.temporaryFile(), portal: session)
        #expect(throws: VehicleStoreError.signInRequired) {
            try store.validateAddition("TEST123")
        }
    }

    @MainActor private final class Session: TicketSearching {
        var isAvailable = true
        var signOutDuringRequest = false
        var result: MonitoredHistory?
        func history(for vehicle: Vehicle) async throws -> MonitoredHistory? {
            if signOutDuringRequest { isAvailable = false }
            return result
        }
        func endSession() async {}
    }

    @Test func signOutDiscardsIncomingResultsAndInvalidatesPriorChecks() async throws {
        let session = Session()
        let store = VehicleStore(fileURL: VehicleTestSupport.temporaryFile(), portal: session)
        let vehicle = try store.addEnrolled("TEST123", kind: .car, nickname: nil, state: .newYork)
        session.result = MonitoredHistory(tickets: [VehicleTestSupport.ticket("B1")], lastSuccess: .now)
        session.signOutDuringRequest = true
        #expect(await store.refresh(vehicle.id) == .cancelled)
        #expect(store.tickets(for: vehicle.id).isEmpty)
        #expect(throws: VehicleStoreError.signInRequired) {
            try store.addEnrolled("TEST456", kind: .car, nickname: nil, state: .newYork)
        }
    }

    @Test func pendingIsDistinctFromSuccessfulEmptyHistory() async throws {
        let session = Session()
        let store = VehicleStore(fileURL: VehicleTestSupport.temporaryFile(), portal: session)
        let vehicle = try store.addEnrolled("TEST123", kind: .car, nickname: nil, state: .newYork)
        #expect(await store.refresh(vehicle.id) == .pending)
        #expect(store.vehicle(vehicle.id)?.lastSuccess == nil)
        let checked = VehicleTestSupport.utc("2024-11-04T14:30:00+00:00")
        session.result = MonitoredHistory(tickets: [], lastSuccess: checked)
        #expect(await store.refresh(vehicle.id) == .checked(new: 0, updated: 0))
        #expect(store.vehicle(vehicle.id)?.lastSuccess == checked)
    }

    @Test func fullGarageRejectsNewSavesBeforeEnrolling() async throws {
        let store = VehicleStore(fileURL: VehicleTestSupport.temporaryFile(), portal: Session())
        for i in 1...5 {
            try store.addEnrolled("TEST\(i)", kind: .car, nickname: nil, state: .newYork)
        }
        let draft = VehicleDraft(plate: "TEST6")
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

    @Test func fortCollinsRequiresExplicitConsentAndRecognizedOutcome() throws {
        let consent = FortCollinsConsent(plate: "TEST", state: "CO")
        let body = try JSONEncoder().encode(consent)
        let fields = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(fields.count == 3)
        #expect(fields["plate"] as? String == "TEST")
        #expect(fields["state"] as? String == "CO")
        #expect(fields["confirmed"] as? Bool == true)

        func outcome(_ json: String) throws -> FortCollinsReply.Outcome {
            try JSONDecoder().decode(FortCollinsReply.self, from: Data(json.utf8)).result
        }
        #expect(try outcome(#"{"result":"no_vehicle_match"}"#) == .noVehicleMatch)
        #expect(try outcome(#"{"result":"review_required"}"#) == .reviewRequired)
        #expect(throws: DecodingError.self) { try outcome(#"{"result":"empty"}"#) }
        #expect(throws: DecodingError.self) { try outcome(#"{"tickets":[]}"#) }
    }

    @Test func registrationLimitsExplainWhatToDo() {
        let full = Data(#"{"code":"plate_capacity","detail":"Stop monitoring one plate."}"#.utf8)
        let rate = Data(#"{"code":"plate_add_limit","detail":"Try again in 30 minutes."}"#.utf8)
        #expect(MobileAPI.Failure(409, full).errorDescription == "Stop monitoring one plate.")
        #expect(MobileAPI.Failure(429, rate).errorDescription == "Try again in 30 minutes.")
    }

    @Test func decodesServerTicketsAndRejectsIncompleteResponses() throws {
        let id = UUID()
        let text = """
        {"count":51,"next":"page2","results":[{"vehicle":"\(id)","number":"CASE1","details":{"ticket_number":"CASE1","issued_at":"2024-11-04T14:30:00+00:00",
         "description":"Parking violation","location_name":"WAVERLY AVE","location_id":"39",
         "fine_cents":2500,"surcharge_cents":0,"additional_fees_cents":0,"balance_cents":2500,
         "status_id":"96","status":"Open"}}]}
        """
        for response in [text, text.replacingOccurrences(of: "\"96\"", with: "96")] {
            let page = try AccountTicketHistory.decodePage(Data(response.utf8), vehicle: id)
            #expect(page.hasMore)
            #expect(page.count == 51)
            let result = page.tickets
            let ticket = try #require(result.first)
            #expect(ticket.number == "CASE1")
            #expect(ticket.statusID == 96)
            #expect(ticket.balanceCents == 2500)
            #expect(ticket.issuedAt == VehicleTestSupport.utc("2024-11-04T14:30:00+00:00"))
        }
        let pending = text.replacingOccurrences(of: #""96""#, with: #""13""#)
            .replacingOccurrences(of: "Open", with: "Status 13")
        let page = try AccountTicketHistory.decodePage(Data(pending.utf8), vehicle: id)
        let ticket = try #require(page.tickets.first)
        #expect(ticket.status == "Adjudication pending" && ticket.balanceCents == 2500)
        #expect(!ticket.isOutstanding)
        #expect(throws: PortalError.invalidTicketData) {
            try AccountTicketHistory.decodePage(Data(text.utf8), vehicle: UUID())
        }
        let empty = Data(#"{"results":[],"count":0,"next":null}"#.utf8)
        #expect(try AccountTicketHistory.decodePage(empty, vehicle: id).tickets.isEmpty)
        #expect(throws: DecodingError.self) {
            try AccountTicketHistory.decodePage(Data(#"{"results":[{}],"count":1}"#.utf8), vehicle: id)
        }
    }
}
