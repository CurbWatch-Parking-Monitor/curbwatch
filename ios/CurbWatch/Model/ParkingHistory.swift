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
    func start(_ session: ParkingSession) throws {
        let previous = try current()
        previous?.isCurrent = false
        context.insert(ParkingRecord(session))
        try commit()
    }

    func update(hours: Int? = nil, leftAt: Date? = nil, dismiss: Bool = false) throws {
        guard let record = try current() else { throw CocoaError(.fileReadNoSuchFile) }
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

    func records() throws -> [ParkingRecord] {
        try context.fetch(FetchDescriptor<ParkingRecord>(sortBy: [SortDescriptor(\.start)]))
    }
}
