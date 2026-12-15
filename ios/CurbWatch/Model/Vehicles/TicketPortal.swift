import Foundation

struct MonitoredHistory: Sendable {
    let tickets: [PortalTicket]
    let lastSuccess: Date
}

protocol TicketSearching: Sendable {
    @MainActor var isAvailable: Bool { get }
    /// Nil while the first scheduled check is pending.
    func history(for vehicle: Vehicle) async throws -> MonitoredHistory?
    func endSession() async
}

#if DEBUG
extension TicketSearching {
    @MainActor var isAvailable: Bool { true }
}
#endif
