import Foundation
import SwiftData

/// One explicitly saved stay. The planned end is not evidence that the driver left.
@Model
final class ParkingRecord {
    @Attribute(.unique) var id: UUID
    var start: Date
    var hours: Int
    var blockID: Int
    var blockKey: String?
    var uploadOwner: Int?
    var uploadCity: String?
    var pendingUpload: Bool = false
    var latitude: Double
    var longitude: Double
    var locationSource: String
    var leftAt: Date?
    var isCurrent: Bool

    init(_ session: ParkingSession) {
        id = UUID()
        start = session.start
        hours = session.hours
        blockID = session.blockID
        blockKey = session.blockKey
        latitude = session.latitude
        longitude = session.longitude
        locationSource = session.source?.rawValue ?? "unknown"
        isCurrent = true
    }

    var session: ParkingSession {
        ParkingSession(blockID: blockID, start: start, hours: hours, latitude: latitude,
                       longitude: longitude, source: ParkingSession.Source(rawValue: locationSource), blockKey: blockKey)
    }
}

@MainActor
final class ParkingHistory {
    private let container: ModelContainer
    private var context: ModelContext { container.mainContext }

    init(inMemory: Bool = false) throws {
        let config = ModelConfiguration("ParkingHistory", isStoredInMemoryOnly: inMemory, cloudKitDatabase: .none)
        container = try ModelContainer(for: ParkingRecord.self, configurations: config)
        context.autosaveEnabled = false
    }

    func current() throws -> ParkingRecord? {
        var query = FetchDescriptor<ParkingRecord>(predicate: #Predicate { $0.isCurrent })
        query.fetchLimit = 1
        return try context.fetch(query).first
    }

    /// Changing the active pin never deletes the previous record. Only an
    /// explicit departure sets leftAt. Restarting a timer creates a new record.
    func start(_ session: ParkingSession, city: String? = nil, owner: Int? = nil) throws {
        let previous = try current()
        previous?.isCurrent = false
        let record = ParkingRecord(session)
        if let city, let owner {
            record.uploadCity = city
            record.uploadOwner = owner
            record.pendingUpload = true
        }
        context.insert(record)
        try commit()
    }

    func update(hours: Int? = nil, leftAt: Date? = nil, dismiss: Bool = false) throws {
        guard let record = try current() else { throw CocoaError(.fileReadNoSuchFile) }
        if record.uploadOwner != nil && (hours != nil || leftAt != nil) { record.pendingUpload = true }
        if let hours { record.hours = hours }
        if let leftAt { record.leftAt = leftAt }
        if dismiss || leftAt != nil { record.isCurrent = false }
        try commit()
    }

    private func commit() throws {
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    func pending(for owner: Int) throws -> ParkingRecord? {
        let wanted: Int? = owner
        var query = FetchDescriptor<ParkingRecord>(
            predicate: #Predicate { $0.pendingUpload && $0.uploadOwner == wanted },
            sortBy: [SortDescriptor(\.start)]
        )
        query.fetchLimit = 1
        return try context.fetch(query).first
    }

    func markUploaded(_ record: ParkingRecord) throws {
        record.pendingUpload = false
        try commit()
    }

    func removeImported(_ record: ParkingRecord) throws {
        context.delete(record)
        try commit()
    }

    func records() throws -> [ParkingRecord] {
        try context.fetch(FetchDescriptor<ParkingRecord>(sortBy: [SortDescriptor(\.start)]))
    }
}

private struct ParkingPayload: Encodable {
    let client_id: UUID
    let city: String
    let block_key: String?
    let start: Date
    let hours: Int
    let latitude: Double
    let longitude: Double
    let location_source: String
    let left_at: Date?
    let consent = true
    let extend = true
}

enum ParkingUpload {
    @MainActor static func encode(_ record: ParkingRecord) throws -> Data {
        guard let city = record.uploadCity else { throw CocoaError(.fileReadCorruptFile) }
        let payload = ParkingPayload(
            client_id: record.id, city: city, block_key: record.blockKey,
            start: record.start, hours: record.hours, latitude: record.latitude,
            longitude: record.longitude, location_source: record.locationSource, left_at: record.leftAt
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(payload)
    }
}
