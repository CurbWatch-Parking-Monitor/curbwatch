import Foundation

// All timestamps in garage snapshots are epoch milliseconds, shared with the web client.
// Provider results have separate server-owned ticket IDs and never come from this snapshot.
private func millis(_ date: Date) -> Int { Int(date.timeIntervalSince1970 * 1000) }
private func instant(_ value: Int) -> Date { Date(timeIntervalSince1970: Double(value) / 1000) }
func accountDate(_ value: String) -> Date? {
    (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
        ?? (try? Date.ISO8601FormatStyle().parse(value))
}

struct GarageTicket: Codable, Sendable {
    let ticket_number: String
    let issued_at: String?
    let description: String
    let location_name: String?
    let location_id: String?
    let street_key: String?
    let fine_cents: Int?
    let balance_cents: Int?
    let surcharge_cents: Int?
    let additional_fees_cents: Int?
    let status_id: Int?
    let status: String
    let firstSeen: Int?
    let lastSeen: Int?

    init(_ ticket: SavedTicket) {
        ticket_number = ticket.number
        issued_at = ticket.issuedAt?.ISO8601Format(.init(includingFractionalSeconds: true))
        description = ticket.violation
        location_name = ticket.locationName
        location_id = ticket.locationID
        street_key = ticket.streetKey
        fine_cents = ticket.fineCents
        balance_cents = ticket.balanceCents
        surcharge_cents = ticket.surchargeCents
        additional_fees_cents = ticket.additionalFeesCents
        status_id = ticket.statusID
        status = ticket.status
        firstSeen = millis(ticket.firstSeenAt)
        lastSeen = millis(ticket.lastSeenAt)
    }

    func saved(fallback: Date) -> SavedTicket {
        let address = location_name ?? "Unknown location"
        let record = PortalTicket(number: ticket_number, issuedAt: issued_at.flatMap(accountDate),
                                  violation: description, locationName: address, locationID: location_id ?? "",
                                  streetKey: street_key ?? PortalParser.streetKey(address), fineCents: fine_cents ?? 0,
                                  surchargeCents: surcharge_cents ?? 0, additionalFeesCents: additional_fees_cents ?? 0,
                                  balanceCents: balance_cents ?? 0, statusID: status_id,
                                  status: PortalTicket.savedStatus(id: status_id, label: status))
        var item = SavedTicket(record, seenAt: firstSeen.map(instant) ?? fallback)
        item.lastSeenAt = lastSeen.map(instant) ?? item.firstSeenAt
        return item
    }
}

struct AccountCar: Codable, Sendable {
    var id: UUID
    var revision: Int
    var plate: String
    var state: PlateState
    var license_type: String
    var name: String
    var plate_theme: PlateTheme?
    var kind: Vehicle.Kind?
    var added: Int?
    var checked: Int?
    var success: Int?
    var error: String?
    var tickets: [GarageTicket]

    init(_ vehicle: Vehicle, state: PlateState, license: String, history: [SavedTicket], revision: Int = 1) {
        id = vehicle.id
        self.revision = revision
        plate = vehicle.plate
        self.state = state
        license_type = license
        name = vehicle.nickname ?? ""
        plate_theme = vehicle.plateTheme
        kind = vehicle.kind
        added = vehicle.addedAt == .distantPast ? nil : millis(vehicle.addedAt)
        checked = vehicle.lastChecked.map(millis)
        success = vehicle.lastSuccess.map(millis)
        error = vehicle.lastError
        tickets = history.map(GarageTicket.init)
    }

    var vehicle: Vehicle {
        Vehicle(id: id, plate: plate, state: state, plateTheme: plate_theme ?? .standard,
                nickname: Vehicle.normalizedNickname(name), kind: kind ?? .car,
                addedAt: instant(added ?? success ?? 0), lastChecked: checked.flatMap { $0 == 0 ? nil : instant($0) },
                lastSuccess: success.flatMap { $0 == 0 ? nil : instant($0) }, lastError: error)
    }
}

struct DriverPreferences: Codable, Sendable {
    var name: String?
    var email: String?
    var avatar: String?
    var plan: String?
    var classic: Bool?
    var nearby: Bool?
    var remind: Bool?
    var lead: Int?
    var ticketAlerts: Bool?
    var tourTips: [String]?

    static func contact(_ profile: DriverProfile) -> Self {
        let avatar: String = switch profile.avatar {
        case .person: "profile"
        case .icon(let icon): icon.rawValue
        case .photo(let data): "data:image/jpeg;base64," + data.base64EncodedString()
        }
        return Self(name: profile.name, email: profile.email, avatar: avatar)
    }

    var contact: DriverProfile {
        var result = DriverProfile(name: name ?? "", email: email ?? "")
        let prefix = "data:image/jpeg;base64,"
        if let avatar, avatar.hasPrefix(prefix), let data = Data(base64Encoded: String(avatar.dropFirst(prefix.count))) {
            result.avatar = .photo(data)
        } else if let avatar, let icon = ParkingIcon(rawValue: avatar) {
            result.avatar = .icon(icon)
        }
        return result
    }

    @MainActor func save() async throws {
        _ = try await AccountSession.shared.privateRequest("account-data/", method: "PUT", body: JSONEncoder().encode(self))
    }
}

struct AccountStay: Codable, Sendable {
    struct Display: Codable, Sendable {
        var blockID: Int?
        var street: String?
    }
    let client_id: UUID
    let city: String
    let block_key: String?
    let start: String
    var hours: Int
    let latitude: Double
    let longitude: Double
    let location_source: String
    var left_at: String?
    var current: Bool
    var replaces: UUID?
    var display: Display?
    var consent: Bool?
    var extend: Bool?

    init(_ session: ParkingSession, city: String, id: UUID = UUID(), street: String? = nil) {
        client_id = id
        self.city = city
        block_key = session.blockKey
        start = session.start.ISO8601Format()
        hours = session.hours
        latitude = session.latitude
        longitude = session.longitude
        location_source = session.source?.rawValue ?? "unknown"
        current = true
        display = Display(blockID: session.blockID, street: street)
    }

    var session: ParkingSession? {
        guard current, let date = accountDate(start) else { return nil }
        return ParkingSession(blockID: display?.blockID ?? -1, start: date, hours: hours,
                              latitude: latitude, longitude: longitude,
                              source: ParkingSession.Source(rawValue: location_source),
                              blockKey: block_key?.isEmpty == false ? block_key : nil)
    }

    @MainActor func save() async throws -> AccountStay {
        var payload = self
        payload.consent = true
        payload.extend = true
        let data = try await AccountSession.shared.privateRequest("parking/", method: "POST",
                                                                 body: JSONEncoder().encode(payload))
        let saved = try JSONDecoder().decode(AccountStay.self, from: data)
        guard saved.client_id == client_id else { throw URLError(.badServerResponse) }
        return saved
    }
}

struct AccountStorage: Decodable, Sendable {
    let cars: [AccountCar]
    let profile: DriverPreferences
    let current: AccountStay?
    let pushRegistered: Bool?

    @MainActor static func load() async throws -> Self {
        let data = try await AccountSession.shared.privateRequest("account-data/")
        return try JSONDecoder().decode(Self.self, from: data)
    }
}
