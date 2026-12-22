import Foundation

struct MonitoredVehicle: Decodable, Identifiable {
    let id: UUID
    let plate: String
    let state: String
    let city: String
    let license_type: String?
    var notifications_enabled: Bool?
    let source_updated_at: String?
    let last_success: String?
    let failures: Int?

    var registration: String { "\(state) \(plate)" }

    var locationName: String {
        switch city {
        case NYCTicketServices.code: "NYC"
        case BuffaloTicketServices.code: "Buffalo"
        case DCTicketServices.code: "DC"
        case MontgomeryTicketServices.code: "Montgomery County, MD"
        case "us-md-prince-georges-county": "Prince George’s County, MD"
        case let code where code.hasPrefix("us-md-"):
            code.dropFirst(6).replacingOccurrences(of: "-", with: " ").capitalized + ", MD"
        case "us-ny-syracuse": "Syracuse"
        default: city
        }
    }

    var label: String {
        return [locationName, state, plate, license_type ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

enum ColoradoParking {
    static let boulder = "us-co-boulder"
    static let springs = "us-co-colorado-springs"
    static let denver = "us-co-denver"
}

enum MontgomeryTicketServices {
    static let code = "us-md-montgomery-county"
}

enum BuffaloTicketServices {
    static let code = "us-ny-buffalo"
}

enum NYCTicketServices {
    static let code = "us-ny-new-york-city"
    static let types = ["PAS", "COM", "OMT", "OMS", "SRF", "APP", "MOT", "ORG", "IRP",
                        "TRC", "LMB", "OMR", "CMB", "MED", "SPO", "PSD", "OML"]

    static func timestamp(_ value: String) -> String {
        let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        guard let date = (try? fractional.parse(value)) ?? (try? Date.ISO8601FormatStyle().parse(value))
        else { return value }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}

struct MonitoredTicket: Decodable, Identifiable {
    struct Details: Decodable {
        let description: String
        let issue_day: String?
        let issued_on: String?
        let status: String
        let balance_cents: Int?
        let fine_cents: Int?
    }
    let id: Int
    let vehicle: UUID
    let number: String
    let details: Details
}

struct AccountPage<Item: Decodable>: Decodable {
    let count: Int
    let results: [Item]
    let next: String?
}

struct FortCollinsConsent: Encodable {
    let plate: String
    let state: String
    let confirmed = true
}

struct FortCollinsReply: Decodable {
    enum Outcome: String, Decodable {
        case noVehicleMatch = "no_vehicle_match"
        case reviewRequired = "review_required"
    }
    let result: Outcome
}

struct GarageRegistration: Encodable, Sendable {
    let plate: String
    let state: String
    let license_type: String
    // Settings preserves the registration’s current alert preference.
    var notifications_enabled: Bool? = nil
    let confirmed = true
    var car: AccountCar?
}

extension AccountSession {
    func checkFortCollinsOnce(_ vehicle: MonitoredVehicle) async throws -> FortCollinsReply {
        let consent = FortCollinsConsent(plate: vehicle.plate, state: vehicle.state)
        let data = try await privateRequest(
            "vehicles/\(vehicle.id.uuidString.lowercased())/fort-collins/",
            method: "POST", body: JSONEncoder().encode(consent)
        )
        return try JSONDecoder().decode(FortCollinsReply.self, from: data)
    }

    func monitorGaragePlate(_ registration: GarageRegistration, owner: Int) async throws {
        guard user?.id == owner else { throw CancellationError() }
        let data = try await privateRequest("vehicles/garage/", method: "POST",
                                            body: JSONEncoder().encode(registration))
        let saved = try JSONDecoder().decode([MonitoredVehicle].self, from: data)
        guard !saved.isEmpty, saved.allSatisfy({ vehicle in
            vehicle.plate == registration.plate && vehicle.state == registration.state &&
                (registration.notifications_enabled == nil || registration.notifications_enabled == (vehicle.notifications_enabled ?? true)) &&
                (vehicle.city != NYCTicketServices.code || vehicle.license_type == registration.license_type)
        }) else { throw URLError(.badServerResponse) }
    }

    func setMonitoringNotifications(_ enabled: Bool, for id: UUID) async throws {
        let change = ["notifications_enabled": enabled]
        let data = try await privateRequest("vehicles/\(id.uuidString.lowercased())/", method: "PATCH",
                                            body: JSONEncoder().encode(change))
        guard try JSONDecoder().decode([String: Bool].self, from: data) == change else {
            throw URLError(.badServerResponse)
        }
    }

    func monitoredVehicles() async throws -> [MonitoredVehicle] {
        var vehicles: [MonitoredVehicle] = []
        var page = 1
        // Keep requests on the configured origin even when the server supplies a next URL.
        while true {
            let data = try await privateRequest("vehicles/", query: [URLQueryItem(name: "page", value: String(page))])
            let result = try JSONDecoder().decode(AccountPage<MonitoredVehicle>.self, from: data)
            vehicles.append(contentsOf: result.results)
            guard result.next != nil, !result.results.isEmpty else { return vehicles }
            page += 1
        }
    }

    func ticketPage(vehicle: UUID, page: Int) async throws -> Data {
        try await privateRequest("tickets/", query: [
            URLQueryItem(name: "vehicle", value: vehicle.uuidString.lowercased()),
            URLQueryItem(name: "page", value: String(page))
        ])
    }

    func monitoredTickets(vehicle: UUID, page: Int) async throws -> (tickets: [MonitoredTicket], hasMore: Bool, count: Int) {
        let data = try await ticketPage(vehicle: vehicle, page: page)
        let result = try JSONDecoder().decode(AccountPage<MonitoredTicket>.self, from: data)
        guard result.results.allSatisfy({ $0.vehicle == vehicle }) else { throw URLError(.badServerResponse) }
        return (result.results, result.next != nil, result.count)
    }
}
