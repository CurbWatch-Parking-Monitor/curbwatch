import BackgroundTasks
import Foundation
import UserNotifications

/// An observed transition, saved alongside the ticket until iOS accepts the notification.
struct TicketAlert: Codable, Equatable, Sendable {
    let id: UUID
    let vehicleID: Vehicle.ID
    let number: String
    let previousStatus: String?
    let status: String

    init?(vehicleID: Vehicle.ID, previous: PortalTicket?, current: PortalTicket) {
        if let previous {
            if let from = previous.statusID, let to = current.statusID {
                guard from != to else { return nil }
            } else {
                let old = previous.status.trimmingCharacters(in: .whitespacesAndNewlines)
                let new = current.status.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !new.isEmpty, new.caseInsensitiveCompare("Unknown") != .orderedSame,
                      old.caseInsensitiveCompare(new) != .orderedSame else { return nil }
            }
        }
        id = UUID()
        self.vehicleID = vehicleID
        number = current.number
        previousStatus = previous?.status
        status = current.status
    }

    func request(for vehicle: Vehicle) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        let name = vehicle.nickname ?? String(localized: "Plate ending in \(String(vehicle.plate.suffix(3)))")
        if let previousStatus {
            content.title = String(localized: "Ticket status changed · \(name)")
            content.body = String(localized: "Ticket #\(number) changed from \(previousStatus) to \(status).")
        } else {
            content.title = String(localized: "New parking ticket · \(name)")
            content.body = String(localized: "Ticket #\(number) · \(status)")
        }
        content.threadIdentifier = "tickets.\(vehicleID.uuidString)"
        content.userInfo = ["vehicleID": vehicleID.uuidString, "ticketNumber": number]
        content.sound = .default
        return UNNotificationRequest(identifier: "ticket.\(id.uuidString)", content: content, trigger: nil)
    }

    static func destination(for request: UNNotificationRequest) -> TicketRef? {
        let info = request.content.userInfo
        guard request.identifier.hasPrefix("ticket."),
              let raw = info["vehicleID"] as? String, let id = UUID(uuidString: raw),
              let number = info["ticketNumber"] as? String else { return nil }
        return TicketRef(vehicleID: id, number: number)
    }

    /// The preview uses the same presentation path without creating a ticket or a deep link.
    static func sendTest() async throws {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Ticket alerts are on")
        content.body = String(localized: "This is a test. You'll get an alert here when CurbWatch finds a new ticket or a status change.")
        content.sound = .default
        let request = UNNotificationRequest(identifier: "ticket-preview", content: content, trigger: nil)
        try await UNUserNotificationCenter.current().add(request)
    }

    static func post(_ alert: TicketAlert, for vehicle: Vehicle) async throws {
        try await UNUserNotificationCenter.current().add(alert.request(for: vehicle))
    }
}

@MainActor
enum TicketRefresh {
    static let identifier = "com.curbwatch.app.ticket-refresh"

    /// Submitting the same identifier replaces the previous request. iOS decides when to run it.
    static func schedule(enabled: Bool) {
        guard enabled else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date.now.addingTimeInterval(VehicleStore.automaticRefreshInterval)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // Even with Background App Refresh unavailable we still check on activation.
            return
        }
    }

    static func run(in garage: VehicleStore) async {
        schedule(enabled: garage.monitorsTickets)
        guard garage.monitorsTickets else { return }
        await garage.refreshIfStale()
    }
}
