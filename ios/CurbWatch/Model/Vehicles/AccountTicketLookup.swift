import Foundation

/// One-off checks use the same authenticated service as the browser. Never fall back to
/// the city site if a session expires, the server refuses a check or the phone is offline.
struct AccountTicketLookup: TicketSearching {
    @MainActor var isAvailable: Bool {
        AccountSession.shared.user != nil && AccountSession.shared.signedIn
    }

    private struct Request: Encodable {
        let plate: String
        let confirmed = true
    }

    @MainActor
    func search(plate: String) async throws -> [PortalTicket] {
        guard isAvailable, let owner = AccountSession.shared.user?.id else { throw VehicleStoreError.signInRequired }
        do {
            let data = try await AccountSession.shared.privateRequest(
                "lookup/", method: "POST", body: JSONEncoder().encode(Request(plate: plate))
            )
            try Task.checkCancellation()
            guard isAvailable, AccountSession.shared.user?.id == owner else { throw CancellationError() }
            return try Self.tickets(from: data)
        } catch let error as MobileAPI.Failure {
            if error.status == 401 { throw VehicleStoreError.signInRequired }
            throw PortalError.unavailable(status: error.status)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            if error.code == .notConnectedToInternet { throw PortalError.offline }
            throw PortalError.unavailable(status: nil)
        } catch is DecodingError {
            throw PortalError.invalidTicketData
        }
    }

    func lookUp(plate: String) async throws -> [PortalTicket] {
        try await search(plate: plate)
    }

    // CurbWatch holds the city session for the duration of a single request.
    func endSession() async {}

    private struct Result: Decodable {
        let tickets: [Ticket]
    }

    // Decode the server contract strictly, separately from the tolerant on-disk format.
    private struct Ticket: Decodable {
        let ticket_number: String
        let issued_at: String?
        let description: String
        let location_name: String
        let location_id: String
        let fine_cents: Int
        let surcharge_cents: Int
        let additional_fees_cents: Int
        let balance_cents: Int
        let status_id: StatusID?
        let status: String
    }

    private struct StatusID: Decodable {
        let value: Int?
        init(from decoder: Decoder) throws {
            let field = try decoder.singleValueContainer()
            if let number = try? field.decode(Int.self) {
                value = number
            } else {
                value = Int(try field.decode(String.self).trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }

    static func tickets(from data: Data) throws -> [PortalTicket] {
        try JSONDecoder().decode(Result.self, from: data).tickets.map { ticket in
            let number = ticket.ticket_number.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !number.isEmpty else { throw PortalError.missingTicketNumber }
            return PortalTicket(
                number: number, issuedAt: try PortalParser.issueTime(ticket.issued_at.map(JSONValue.string)),
                violation: ticket.description, locationName: ticket.location_name,
                locationID: ticket.location_id, streetKey: PortalParser.streetKey(ticket.location_name),
                fineCents: ticket.fine_cents, surchargeCents: ticket.surcharge_cents,
                additionalFeesCents: ticket.additional_fees_cents, balanceCents: ticket.balance_cents,
                statusID: ticket.status_id?.value, status: ticket.status
            )
        }
    }
}
