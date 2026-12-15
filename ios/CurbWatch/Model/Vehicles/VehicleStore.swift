import Foundation
import Observation
import Synchronization

// MARK: - Store

/// Why the store refused something, with the message people see.
enum VehicleStoreError: Error, Equatable, Sendable, LocalizedError {
    case signInRequired
    case invalidPlate
    case garageFull
    /// Backend: "This license plate is already being tracked".
    case duplicatePlate
    /// No lookup for this exact plate. Backend: "Check this exact license plate for tickets before saving it."
    case lookupRequired
    case lookupExpired
    case noTicketsNotConfirmed
    /// A plate-only record needs its state.
    case stateRequired
    /// A ticket number already saved with another vehicle.
    /// Backend: "The ticket is already associated with another monitored car".
    case ticketOnAnotherVehicle
    case vehicleNotFound
    /// The lookup's search failed. Backend: "Could not verify this plate: <message>".
    case portal(PortalError)

    var errorDescription: String? { message }

    var message: String {
        switch self {
        case .signInRequired: String(localized: "Sign in to CurbWatch to check tickets.")
        case .invalidPlate: PlateText.problem
        case .garageFull: String(localized: "This garage holds five vehicles. Remove one from your garage to save another. Account monitoring is managed separately in Settings.")
        case .duplicatePlate: String(localized: "This license plate is already saved.")
        case .lookupRequired: String(localized: "Check this plate for tickets before saving it.")
        case .lookupExpired: String(localized: "This ticket check has expired. Check the plate again before saving.")
        case .noTicketsNotConfirmed: String(localized: "No tickets were found. Confirm that you checked the plate text before saving.")
        case .stateRequired: String(localized: "Choose the plate's state.")
        case .ticketOnAnotherVehicle: String(localized: "A ticket in this search is already saved with another vehicle.")
        case .vehicleNotFound: String(localized: "This vehicle is no longer saved.")
        case .portal(let error): String(localized: "Couldn't check this plate. \(error.message)")
        }
    }
}

/// How one vehicle's check went.
enum RefreshOutcome: Equatable, Sendable {
    /// Saved: `new` tickets first seen now, `updated` existing ones whose fields changed.
    case checked(new: Int, updated: Int)
    /// The last attempt is under `minimumRefreshInterval` old.
    case skipped
    /// Nothing saved but `lastChecked` and `lastError` (this message).
    case failed(String)
    /// Stopped before an answer; nothing recorded.
    case cancelled
}

/// How a run over several vehicles went.
struct RefreshReport: Equatable, Sendable {
    var outcomes: [Vehicle.ID: RefreshOutcome] = [:]

    var newTickets: Int {
        outcomes.values.reduce(0) { total, outcome in
            if case .checked(let new, _) = outcome { total + new } else { total }
        }
    }

    var updatedTickets: Int {
        outcomes.values.reduce(0) { total, outcome in
            if case .checked(_, let updated) = outcome { total + updated } else { total }
        }
    }

    /// The failures' messages.
    var errors: [String] {
        outcomes.values.compactMap { outcome -> String? in
            if case .failed(let text) = outcome { text } else { nil }
        }
    }

    /// "Check complete. 1 new ticket, 2 updated." / "Check complete. No changes." / the
    /// first error when nothing changed.
    var message: String {
        let changes = newTickets + updatedTickets
        if changes == 0, let error = errors.first { return error }
        guard changes > 0 else { return String(localized: "Check complete. No changes.") }
        let text = AttributedString(localized: "Check complete. ^[\(newTickets) new ticket](inflect: true), \(updatedTickets) updated.")
        return String(text.characters)
    }
}

#if DEBUG
/// File format for explicit test and demo fixtures.
struct VehicleArchive: Codable, Sendable {
    static let currentVersion = 1

    struct Entry: Codable, Sendable {
        var vehicle: Vehicle
        /// In `SavedTicket.listOrder`.
        var tickets: [SavedTicket]
    }

    var version = currentVersion
    /// In the order the vehicles were added.
    var entries: [Entry] = []
    var ticketAlertsEnabled = false
    var pendingAlerts: [TicketAlert] = []
}

// MARK: Reading the archive leniently

extension VehicleArchive {
    /// Counts the records an archive read had to skip. Put one in the decoder's `userInfo`
    /// under `skipCounterKey` to learn whether a file was read only in part.
    final class SkipCounter: Sendable {
        private let count = Mutex(0)
        var skipped: Int { count.withLock { $0 } }
        func add() { count.withLock { $0 += 1 } }
    }

    static let skipCounterKey = CodingUserInfoKey(rawValue: "VehicleArchive.skipCounter")!

    private enum Field: String, CodingKey {
        case version, entries, ticketAlertsEnabled, pendingAlerts
    }

    /// Unknown keys are ignored and a record that can't be read is skipped (and counted), so
    /// one bad record never costs the rest of the file.
    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Field.self)
        version = (try? fields.decodeIfPresent(Int.self, forKey: .version)) ?? Self.currentVersion
        ticketAlertsEnabled = (try? fields.decode(Bool.self, forKey: .ticketAlertsEnabled)) ?? false
        pendingAlerts = (try? fields.decode([Lenient<TicketAlert>].self, forKey: .pendingAlerts))?.compactMap(\.value) ?? []
        entries = (try fields.decodeIfPresent([Lenient<Entry>].self, forKey: .entries) ?? []).compactMap(\.value)
    }

    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: Field.self)
        try fields.encode(version, forKey: .version)
        try fields.encode(entries, forKey: .entries)
        if ticketAlertsEnabled { try fields.encode(true, forKey: .ticketAlertsEnabled) }
        if !pendingAlerts.isEmpty { try fields.encode(pendingAlerts, forKey: .pendingAlerts) }
    }
}

extension VehicleArchive.Entry {
    private enum Field: String, CodingKey {
        case vehicle, tickets
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Field.self)
        vehicle = try fields.decode(Vehicle.self, forKey: .vehicle)
        tickets = (try fields.decodeIfPresent([Lenient<SavedTicket>].self, forKey: .tickets) ?? []).compactMap(\.value)
    }

    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: Field.self)
        try fields.encode(vehicle, forKey: .vehicle)
        try fields.encode(tickets, forKey: .tickets)
    }
}

/// One element of a saved list: the value, or nil (counted) when it can't be read.
private struct Lenient<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: any Decoder) throws {
        do {
            value = try Value(from: decoder)
        } catch {
            value = nil
            (decoder.userInfo[VehicleArchive.skipCounterKey] as? VehicleArchive.SkipCounter)?.add()
        }
    }
}

#endif

// MARK: - Store

/// In-memory presentation of server records. Explicit file stores are reserved
/// for sample data and testing the legacy format.
@MainActor
@Observable
final class VehicleStore {
    static let garageLimit = 5
    static let minimumRefreshInterval: TimeInterval = 2 * 60
    static let automaticRefreshInterval: TimeInterval = 60 * 60

    /// In the order they were added.
    private(set) var vehicles: [Vehicle] = []
    /// Each vehicle's tickets, in `SavedTicket.listOrder`. Read through `tickets(for:)`.
    private(set) var ticketsByVehicle: [Vehicle.ID: [SavedTicket]] = [:]
    /// Vehicles being checked now or waiting their turn.
    private(set) var checking: Set<Vehicle.ID> = []
    /// A new-plate lookup is running or waiting its turn.
    private(set) var isLookingUp = false
    /// A save failed. The account view retains the last confirmed data.
    private(set) var saveFailed = false
    private(set) var ticketAlertsEnabled = false
    @ObservationIgnored private var pendingAlerts: [TicketAlert] = []
    @ObservationIgnored private var deliveringAlerts = false
    @ObservationIgnored private let notify: (TicketAlert, Vehicle) async throws -> Void

    let accountBacked: Bool
    @ObservationIgnored private var remote: [UUID: AccountCar] = [:]
    private(set) var writing = false
    #if DEBUG
    @ObservationIgnored private let fileURL: URL?
    #endif
    @ObservationIgnored private let portal: any TicketSearching
    @ObservationIgnored private let now: () -> Date

    /// False while the file exists but couldn't be opened; nothing is written until it is read.
    @ObservationIgnored private var isLoaded = false
    /// The tail of the queue of portal operations.
    @ObservationIgnored private var queueTail: Task<Void, Never>?
    /// Checks asked for and not finished, by vehicle, so a second ask joins the first.
    @ObservationIgnored private var pendingChecks: [Vehicle.ID: PendingCheck] = [:]
    @ObservationIgnored private var lookupsWaiting = 0
    /// The latest lookup this store made for each plate: only these can authorize a save.
    @ObservationIgnored private var issuedLookups: [String: PlateLookup] = [:]

    init(
        portal: any TicketSearching = AccountTicketLookup(),
        notify: @escaping (TicketAlert, Vehicle) async throws -> Void = TicketAlert.post,
        now: @escaping () -> Date = { .now }
    ) {
        self.notify = notify
        self.accountBacked = true
        self.portal = portal
        self.now = now
        self.isLoaded = true
        #if DEBUG
        self.fileURL = nil
        #endif
    }

    #if DEBUG
    /// Only test fixtures and the explicit sample-data demo have an archive.
    init(fileURL: URL, portal: any TicketSearching,
         notify: @escaping (TicketAlert, Vehicle) async throws -> Void = TicketAlert.post,
         now: @escaping () -> Date = { .now }) {
        self.notify = notify
        self.accountBacked = false
        self.fileURL = fileURL
        self.portal = portal
        self.now = now
        load()
    }
    #endif

    func restore(_ cars: [AccountCar], alerts: Bool, reset: Bool = false) {
        guard accountBacked, reset || (!writing && !isBusy) else { return }
        vehicles = []
        ticketsByVehicle = [:]
        remote = [:]
        if reset {
            pendingAlerts = []
            issuedLookups = [:]
            ticketAlertsEnabled = false
            saveFailed = false
        }
        ticketAlertsEnabled = alerts
        for car in cars { apply(car) }
    }

    func apply(_ car: AccountCar) {
        remote[car.id] = car
        if let index = vehicles.firstIndex(where: { $0.id == car.id }) {
            vehicles[index] = car.vehicle
        } else {
            vehicles.append(car.vehicle)
        }
        let fallback = car.vehicle.addedAt
        ticketsByVehicle[car.id] = car.tickets.map { $0.saved(fallback: fallback) }.sorted(by: SavedTicket.listOrder)
        saveFailed = false
    }

    private func update(_ car: AccountCar) async throws {
        let path = "garage-cars/\(car.id.uuidString.lowercased())/"
        let data = try await AccountSession.shared.privateRequest(path, method: "PUT", body: JSONEncoder().encode(car))
        let result = try JSONDecoder().decode(AccountCar.self, from: data)
        guard result.id == car.id else { throw URLError(.badServerResponse) }
        apply(result)
    }

    private func edit(_ car: AccountCar, delete: Bool = false) {
        guard !writing, let owner = AccountSession.shared.user?.id else { saveFailed = true; return }
        writing = true
        Task {
            defer { writing = false }
            guard AccountSession.shared.user?.id == owner else { return }
            do {
                if delete {
                    _ = try await AccountSession.shared.privateRequest(
                        "garage-cars/\(car.id.uuidString.lowercased())/", method: "DELETE",
                        query: [URLQueryItem(name: "revision", value: String(car.revision))])
                    remote[car.id] = nil
                    vehicles.removeAll { $0.id == car.id }
                    ticketsByVehicle[car.id] = nil
                    pendingAlerts.removeAll { $0.vehicleID == car.id }
                    saveFailed = false
                } else {
                    try await update(car)
                }
            } catch { saveFailed = true }
        }
    }

    // MARK: Reading

    func vehicle(_ id: Vehicle.ID) -> Vehicle? {
        vehicles.first { $0.id == id }
    }

    func vehicle(withPlate plate: String) -> Vehicle? {
        vehicles.first { $0.plate == plate }
    }

    func tickets(for id: Vehicle.ID) -> [SavedTicket] {
        ticketsByVehicle[id] ?? []
    }

    func ticket(_ ref: TicketRef) -> SavedTicket? {
        ticketsByVehicle[ref.vehicleID]?.first { $0.id == ref.number }
    }

    func summary(for id: Vehicle.ID) -> VehicleSummary {
        VehicleSummary(tickets: tickets(for: id))
    }

    /// Every vehicle together.
    var totals: VehicleSummary {
        VehicleSummary(tickets: ticketsByVehicle.values.joined())
    }

    func isChecking(_ id: Vehicle.ID) -> Bool { checking.contains(id) }

    /// Anything going to the portal now or queued.
    var isBusy: Bool { !checking.isEmpty || isLookingUp }

    /// The most recent successful check of any vehicle.
    var lastSuccess: Date? { vehicles.compactMap(\.lastSuccess).max() }

    // MARK: Adding

    /// Searches a new plate before saving it. Nothing is saved. Throws `.invalidPlate`,
    /// `.duplicatePlate` (checked before any request), `.portal(…)` or CancellationError.
    func lookUp(plate raw: String) async throws -> PlateLookup {
        guard portal.isAvailable else { throw VehicleStoreError.signInRequired }
        let owner = AccountSession.shared.user?.id
        loadFixtureIfNeeded()
        guard let plate = PlateText.validated(raw) else { throw VehicleStoreError.invalidPlate }
        guard vehicle(withPlate: plate) == nil else { throw VehicleStoreError.duplicatePlate }

        lookupsWaiting += 1
        isLookingUp = true
        defer {
            lookupsWaiting -= 1
            isLookingUp = lookupsWaiting > 0
        }
        let portal = portal
        let work = enqueue { () async -> Result<[PortalTicket], any Error> in
            guard !Task.isCancelled, portal.isAvailable,
                  owner == AccountSession.shared.user?.id else { return .failure(CancellationError()) }
            let result: Result<[PortalTicket], any Error>
            do {
                result = .success(try await portal.lookUp(plate: plate))
            } catch {
                result = .failure(error)
            }
            await portal.endSession()
            return result
        }
        let result = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }

        guard portal.isAvailable, owner == AccountSession.shared.user?.id else { throw VehicleStoreError.signInRequired }
        switch result {
        case .success(let tickets):
            try Task.checkCancellation()
            // Saved meanwhile, through another lookup.
            guard vehicle(withPlate: plate) == nil else { throw VehicleStoreError.duplicatePlate }
            let checkedAt = now()
            issuedLookups = issuedLookups.filter { $0.value.isFresh(at: checkedAt) }
            let lookup = PlateLookup(plate: plate, tickets: tickets, checkedAt: checkedAt)
            issuedLookups[plate] = lookup
            return lookup
        case .failure(let error):
            switch error {
            case is CancellationError: throw error
            case let error as PortalError: throw VehicleStoreError.portal(error)
            case let error as VehicleStoreError: throw error
            default: throw VehicleStoreError.portal(.unavailable(status: nil))
            }
        }
    }

    /// Check the local lookup before enrolling and again after any suspension.
    func validatedTickets(_ lookup: PlateLookup, confirmedNoTickets: Bool) throws(VehicleStoreError) -> [PortalTicket] {
        loadFixtureIfNeeded()
        guard portal.isAvailable else { throw .signInRequired }
        guard vehicle(withPlate: lookup.plate) == nil else { throw .duplicatePlate }
        guard vehicles.count < Self.garageLimit else { throw .garageFull }
        guard let issued = issuedLookups[lookup.plate], issued == lookup else { throw .lookupRequired }
        let time = now()
        guard lookup.isFresh(at: time) else { throw .lookupExpired }
        guard lookup.foundTickets || confirmedNoTickets else { throw .noTicketsNotConfirmed }
        let records = Self.distinct(lookup.tickets)
        let elsewhere = savedTicketNumbers(except: nil)
        guard !records.contains(where: { elsewhere.contains($0.number) }) else { throw .ticketOnAnotherVehicle }
        return records
    }

    /// Saves a vehicle and the lookup's tickets in one write. Needs a lookup no older than
    /// 10 minutes for this exact plate; when it found no tickets, `confirmedNoTickets`. The
    /// plate must still be new, a plate-only record needs a state, and no ticket may belong
    /// to another vehicle. `lastChecked` and `lastSuccess` are the lookup's time.
    ///
    /// The lookup must be the latest one this store made for the plate (`.lookupRequired`
    /// otherwise), as the backend only accepts lookups it recorded itself.
    @discardableResult
    func add(_ lookup: PlateLookup, kind: Vehicle.Kind, nickname: String?, state: PlateState?, confirmedNoTickets: Bool) throws(VehicleStoreError) -> Vehicle {
        loadFixtureIfNeeded()
        guard !accountBacked else { throw .lookupRequired }
        guard PlateText.validated(lookup.plate) == lookup.plate else { throw .invalidPlate }
        let name = Vehicle.normalizedNickname(nickname)
        // Naming a plate-only record makes it a car.
        let kind: Vehicle.Kind = kind == .plate && name != nil ? .car : kind
        guard kind == .car || state != nil else { throw .stateRequired }
        let records = try validatedTickets(lookup, confirmedNoTickets: confirmedNoTickets)
        let time = now()
        let vehicle = Vehicle(
            id: UUID(), plate: lookup.plate, state: state, nickname: name, kind: kind, addedAt: time,
            lastChecked: lookup.checkedAt, lastSuccess: lookup.checkedAt, lastError: nil
        )
        vehicles.append(vehicle)
        ticketsByVehicle[vehicle.id] = records.map { SavedTicket($0, seenAt: lookup.checkedAt) }.sorted(by: SavedTicket.listOrder)
        issuedLookups[lookup.plate] = nil
        saveFixtureIfNeeded()
        return vehicle
    }

    // MARK: Editing

    func setPlateTheme(_ theme: PlateTheme, for id: Vehicle.ID) {
        loadFixtureIfNeeded()
        guard let index = vehicles.firstIndex(where: { $0.id == id }),
              vehicles[index].plateTheme != theme else { return }
        if var car = remote[id] { car.plate_theme = theme; edit(car); return }
        vehicles[index].plateTheme = theme
        saveFixtureIfNeeded()
    }

    /// Sets or clears the nickname (`Vehicle.normalizedNickname`). Naming a plate-only
    /// record makes it a car.
    func rename(_ id: Vehicle.ID, to nickname: String) {
        loadFixtureIfNeeded()
        guard let index = vehicles.firstIndex(where: { $0.id == id }) else { return }
        let name = Vehicle.normalizedNickname(nickname)
        guard vehicles[index].nickname != name else { return }
        if var car = remote[id] {
            car.name = name ?? ""
            if name != nil { car.kind = .car }
            edit(car)
            return
        }
        vehicles[index].nickname = name
        if name != nil { vehicles[index].kind = .car }
        saveFixtureIfNeeded()
    }

    /// Sets the state. A plate-only record can't clear it (`.stateRequired`).
    func setState(_ state: PlateState?, for id: Vehicle.ID) throws(VehicleStoreError) {
        loadFixtureIfNeeded()
        guard let index = vehicles.firstIndex(where: { $0.id == id }) else { throw .vehicleNotFound }
        guard vehicles[index].kind == .car || state != nil else { throw .stateRequired }
        guard vehicles[index].state != state else { return }
        guard !accountBacked else { throw .stateRequired }
        vehicles[index].state = state
        saveFixtureIfNeeded()
    }

    /// Removes the vehicle and its tickets from the garage. A check of it in flight is
    /// dropped when it answers.
    func remove(_ id: Vehicle.ID) {
        loadFixtureIfNeeded()
        guard let index = vehicles.firstIndex(where: { $0.id == id }) else { return }
        if let car = remote[id] { edit(car, delete: true); return }
        vehicles.remove(at: index)
        ticketsByVehicle[id] = nil
        checking.remove(id)
        pendingAlerts.removeAll { $0.vehicleID == id }
        saveFixtureIfNeeded()
    }

    var monitorsTickets: Bool { ticketAlertsEnabled && !vehicles.isEmpty }

    func setTicketAlerts(_ enabled: Bool) {
        loadFixtureIfNeeded()
        guard isLoaded, enabled != ticketAlertsEnabled else { return }
        if accountBacked {
            let owner = AccountSession.shared.user?.id
            Task {
                guard owner != nil, owner == AccountSession.shared.user?.id else { return }
                do {
                    try await DriverPreferences(ticketAlerts: enabled).save()
                    ticketAlertsEnabled = enabled
                    if !enabled { pendingAlerts.removeAll() }
                } catch { saveFailed = true }
            }
            return
        }
        ticketAlertsEnabled = enabled
        if !enabled { pendingAlerts.removeAll() }
        saveFixtureIfNeeded()
    }

    /// A failed handoff can be retried without waiting for another status change.
    private func deliverAlerts() async {
        guard ticketAlertsEnabled, !pendingAlerts.isEmpty, !deliveringAlerts else { return }
        deliveringAlerts = true
        defer { deliveringAlerts = false }
        // Local refresh alerts honor the same per-registration choice as push delivery.
        if accountBacked {
            guard let monitors = try? await AccountSession.shared.monitoredVehicles() else { return }
            let muted = monitors.filter { $0.notifications_enabled == false }
            pendingAlerts.removeAll { alert in
                guard let car = remote[alert.vehicleID] else { return true }
                return muted.contains { $0.plate == car.plate && $0.state == car.state.code }
            }
        }
        while let alert = pendingAlerts.first, let vehicle = vehicle(alert.vehicleID) {
            do {
                try await notify(alert, vehicle)
            } catch {
                return
            }
            // The vehicle may have been removed, or alerts disabled, during delivery.
            pendingAlerts.removeAll { $0.id == alert.id }
            saveFixtureIfNeeded()
        }
    }

    // MARK: Checking

    func nextCheck(for vehicle: Vehicle) -> Date? {
        guard let last = vehicle.lastChecked ?? vehicle.lastSuccess else { return nil }
        let time = now()
        let deadline = last.addingTimeInterval(Self.minimumRefreshInterval)
        return last <= time && time < deadline ? deadline : nil
    }

    var nextGarageCheck: Date? {
        let deadlines = vehicles.compactMap { nextCheck(for: $0) }
        return deadlines.count == vehicles.count ? deadlines.min() : nil
    }

    /// Checks one vehicle (the port of the collector for one car). On success every ticket
    /// is merged, `lastChecked = lastSuccess = now`, `lastError = nil`; on failure only
    /// `lastChecked = now` and `lastError` change.
    @discardableResult
    func refresh(_ id: Vehicle.ID) async -> RefreshOutcome {
        loadFixtureIfNeeded()
        guard vehicle(id) != nil else { return .failed(VehicleStoreError.vehicleNotFound.message) }
        return await run([id]).outcomes[id] ?? .cancelled
    }

    /// Checks every vehicle in saved order, in one run.
    @discardableResult
    func refreshAll() async -> RefreshReport {
        loadFixtureIfNeeded()
        return await run(vehicles.map(\.id))
    }

    /// The automatic check when Vehicles opens or the app comes back: only vehicles whose
    /// last check (successful or not) is one hour old or more. Nil when none are.
    @discardableResult
    func refreshIfStale() async -> RefreshReport? {
        loadFixtureIfNeeded()
        let time = now()
        let stale = vehicles.filter { vehicle in
            guard let last = vehicle.lastChecked else { return true }
            let age = time.timeIntervalSince(last)
            // A check dated in the future (the clock moved back) counts as stale.
            return age >= Self.automaticRefreshInterval || age < 0
        }
        guard !stale.isEmpty else {
            await deliverAlerts()
            return nil
        }
        return await run(stale.map(\.id))
    }

    // MARK: Running checks

    /// A check asked for: queued, running, or answered. Callers who ask again join it.
    @MainActor
    private final class PendingCheck {
        private var outcome: RefreshOutcome?
        private var waiters: [CheckedContinuation<RefreshOutcome, Never>] = []

        func finish(_ outcome: RefreshOutcome) {
            self.outcome = outcome
            for waiter in waiters { waiter.resume(returning: outcome) }
            waiters.removeAll()
        }

        func value() async -> RefreshOutcome {
            if let outcome { return outcome }
            return await withCheckedContinuation { waiters.append($0) }
        }
    }

    /// Checks `ids` in order in one queued operation (one portal session), joining any that
    /// are already queued. Cancelling the caller stops the vehicles this run owns.
    private func run(_ ids: [Vehicle.ID]) async -> RefreshReport {
        var waits: [(Vehicle.ID, PendingCheck)] = []
        var owned: [(Vehicle.ID, PendingCheck)] = []
        for id in ids where !waits.contains(where: { $0.0 == id }) {
            if let pending = pendingChecks[id] {
                waits.append((id, pending))
            } else {
                let pending = PendingCheck()
                pendingChecks[id] = pending
                checking.insert(id)
                owned.append((id, pending))
                waits.append((id, pending))
            }
        }
        let work: Task<Void, Never>? = owned.isEmpty ? nil : enqueue { [self] in
            var usedPortal = false
            // Once the site itself is unreachable, the rest of the run records that failure
            // without asking again, so a lookup queued behind the run isn't kept waiting
            // through every vehicle's retries and timeouts.
            var siteDown: String?
            for (id, pending) in owned {
                let result = await check(id, siteDown: siteDown)
                usedPortal = usedPortal || result.asked
                if siteDown == nil, let error = result.siteDown { siteDown = error }
                await deliverAlerts()
                finish(id, pending, result.outcome)
            }
            if usedPortal { await portal.endSession() }
        }
        return await withTaskCancellationHandler {
            var report = RefreshReport()
            for (id, pending) in waits {
                report.outcomes[id] = await pending.value()
            }
            return report
        } onCancel: {
            work?.cancel()
        }
    }

    private func finish(_ id: Vehicle.ID, _ pending: PendingCheck, _ outcome: RefreshOutcome) {
        if pendingChecks[id] === pending {
            pendingChecks[id] = nil
            checking.remove(id)
        }
        pending.finish(outcome)
    }

    /// One vehicle's check, on its turn: the outcome, whether the portal was asked, and the
    /// failure's message when it showed the whole site is unreachable.
    ///
    /// With `siteDown` (an earlier vehicle in the same run found the site unreachable) the
    /// portal isn't asked: a vehicle that would have been checked records that same failure.
    private func check(_ id: Vehicle.ID, siteDown: String?) async -> (outcome: RefreshOutcome, asked: Bool, siteDown: String?) {
        guard !Task.isCancelled, let vehicle = vehicle(id) else { return (.cancelled, false, nil) }
        guard portal.isAvailable else { return (.cancelled, false, nil) }
        if nextCheck(for: vehicle) != nil { return (.skipped, false, nil) }
        if let siteDown {
            return (recordFailure(siteDown, for: id), false, nil)
        }
        do {
            let tickets = try await portal.search(plate: vehicle.plate)
            if accountBacked {
                guard var car = remote[id], !writing else { return (.cancelled, true, nil) }
                let old = ticketsByVehicle[id] ?? []
                let previous = Dictionary(old.map { ($0.id, $0.record) }, uniquingKeysWith: { first, _ in first })
                let oldAlerts = pendingAlerts
                let outcome = merge(tickets, into: id)
                guard case .checked = outcome else { return (outcome, true, nil) }
                let fresh = ticketsByVehicle[id] ?? []
                let stamp = Int(now().timeIntervalSince1970 * 1000)
                // Publish the change and its alerts only after the database write succeeds.
                vehicles = vehicles.map { $0.id == id ? vehicle : $0 }
                ticketsByVehicle[id] = old
                pendingAlerts = oldAlerts
                car.tickets = fresh.map(GarageTicket.init)
                car.checked = stamp
                car.success = stamp
                car.error = nil
                writing = true
                defer { writing = false }
                do {
                    try await update(car)
                    if ticketAlertsEnabled {
                        for record in Self.distinct(tickets) {
                            if let event = TicketAlert(vehicleID: id, previous: previous[record.number], current: record) {
                                pendingAlerts.append(event)
                            }
                        }
                    }
                    return (outcome, true, nil)
                } catch {
                    saveFailed = true
                    if let index = vehicles.firstIndex(where: { $0.id == id }) {
                        vehicles[index].lastChecked = now()
                    }
                    return (.failed("Couldn’t save ticket changes. Check your connection and retry."), true, nil)
                }
            }
            return (merge(tickets, into: id), true, nil)
        } catch is CancellationError {
            return (.cancelled, true, nil)
        } catch {
            let message = Self.message(for: error)
            return (recordFailure(message, for: id), true, Self.meansSiteDown(error) ? message : nil)
        }
    }

    /// Failures of the site or the connection rather than of one plate's answer: no session,
    /// HTTP errors or timeouts after the portal's retries, or no connection at all.
    private static func meansSiteDown(_ error: any Error) -> Bool {
        switch error as? PortalError {
        case .noSessionToken, .unavailable, .offline: true
        default: false
        }
    }

    /// Saves a successful check: every ticket merged by number, nothing deleted.
    private func merge(_ records: [PortalTicket], into id: Vehicle.ID) -> RefreshOutcome {
        // Removed while the portal answered: the answer is dropped.
        guard let index = vehicles.firstIndex(where: { $0.id == id }) else { return .cancelled }
        let records = Self.distinct(records)
        let elsewhere = savedTicketNumbers(except: id)
        if records.contains(where: { elsewhere.contains($0.number) }) {
            return recordFailure(VehicleStoreError.ticketOnAnotherVehicle.message, for: id)
        }
        let time = now()
        var tickets = ticketsByVehicle[id] ?? []
        var positions = Dictionary(tickets.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        var new = 0
        var updated = 0
        for record in records {
            let previous = positions[record.number].map { tickets[$0].record }
            if ticketAlertsEnabled, let alert = TicketAlert(vehicleID: id, previous: previous, current: record) {
                pendingAlerts.append(alert)
            }
            if let position = positions[record.number] {
                if tickets[position].update(from: record, seenAt: time) { updated += 1 }
            } else {
                positions[record.number] = tickets.count
                tickets.append(SavedTicket(record, seenAt: time))
                new += 1
            }
        }
        ticketsByVehicle[id] = tickets.sorted(by: SavedTicket.listOrder)
        vehicles[index].lastChecked = time
        vehicles[index].lastSuccess = time
        vehicles[index].lastError = nil
        saveFixtureIfNeeded()
        return .checked(new: new, updated: updated)
    }

    private func recordFailure(_ message: String, for id: Vehicle.ID) -> RefreshOutcome {
        guard let index = vehicles.firstIndex(where: { $0.id == id }) else { return .cancelled }
        if var car = remote[id] {
            vehicles[index].lastChecked = now()
            car.checked = Int(now().timeIntervalSince1970 * 1000)
            car.error = message
            edit(car)
            return .failed(message)
        }
        vehicles[index].lastChecked = now()
        vehicles[index].lastError = message
        saveFixtureIfNeeded()
        return .failed(message)
    }

    private static func message(for error: any Error) -> String {
        switch error {
        case let error as PortalError: error.message
        case let error as VehicleStoreError: error.message
        // The collector's wording for anything else.
        default: PortalError.invalidTicketData.message
        }
    }

    /// One record per ticket number, the last one sent winning.
    private static func distinct(_ records: [PortalTicket]) -> [PortalTicket] {
        var order: [String] = []
        var latest: [String: PortalTicket] = [:]
        for record in records {
            if latest.updateValue(record, forKey: record.number) == nil { order.append(record.number) }
        }
        return order.map { latest[$0]! }
    }

    private func savedTicketNumbers(except id: Vehicle.ID?) -> Set<SavedTicket.ID> {
        var numbers = Set<SavedTicket.ID>()
        for (owner, tickets) in ticketsByVehicle where owner != id {
            numbers.formUnion(tickets.lazy.map(\.id))
        }
        return numbers
    }

    /// Runs `body` after every operation queued before it.
    private func enqueue<Value: Sendable>(_ body: @escaping @MainActor () async -> Value) -> Task<Value, Never> {
        let previous = queueTail
        let task = Task { @MainActor in
            await previous?.value
            return await body()
        }
        queueTail = Task { @MainActor in _ = await task.value }
        return task
    }

    // MARK: Debug fixtures

    private func loadFixtureIfNeeded() {
        #if DEBUG
        if !isLoaded { load() }
        #endif
    }

    #if DEBUG
    private static let unreadableName = "vehicles.unreadable"


    private func load() {
        guard let fileURL else { return }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            isLoaded = true
            return
        } catch {
            // Exists but can't be opened now (data protection before the first unlock):
            // keep it untouched and try again on the next change.
            isLoaded = false
            return
        }
        let counter = VehicleArchive.SkipCounter()
        let decoder = JSONDecoder()
        decoder.userInfo[VehicleArchive.skipCounterKey] = counter
        guard let archive = try? decoder.decode(VehicleArchive.self, from: data) else {
            setAside(moving: true)
            vehicles = []
            ticketsByVehicle = [:]
            isLoaded = true
            return
        }
        var loaded: [Vehicle] = []
        var tickets: [Vehicle.ID: [SavedTicket]] = [:]
        var skipped = counter.skipped
        for entry in archive.entries {
            // Two records for one id or one plate can't both be kept.
            guard !loaded.contains(where: { $0.id == entry.vehicle.id || $0.plate == entry.vehicle.plate }) else {
                skipped += 1
                continue
            }
            loaded.append(entry.vehicle)
            var seen = Set<SavedTicket.ID>()
            tickets[entry.vehicle.id] = entry.tickets.filter { seen.insert($0.id).inserted }.sorted(by: SavedTicket.listOrder)
        }
        if skipped > 0 { setAside(moving: false) }
        vehicles = loaded
        ticketsByVehicle = tickets
        ticketAlertsEnabled = archive.ticketAlertsEnabled
        if ticketAlertsEnabled {
            pendingAlerts = archive.pendingAlerts.filter { event in
                tickets[event.vehicleID]?.contains { $0.id == event.number } == true
            }
        }
        isLoaded = true
    }

    /// Keeps the file as it is under a free `vehicles.unreadable*.json` name: moved when it
    /// can't be read at all, copied when only part of it could be.
    private func setAside(moving: Bool) {
        guard let fileURL else { return }
        let folder = fileURL.deletingLastPathComponent()
        let files = FileManager.default
        for attempt in 1...100 {
            let name = attempt == 1 ? "\(Self.unreadableName).json" : "\(Self.unreadableName)-\(attempt).json"
            let destination = folder.appending(path: name)
            guard !files.fileExists(atPath: destination.path(percentEncoded: false)) else { continue }
            if moving {
                try? files.moveItem(at: fileURL, to: destination)
            } else {
                try? files.copyItem(at: fileURL, to: destination)
            }
            return
        }
    }

    #endif

    private func saveFixtureIfNeeded() {
        #if DEBUG
        guard let fileURL else { return }
        guard isLoaded else {
            // The file on disk hasn't been read yet; writing now would replace it.
            saveFailed = true
            return
        }
        let archive = VehicleArchive(
            entries: vehicles.map { VehicleArchive.Entry(vehicle: $0, tickets: ticketsByVehicle[$0.id] ?? []) },
            ticketAlertsEnabled: ticketAlertsEnabled, pendingAlerts: pendingAlerts
        )
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(archive)
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            saveFailed = false
        } catch {
            saveFailed = true
        }
        #endif
    }
}
