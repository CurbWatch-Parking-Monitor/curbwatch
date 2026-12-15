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

    var label: String {
        let place = switch city {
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
        return [place, state, plate, license_type ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

enum ColoradoParking {
    static let boulder = "us-co-boulder"
    static let springs = "us-co-colorado-springs"
    static let denver = "us-co-denver"
    static let sweeping = URL(string: "https://denvergov.org/Online-Services-Hub/Street-Sweeping-Schedules")!
    struct Portal: Identifiable {
        let code: String
        let city: String
        let url: URL
        var hint: String?
        var id: URL { url }
    }

    static let portals = [
        Portal(code: denver, city: "Denver", url: URL(string: "https://denvergov.org/Vehicles-Parking/Parking/Tickets-and-Towing/Pay-a-Parking-Ticket")!,
               hint: "Use a plate, VIN or citation number."),
        Portal(code: "aurora", city: "Aurora", url: URL(string: "https://www.auroragov.org/residents/park_aurora/how_to_pay_a_parking_citation")!),
        Portal(code: boulder, city: "Boulder street", url: URL(string: "https://boulder.aimsparking.com/tickets/?cmd=search")!,
               hint: "Enter the ticket number and plate in AIMS."),
        Portal(code: boulder, city: "Boulder downtown garage", url: URL(string: "https://payments.metropolis.io/")!,
               hint: "For the five city garages, choose Search by license plate and enter the plate and state in Metropolis."),
        Portal(code: springs, city: "Colorado Springs", url: URL(string: "https://www.ncourt.com/x-press/x-onlinepayments.aspx?juris=936BE52E-C56E-460D-A461-3AF6C25A19FD")!,
               hint: "Choose License Plate on the court site. Recent tickets may take five days to appear."),
        Portal(code: "fort-collins", city: "Fort Collins", url: URL(string: "https://www.fortcollins.gov/Services/Parking/Pay-Your-Parking-Ticket")!)
    ]

    enum CourtResult: String, Decodable {
        case noPayableRecords = "no_payable_records"
        case reviewRequired = "review_required"
    }

}

enum MontgomeryTicketServices {
    static let code = "us-md-montgomery-county"
    static let lookup = URL(string: "https://wmq.etimspayments.com/pbw/include/montgomery/input.jsp")!
}

enum BuffaloTicketServices {
    static let code = "us-ny-buffalo"
}

enum NYCTicketServices {
    static let code = "us-ny-new-york-city"
    static let types = ["PAS", "COM", "OMT", "OMS", "SRF", "APP", "MOT", "ORG", "IRP",
                        "TRC", "LMB", "OMR", "CMB", "MED", "SPO", "PSD", "OML"]
    static let lookup = URL(string: "https://nycserv.nyc.gov/NYCServWeb/PVO_Search.jsp")!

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

struct GarageRegistration: Encodable, Sendable {
    let plate: String
    let state: String
    let license_type: String
    var notifications_enabled = true
    let confirmed = true
    var car: AccountCar?
}

extension AccountSession {
    func checkColoradoSprings(vehicle: UUID) async throws -> ColoradoParking.CourtResult {
        struct Response: Decodable { let result: ColoradoParking.CourtResult }
        let data = try await privateRequest("vehicles/\(vehicle.uuidString.lowercased())/colorado-springs/",
                                            method: "POST", body: JSONEncoder().encode(["confirmed": true]))
        return try JSONDecoder().decode(Response.self, from: data).result
    }

    func monitorGaragePlate(_ registration: GarageRegistration, owner: Int) async throws {
        guard user?.id == owner else { throw CancellationError() }
        let data = try await privateRequest("vehicles/garage/", method: "POST",
                                            body: JSONEncoder().encode(registration))
        let saved = try JSONDecoder().decode([MonitoredVehicle].self, from: data)
        guard !saved.isEmpty, saved.allSatisfy({ vehicle in
            vehicle.plate == registration.plate && vehicle.state == registration.state &&
                (vehicle.notifications_enabled ?? true) == registration.notifications_enabled &&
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
