import CryptoKit
import Foundation
import Observation
import SwiftData

/// Older installations shared these files across sign-ins. Read them only
/// for review. Remove a record only after the server acknowledges its owner.
@MainActor @Observable
final class LegacyImport {
    struct Selection: Identifiable {
        let entry: VehicleArchive.Entry
        var id: UUID { entry.vehicle.id }
        var selected = true
        var state: PlateState?
        var license = "PAS"
    }

    let owner: Int
    var cars: [Selection] = []
    var includeHistory = false
    var includeProfile = false
    var includePreferences = false
    private(set) var importing = false
    private(set) var error: String?
    private(set) var oldProfile: DriverProfile?
    private(set) var records: [ParkingRecord] = []
    private var history: ParkingHistory?
    private var oldTimer: ParkingSession?
    private var archive: VehicleArchive?
    private let garageURL: URL
    private let profileURL = URL.applicationSupportDirectory.appending(path: "profile.plist")
    private let defaults: UserDefaults
    private let preferenceKeys = ["mapAppearance", "preferredPreviewPlan", "onlineStreets",
                                  "parking.reminders", "parking.reminderLeadMinutes"]
    private var archiveError = false
    var stayCount: Int { records.count + (oldTimer == nil ? 0 : 1) }
    var hasPreferences: Bool {
        archive?.ticketAlertsEnabled == true || preferenceKeys.contains { defaults.object(forKey: $0) != nil }
    }
    var hasData: Bool { !cars.isEmpty || oldProfile != nil || stayCount > 0 || hasPreferences || archiveError }
    var canImport: Bool {
        let chosen = cars.filter(\.selected)
        return !importing && (!chosen.isEmpty || includeHistory || includeProfile || includePreferences)
            && chosen.allSatisfy { $0.state != nil }
    }

    init(owner: Int, garageURL: URL = VehicleStore.defaultFileURL, defaults: UserDefaults = .standard) {
        self.owner = owner
        self.garageURL = garageURL
        self.defaults = defaults
        let files = FileManager.default
        if files.fileExists(atPath: garageURL.path) {
            do {
                let counter = VehicleArchive.SkipCounter()
                let decoder = JSONDecoder()
                decoder.userInfo[VehicleArchive.skipCounterKey] = counter
                let saved = try decoder.decode(VehicleArchive.self, from: Data(contentsOf: garageURL))
                guard saved.version == VehicleArchive.currentVersion, counter.skipped == 0,
                      Set(saved.entries.map(\.vehicle.id)).count == saved.entries.count else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                archive = saved
                cars = saved.entries.map { Selection(entry: $0, state: $0.vehicle.state) }
            } catch { archiveError = true }
        }
        do {
            if files.fileExists(atPath: profileURL.path) {
                oldProfile = try PropertyListDecoder().decode(DriverProfile.self, from: Data(contentsOf: profileURL))
            }
        } catch { archiveError = true }
        do {
            if files.fileExists(atPath: ModelConfiguration("ParkingHistory", cloudKitDatabase: .none).url.path) {
                let store = try ParkingHistory()
                history = store
                records = try store.records().filter { $0.uploadOwner == nil || $0.uploadOwner == owner }
            }
            if let data = defaults.data(forKey: "parking.session") {
                oldTimer = try JSONDecoder().decode(ParkingSession.self, from: data)
            }
        } catch { archiveError = true }
        if archiveError { error = "Some earlier data could not be read. Its original copy is unchanged." }
    }

    private func checkOwner() throws {
        guard AccountSession.shared.user?.id == owner else { throw CancellationError() }
    }

    private func cleanArchive() throws {
        guard let archive else { return }
        if archive.entries.isEmpty && !archive.ticketAlertsEnabled {
            try FileManager.default.removeItem(at: garageURL)
            self.archive = nil
        } else {
            // Only unclaimed legacy records remain, never new account data.
            try JSONEncoder().encode(archive).write(to: garageURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    func transfer() async -> Bool {
        guard canImport else { return false }
        importing = true
        defer { importing = false }
        do {
            try checkOwner()
            for item in cars where item.selected {
                guard let state = item.state else { throw VehicleStoreError.stateRequired }
                let vehicle = item.entry.vehicle
                let car = AccountCar(vehicle, state: state, license: item.license, history: item.entry.tickets)
                let request = GarageRegistration(plate: vehicle.plate, state: state.code, license_type: item.license,
                                                 car: car, importing: true)
                try await AccountSession.shared.monitorGaragePlate(request, owner: owner)
                let account = try await AccountStorage.load()
                try checkOwner()
                guard account.cars.contains(where: {
                    $0.plate == car.plate && $0.state == state && $0.license_type == item.license
                        && $0.tickets.count == car.tickets.count
                }) else { throw URLError(.badServerResponse) }
                archive?.entries.removeAll { $0.vehicle.id == item.id }
                archive?.pendingAlerts.removeAll { $0.vehicleID == item.id }
                try cleanArchive()
                cars.removeAll { $0.id == item.id }
            }
            if includeHistory {
                let account = try await AccountStorage.load()
                try checkOwner()
                let copies = try AccountParking(owner: owner)
                let hadActive = records.contains { $0.isCurrent }
                for record in records {
                    let place = record.uploadCity ?? Self.city(for: record.session)
                    var stay = AccountStay(record.session, city: place, id: record.id)
                    stay.left_at = record.leftAt?.ISO8601Format()
                    stay.current = record.isCurrent && record.leftAt == nil && record.uploadOwner == nil
                        && (account.current == nil || account.current?.client_id == record.id)
                    let saved = try await stay.save()
                    try checkOwner()
                    try copies.keepImported(saved)
                    try history?.removeImported(record)
                    records.removeAll { $0 === record }
                }
                if let timer = oldTimer {
                    // The original timer predates record IDs. Derive the same key
                    // when the connection drops after the server committed the stay.
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = .sortedKeys
                    let digest = SHA256.hash(data: try encoder.encode(timer))
                    let id = digest.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
                    var stay = AccountStay(timer, city: Self.city(for: timer), id: id)
                    stay.current = (account.current == nil || account.current?.client_id == id) && !hadActive
                    let saved = try await stay.save()
                    try checkOwner()
                    try copies.keepImported(saved)
                    defaults.removeObject(forKey: "parking.session")
                    oldTimer = nil
                }
                includeHistory = false
            }
            if includeProfile, let oldProfile {
                try await DriverPreferences.contact(oldProfile).save()
                try checkOwner()
                try FileManager.default.removeItem(at: profileURL)
                self.oldProfile = nil
                includeProfile = false
            }
            if includePreferences {
                var prefs = DriverPreferences()
                if let style = defaults.string(forKey: "mapAppearance") { prefs.classic = style == "classic" }
                prefs.plan = defaults.string(forKey: "preferredPreviewPlan")?.capitalized
                prefs.nearby = defaults.object(forKey: "onlineStreets") as? Bool
                prefs.remind = defaults.object(forKey: "parking.reminders") as? Bool
                prefs.lead = defaults.object(forKey: "parking.reminderLeadMinutes") as? Int
                prefs.ticketAlerts = archive?.ticketAlertsEnabled
                try await prefs.save()
                try checkOwner()
                for key in preferenceKeys { defaults.removeObject(forKey: key) }
                archive?.ticketAlertsEnabled = false
                try cleanArchive()
                includePreferences = false
            }
            return true
        } catch {
            self.error = (error as? MobileAPI.Failure)?.errorDescription
                ?? "Import stopped. Review any remaining items and try again."
            return false
        }
    }

    private static func city(for session: ParkingSession) -> String {
        // Earlier offline timers were Syracuse. Online records without an
        // upload city can only refer to one of the three supported maps.
        if session.latitude < 40 { return DCTicketServices.code }
        if session.latitude < 42 { return NYCTicketServices.code }
        return "us-ny-syracuse"
    }
}
