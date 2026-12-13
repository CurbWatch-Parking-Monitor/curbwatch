#if DEBUG
import Foundation

/// Debug builds only: sample vehicles for trying the Vehicles pages on a simulator without
/// saving anything or contacting the ticket site.
///
/// Launch with `-CWVehiclesDemo <page>`, where page is `list`, `vehicle`, `plate`, `ticket`,
/// `corner`, `add`, `scan` or `empty`, and optionally `-CWVehiclesDemoSize peek|summary|full`. The app
/// then:
/// - keeps its vehicles in a throwaway file in the temporary folder, rewritten at every launch
///   (the real `vehicles.json` is never read or written);
/// - answers every lookup and check from canned portal JSON, run through `PortalParser` like a
///   real answer, so nothing goes to mvb.syr.gov (any other plate has no tickets);
/// - opens Vehicles on that page once the city has loaded.
///
/// For example: `xcrun simctl launch <simulator> com.curbwatch.app -CWVehiclesDemo ticket -CWVehiclesDemoSize summary`.
@MainActor
enum VehiclesDemo {
    /// The page asked for at launch, or nil for a normal launch.
    static let page = UserDefaults.standard.string(forKey: "CWVehiclesDemo")

    static let carID = UUID(uuidString: "C0FFEE00-0000-4000-8000-000000000001")!
    static let plateID = UUID(uuidString: "C0FFEE00-0000-4000-8000-000000000002")!
    nonisolated static let carPlate = "DEMO101"
    nonisolated static let platePlate = "SAMPLE2"

    /// A store on a fresh throwaway file holding the sample vehicles, with a portal that only
    /// returns canned answers; nil for a normal launch.
    static func store() -> VehicleStore? {
        guard page != nil else { return nil }
        let file = URL.temporaryDirectory.appending(components: "CWVehiclesDemo", "vehicles.json")
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        if page != "empty" { write(sampleArchive(), to: file) }
        return VehicleStore(fileURL: file, portal: CannedPortal())
    }

    /// Opens Vehicles on the page asked for at launch.
    static func open(in panel: PanelModel) {
        guard let page else { return }
        switch UserDefaults.standard.string(forKey: "CWVehiclesDemoSize") {
        case "peek": panel.size = .peek
        case "full": panel.size = .full
        case "summary": panel.size = .summary
        default: break
        }
        let ticket: SavedTicket.ID? = switch page {
        case "ticket": "D1001"
        case "corner": "D1002"
        default: nil
        }
        if let ticket {
            // As you'd get there: the car's page first, then the ticket, once the panel and
            // the map have settled.
            panel.showVehicles(.vehicle(carID))
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                panel.showVehicles(.ticket(TicketRef(vehicleID: carID, number: ticket)))
            }
            return
        }
        let next: VehiclePage = switch page {
        case "vehicle": .vehicle(carID)
        case "plate": .vehicle(plateID)
        case "add": .add(newYorkDraft())
        case "scan": .scan(newYorkDraft())
        default: .list
        }
        panel.showVehicles(next)
    }

    /// A blank Add form starting on New York, as the Add button opens it.
    private static func newYorkDraft() -> VehicleDraft {
        let draft = VehicleDraft()
        draft.state = .newYork
        return draft
    }

    // MARK: Sample data

    private static func sampleArchive() -> VehicleArchive {
        let now = Date.now
        let car = Vehicle(
            id: carID, plate: carPlate, state: PlateState(code: "NY"), nickname: "My daily driver", kind: .car,
            addedAt: now.addingTimeInterval(-90 * 86_400),
            lastChecked: now.addingTimeInterval(-8 * 60), lastSuccess: now.addingTimeInterval(-8 * 60), lastError: nil
        )
        let plate = Vehicle(
            id: plateID, plate: platePlate, state: PlateState(code: "PA"), nickname: nil, kind: .plate,
            addedAt: now.addingTimeInterval(-20 * 86_400),
            lastChecked: now.addingTimeInterval(-8 * 60), lastSuccess: now.addingTimeInterval(-8 * 60), lastError: nil
        )
        func saved(_ plate: String) -> [SavedTicket] {
            tickets(for: plate).map { ticket in
                // First seen a day after it was written, or when the vehicle was added.
                let seen = max(ticket.issuedAt.map { $0.addingTimeInterval(86_400) } ?? now, car.addedAt)
                return SavedTicket(ticket, seenAt: min(seen, now))
            }
            .sorted(by: SavedTicket.listOrder)
        }
        return VehicleArchive(entries: [
            .init(vehicle: car, tickets: saved(carPlate)),
            .init(vehicle: plate, tickets: saved(platePlate)),
        ])
    }

    private static func write(_ archive: VehicleArchive, to file: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(archive) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    /// The canned tickets for `plate`, parsed from portal-shaped JSON as a real search is.
    nonisolated static func tickets(for plate: String) -> [PortalTicket] {
        let day = 86_400_000.0
        let now = Date.now.timeIntervalSince1970 * 1000
        func ms(daysAgo: Double, hour: Double) -> Int {
            // Rounded to the day, then moved to a morning or afternoon hour (UTC, so 9 or 10 AM
            // Eastern for hour 14).
            Int((now / day - daysAgo).rounded(.down) * day + hour * 3_600_000)
        }
        let body: String
        switch plate {
        case carPlate:
            body = """
            {"tickets": [
              {"ticket_number": "D1001", "plate_number": "DEMO101", "tstatusid": 96, "tstatus": "Open",
               "issue_date": {"$date": {"$numberLong": "\(ms(daysAgo: 3, hour: 14))"}},
               "location": {"locationid": 39, "description": "WAVERLY AVE"},
               "balance": {"$numberDecimal": "45.00"},
               "violation": {"amount": {"$numberDecimal": "25.00"}, "type": {"display_text": "Meter expired"}},
               "surcharges": [{"amount": {"$numberDecimal": "15.00"}}], "uplifts": [{"amount": {"$numberDecimal": "5.00"}}]},
              {"ticket_number": "D1002", "plate_number": "DEMO101", "tstatusid": 19,
               "issue_date": {"$date": {"$numberLong": "\(ms(daysAgo: 41, hour: 18.5))"}},
               "location": {"locationid": 12, "description": "S SALINA ST & E FAYETTE ST"},
               "balance": {"$numberDecimal": "0.00"},
               "violation": {"amount": {"$numberDecimal": "35.00"}, "type": {"display_text": "No parking zone"}},
               "surcharges": [{"amount": {"$numberDecimal": "15.00"}}]},
              {"ticket_number": "D1003", "plate_number": "DEMO101", "tstatusid": 12,
               "issue_date": {"$date": {"$numberLong": "\(ms(daysAgo: 77, hour: 15.25))"}},
               "location": {"locationid": 7, "description": "200 BLK OF S SALINA ST"},
               "balance": {"$numberDecimal": "0.00"},
               "violation": {"amount": {"$numberDecimal": "20.00"}, "type": {"display_text": "Overtime parking"}},
               "surcharges": []}
            ]}
            """
        case platePlate:
            body = """
            {"tickets": [
              {"ticket_number": "S2001", "plate_number": "SAMPLE2", "tstatusid": 96, "tstatus": "Open",
               "issue_date": {"$date": {"$numberLong": "\(ms(daysAgo: 9, hour: 16))"}},
               "location": {"locationid": 51, "description": "100 MARSHALL ST"},
               "balance": {"$numberDecimal": "30.00"},
               "violation": {"amount": {"$numberDecimal": "20.00"}, "type": {"display_text": "Parked in a loading zone"}},
               "surcharges": [{"amount": {"$numberDecimal": "10.00"}}]}
            ]}
            """
        default:
            body = #"{"tickets": []}"#
        }
        guard case .tickets(let raw)? = try? PortalParser.searchAnswer(from: Data(body.utf8)) else { return [] }
        return raw.compactMap { try? PortalParser.normalize($0, expectedPlate: plate) }
    }
}

/// Answers from the canned tickets after a short pause, like a quick portal; never the network.
private actor CannedPortal: TicketSearching {
    func search(plate: String) async throws -> [PortalTicket] {
        try await Task.sleep(for: .milliseconds(900))
        return VehiclesDemo.tickets(for: plate)
    }

    func lookUp(plate: String) async throws -> [PortalTicket] {
        try await search(plate: plate)
    }

    func endSession() {}
}
#endif
