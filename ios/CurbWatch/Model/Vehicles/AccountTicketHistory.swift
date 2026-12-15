import Foundation

/// Only request history belonging to an enrolled Syracuse vehicle on the current account.
struct AccountTicketHistory: TicketSearching {
    @MainActor var isAvailable: Bool {
        AccountSession.shared.user != nil && AccountSession.shared.signedIn
    }

    @MainActor
    func history(for vehicle: Vehicle) async throws -> MonitoredHistory? {
        guard isAvailable, let owner = AccountSession.shared.user?.id else { throw VehicleStoreError.signInRequired }
        do {
            let vehicles = try await AccountSession.shared.monitoredVehicles()
            guard isAvailable, owner == AccountSession.shared.user?.id else { throw CancellationError() }
            guard let registration = vehicles.first(where: {
                $0.city == "us-ny-syracuse" && $0.plate == vehicle.plate &&
                $0.state == vehicle.state?.code
            }) else { throw VehicleStoreError.notMonitored }
            guard (registration.failures ?? 0) == 0 else { throw PortalError.invalidTicketData }
            guard let value = registration.last_success else { return nil }
            let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            guard let checked = (try? fractional.parse(value)) ?? (try? Date.ISO8601FormatStyle().parse(value))
            else { throw PortalError.invalidTicketData }

            var tickets: [PortalTicket] = []
            var seen = Set<String>()
            var page = 1
            while true {
                try Task.checkCancellation()
                let data = try await AccountSession.shared.ticketPage(vehicle: registration.id, page: page)
                guard isAvailable, owner == AccountSession.shared.user?.id else { throw CancellationError() }
                let result = try Self.decodePage(data, vehicle: registration.id)
                for ticket in result.tickets {
                    guard seen.insert(ticket.number).inserted else { throw PortalError.invalidTicketData }
                    tickets.append(ticket)
                }
                if !result.hasMore {
                    guard tickets.count == result.count else { throw PortalError.invalidTicketData }
                    return MonitoredHistory(tickets: tickets, lastSuccess: checked)
                }
                guard tickets.count < result.count else { throw PortalError.invalidTicketData }
                page += 1
            }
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

    func endSession() async {}

    private struct Row: Decodable {
        let vehicle: UUID
        let number: String
        let details: Ticket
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

    static func decodePage(_ data: Data, vehicle: UUID) throws -> (tickets: [PortalTicket], hasMore: Bool, count: Int) {
        let page = try JSONDecoder().decode(AccountPage<Row>.self, from: data)
        guard !page.results.isEmpty || page.next == nil else { throw PortalError.invalidTicketData }
        let tickets = try page.results.map { row in
            let ticket = row.details
            guard row.vehicle == vehicle, row.number == ticket.ticket_number else { throw PortalError.invalidTicketData }
            let number = ticket.ticket_number.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !number.isEmpty else { throw PortalError.missingTicketNumber }
            return PortalTicket(
                number: number, issuedAt: try PortalParser.issueTime(ticket.issued_at.map(JSONValue.string)),
                violation: ticket.description, locationName: ticket.location_name,
                locationID: ticket.location_id, streetKey: PortalParser.streetKey(ticket.location_name),
                fineCents: ticket.fine_cents, surchargeCents: ticket.surcharge_cents,
                additionalFeesCents: ticket.additional_fees_cents, balanceCents: ticket.balance_cents,
                statusID: ticket.status_id?.value,
                status: PortalTicket.savedStatus(id: ticket.status_id?.value, label: ticket.status)
            )
        }
        return (tickets, page.next != nil, page.count)
    }
}
