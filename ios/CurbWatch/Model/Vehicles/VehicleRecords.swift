import Foundation

// MARK: - Records

/// Artwork only. A theme never changes the saved jurisdiction or the lookup text.
enum PlateTheme: String, Codable, Sendable {
    case standard, virginia
}

/// A saved car or plate. Plates are unique by text (the state isn't part of it).
struct Vehicle: Identifiable, Hashable, Sendable, Codable {
    /// The web's two record kinds: a car you name, or just a plate (the web's "data plate",
    /// a quick add with the state defaulting to New York). Both are checked and counted the
    /// same way. Naming a plate-only record makes it a car.
    enum Kind: String, Hashable, Sendable, Codable, CaseIterable {
        case car
        case plate
    }

    let id: UUID
    /// Normalized: 1–10 ASCII letters or digits. Never changes after saving.
    let plate: String
    /// Reference only. Optional for a car; always set for a plate-only record.
    var state: PlateState?
    var plateTheme: PlateTheme = .standard
    /// Trimmed, at most 80 characters, nil when blank. See `normalizedNickname`.
    var nickname: String?
    var kind: Kind
    let addedAt: Date
    /// When a check last finished, successfully or not.
    var lastChecked: Date?
    /// When a check last succeeded. Set at add time from the lookup.
    var lastSuccess: Date?
    /// The last check's user-facing failure, cleared by a successful check.
    var lastError: String?

    /// The name shown everywhere: the nickname, or the plate.
    var displayName: String { nickname ?? plate }

    static let maxNicknameLength = 80

    /// Trims whitespace, cuts to 80 characters and turns blank into nil.
    static func normalizedNickname(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(maxNicknameLength))
    }
}

/// One ticket as `PortalParser.normalize` makes it from the portal's raw JSON: the backend's
/// `normalize_ticket` output, minus `raw_payload` and `time_source` (nothing raw is stored).
struct PortalTicket: Hashable, Sendable, Codable {
    /// `ticket_number`, trimmed. Unique across all saved vehicles.
    var number: String
    /// From `issue_date`; nil when the portal gave none ("Issue time unavailable").
    var issuedAt: Date?
    /// The violations' text, de-duplicated and joined with "; ", or "Parking violation".
    var violation: String
    /// `location.description`, else `location.display_text`, else "Unknown location".
    var locationName: String
    /// `location.locationid` as text, "" when missing. Stored, never used for placement.
    var locationID: String
    /// The backend's `street_key(locationName)`, kept for parity (distinct-street counts).
    var streetKey: String
    var fineCents: Int
    var surchargeCents: Int
    /// The portal's `uplifts`.
    var additionalFeesCents: Int
    var balanceCents: Int
    /// `tstatusid` as an integer (an integral number or numeric string; nil otherwise).
    var statusID: Int?
    /// The label: "Paid in full" (19), "Adjudication dismissed" (12), "Adjudication sustained"
    /// (16), else the portal's own text, "Status N" or "Unknown". See `PortalParser.status`.
    var status: String

    static let paidStatusID = 19
    static let dismissedStatusID = 12
    static let sustainedStatusID = 16

    /// Only status 19 counts as paid.
    var isPaid: Bool { statusID == Self.paidStatusID }
    var isDismissed: Bool { statusID == Self.dismissedStatusID }
    /// Owed: any balance above zero, whatever the status.
    var isOutstanding: Bool { balanceCents > 0 }
    /// Fine plus surcharges plus additional fees: what a paid ticket adds to "Total paid".
    var chargesCents: Int { fineCents + surchargeCents + additionalFeesCents }
}

/// A saved ticket: the portal's fields plus when this iPhone first and last saw it.
/// Read the portal's fields straight through it: `ticket.balanceCents`, `ticket.isPaid`.
@dynamicMemberLookup
struct SavedTicket: Identifiable, Hashable, Sendable, Codable {
    typealias ID = String

    var record: PortalTicket
    /// "First recorded here."
    var firstSeenAt: Date
    var lastSeenAt: Date

    var id: ID { record.number }

    init(_ record: PortalTicket, seenAt date: Date) {
        self.record = record
        firstSeenAt = date
        lastSeenAt = date
    }

    subscript<Value>(dynamicMember keyPath: KeyPath<PortalTicket, Value>) -> Value {
        record[keyPath: keyPath]
    }

    /// Takes a newer copy from the portal: every field is replaced and `lastSeenAt` moves
    /// on. Returns whether any field changed (the "updated" count of a check).
    mutating func update(from newer: PortalTicket, seenAt date: Date) -> Bool {
        let changed = newer != record
        record = newer
        lastSeenAt = date
        return changed
    }

    /// Newest issue time first; tickets without one last; then the most recently first seen.
    static func listOrder(_ lhs: SavedTicket, _ rhs: SavedTicket) -> Bool {
        switch (lhs.issuedAt, rhs.issuedAt) {
        case let (left?, right?) where left != right: return left > right
        case (.some, nil): return true
        case (nil, .some): return false
        default: return lhs.firstSeenAt > rhs.firstSeenAt
        }
    }
}

/// Points at one saved ticket of one vehicle.
struct TicketRef: Hashable, Sendable {
    let vehicleID: Vehicle.ID
    let number: SavedTicket.ID
}

/// What a vehicle (or all of them) adds up to. Same formulas as the backend's `/api/cars`.
struct VehicleSummary: Equatable, Sendable {
    var ticketCount = 0
    /// Σ balance of every ticket: "Balance owed".
    var balanceCents = 0
    /// Σ (fine + surcharges + additional fees) of tickets with status 19 only: "Total paid".
    /// Partial payments and paid tickets with another status are not counted; the portal
    /// doesn't itemize them.
    var totalPaidCents = 0
    var paidTicketCount = 0
    /// Tickets with a balance above zero.
    var outstandingTicketCount = 0
    /// Σ charges of every ticket, paid or not (the backend's `cost_cents`; not shown).
    var chargesCents = 0
    var newestIssuedAt: Date?

    init() {}

    init(_ tickets: some Sequence<PortalTicket>) {
        for ticket in tickets {
            ticketCount += 1
            balanceCents += ticket.balanceCents
            chargesCents += ticket.chargesCents
            if ticket.isPaid {
                totalPaidCents += ticket.chargesCents
                paidTicketCount += 1
            }
            if ticket.isOutstanding { outstandingTicketCount += 1 }
            if let issued = ticket.issuedAt, issued > (newestIssuedAt ?? .distantPast) { newestIssuedAt = issued }
        }
    }

    init(tickets: some Sequence<SavedTicket>) {
        self.init(tickets.lazy.map(\.record))
    }

    static func + (lhs: Self, rhs: Self) -> Self {
        var sum = lhs
        sum.ticketCount += rhs.ticketCount
        sum.balanceCents += rhs.balanceCents
        sum.totalPaidCents += rhs.totalPaidCents
        sum.paidTicketCount += rhs.paidTicketCount
        sum.outstandingTicketCount += rhs.outstandingTicketCount
        sum.chargesCents += rhs.chargesCents
        if let newer = rhs.newestIssuedAt, newer > (sum.newestIssuedAt ?? .distantPast) { sum.newestIssuedAt = newer }
        return sum
    }
}

/// A new plate's ticket search, before anything is saved. Saving needs a fresh one for
/// exactly that plate (not the state: the state is never sent to the portal, so changing
/// it doesn't need a second request to the city).
struct PlateLookup: Equatable, Sendable {
    /// How long a lookup can authorize a save (the backend's LOOKUP_TTL_SECONDS).
    static let lifetime: TimeInterval = 600

    let plate: String
    /// Normalized, every one naming this plate.
    let tickets: [PortalTicket]
    let checkedAt: Date

    var foundTickets: Bool { !tickets.isEmpty }
    var summary: VehicleSummary { VehicleSummary(tickets) }

    func isFresh(at now: Date) -> Bool { now.timeIntervalSince(checkedAt) <= Self.lifetime }
}

// MARK: - Saved form (migration-safe)
//
// The archive outlives app versions, so decoding is lenient: unknown keys are ignored, a
// field added later falls back to a default when an older file lacks it, and a value an older
// app can't read (a state code it doesn't know, a record kind added later) degrades to the
// nearest honest value instead of failing the whole file. Only what a record can't exist
// without is required: a vehicle's plate, a ticket's number and when it was first seen.

extension Vehicle {
    private enum Field: String, CodingKey {
        case id, plate, state, plateTheme, nickname, kind, addedAt, lastChecked, lastSuccess, lastError
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Field.self)
        let savedPlate = try fields.decode(String.self, forKey: .plate)
        guard let plate = PlateText.validated(savedPlate) else {
            throw DecodingError.dataCorruptedError(forKey: .plate, in: fields, debugDescription: "Not a license plate")
        }
        self.plate = plate
        id = (try? fields.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        state = try? fields.decodeIfPresent(PlateState.self, forKey: .state)
        plateTheme = (try? fields.decode(PlateTheme.self, forKey: .plateTheme)) ?? .standard
        nickname = Vehicle.normalizedNickname(try? fields.decodeIfPresent(String.self, forKey: .nickname))
        // A plate-only record needs its state and has no name; anything else is a car.
        let savedKind = (try? fields.decodeIfPresent(Kind.self, forKey: .kind)) ?? .car
        kind = savedKind == .plate && state != nil && nickname == nil ? .plate : .car
        addedAt = (try? fields.decodeIfPresent(Date.self, forKey: .addedAt)) ?? .distantPast
        lastChecked = try? fields.decodeIfPresent(Date.self, forKey: .lastChecked)
        lastSuccess = try? fields.decodeIfPresent(Date.self, forKey: .lastSuccess)
        lastError = try? fields.decodeIfPresent(String.self, forKey: .lastError)
    }

    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: Field.self)
        try fields.encode(id, forKey: .id)
        try fields.encode(plate, forKey: .plate)
        try fields.encodeIfPresent(state, forKey: .state)
        if plateTheme != .standard { try fields.encode(plateTheme, forKey: .plateTheme) }
        try fields.encodeIfPresent(nickname, forKey: .nickname)
        try fields.encode(kind, forKey: .kind)
        try fields.encode(addedAt, forKey: .addedAt)
        try fields.encodeIfPresent(lastChecked, forKey: .lastChecked)
        try fields.encodeIfPresent(lastSuccess, forKey: .lastSuccess)
        try fields.encodeIfPresent(lastError, forKey: .lastError)
    }
}

extension PortalTicket {
    private enum Field: String, CodingKey {
        case number, issuedAt, violation, locationName, locationID, streetKey
        case fineCents, surchargeCents, additionalFeesCents, balanceCents, statusID, status
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Field.self)
        let savedNumber = try fields.decode(String.self, forKey: .number).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !savedNumber.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .number, in: fields, debugDescription: "No ticket number")
        }
        func cents(_ key: Field) -> Int { (try? fields.decodeIfPresent(Int.self, forKey: key)) ?? 0 }
        number = savedNumber
        issuedAt = try? fields.decodeIfPresent(Date.self, forKey: .issuedAt)
        violation = (try? fields.decodeIfPresent(String.self, forKey: .violation)) ?? "Parking violation"
        locationName = (try? fields.decodeIfPresent(String.self, forKey: .locationName)) ?? "Unknown location"
        locationID = (try? fields.decodeIfPresent(String.self, forKey: .locationID)) ?? ""
        streetKey = (try? fields.decodeIfPresent(String.self, forKey: .streetKey)) ?? PortalParser.streetKey(locationName)
        fineCents = cents(.fineCents)
        surchargeCents = cents(.surchargeCents)
        additionalFeesCents = cents(.additionalFeesCents)
        balanceCents = cents(.balanceCents)
        statusID = try? fields.decodeIfPresent(Int.self, forKey: .statusID)
        status = (try? fields.decodeIfPresent(String.self, forKey: .status))
            ?? statusID.map { PortalParser.statusLabels[$0] ?? "Status \($0)" } ?? "Unknown"
    }

    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: Field.self)
        try fields.encode(number, forKey: .number)
        try fields.encodeIfPresent(issuedAt, forKey: .issuedAt)
        try fields.encode(violation, forKey: .violation)
        try fields.encode(locationName, forKey: .locationName)
        try fields.encode(locationID, forKey: .locationID)
        try fields.encode(streetKey, forKey: .streetKey)
        try fields.encode(fineCents, forKey: .fineCents)
        try fields.encode(surchargeCents, forKey: .surchargeCents)
        try fields.encode(additionalFeesCents, forKey: .additionalFeesCents)
        try fields.encode(balanceCents, forKey: .balanceCents)
        try fields.encodeIfPresent(statusID, forKey: .statusID)
        try fields.encode(status, forKey: .status)
    }
}

/// A saved ticket is one flat object: the portal's fields beside `firstSeenAt` and `lastSeenAt`.
extension SavedTicket {
    private enum Field: String, CodingKey {
        case firstSeenAt, lastSeenAt
    }

    init(from decoder: any Decoder) throws {
        let record = try PortalTicket(from: decoder)
        let fields = try decoder.container(keyedBy: Field.self)
        let first = try? fields.decodeIfPresent(Date.self, forKey: .firstSeenAt)
        let last = try? fields.decodeIfPresent(Date.self, forKey: .lastSeenAt)
        guard let seen = first ?? last else {
            throw DecodingError.keyNotFound(Field.firstSeenAt, .init(codingPath: decoder.codingPath, debugDescription: "No first-seen date"))
        }
        self.init(record, seenAt: seen)
        lastSeenAt = last ?? seen
    }

    func encode(to encoder: any Encoder) throws {
        try record.encode(to: encoder)
        var fields = encoder.container(keyedBy: Field.self)
        try fields.encode(firstSeenAt, forKey: .firstSeenAt)
        try fields.encode(lastSeenAt, forKey: .lastSeenAt)
    }
}
