import Foundation
import Observation

// MARK: - Add form

/// The Add Vehicle form's state, kept by its page (`VehiclePage.add`) so it survives a
/// section switch and a trip to the scanner, and is dropped when the form is closed.
@MainActor
@Observable
final class VehicleDraft: Hashable {
    enum Check: Equatable {
        case notChecked
        case checking
        case checked(PlateLookup)
        case failed(String)
    }

    /// What's typed. Changing its normalized text throws away the check and the
    /// confirmation, and an answer still on its way is ignored.
    var plateText = "" {
        didSet { plateTextChanged(from: oldValue) }
    }

    var state: PlateState? = .newYork
    var licenseType = "PAS"
    var notificationsEnabled = true
    private(set) var saving = false
    var nickname = ""
    /// "I checked the plate text and want to save it even though no tickets were found."
    var confirmedNoTickets = false
    private(set) var check: Check = .notChecked
    /// The scanner filled the plate: the form shows "Compare this with the plate…" until
    /// the text is edited.
    private(set) var filledFromScan = false

    /// Bumped whenever an answer on its way should no longer count.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var isFillingFromScan = false
    /// The check `startCheck` started, cancelled when the plate changes or the form closes,
    /// so an abandoned plate waiting its turn is never sent.
    @ObservationIgnored private var checkTask: Task<Void, Never>?

    init(plate: String = "") {
        self.plateText = plate
    }

    /// The plate as it would be saved, or nil.
    var normalizedPlate: String? { PlateText.validated(plateText) }

    /// The plate rule's message, once something invalid is typed.
    var plateProblem: String? {
        plateText.isEmpty || normalizedPlate != nil ? nil : PlateText.problem
    }

    var canCheck: Bool {
        normalizedPlate != nil && check != .checking
    }

    /// Check this exact plate and confirm an empty result. A name is always optional.
    var canSave: Bool {
        guard let plate = normalizedPlate, case .checked(let lookup) = check, lookup.plate == plate else { return false }
        return lookup.foundTickets || confirmedNoTickets
    }

    /// Puts a plate read by the scanner in the field.
    func fill(fromScan plate: String) {
        isFillingFromScan = true
        plateText = plate
        isFillingFromScan = false
        filledFromScan = true
    }

    /// Starts `runCheck` in a task the draft keeps: the form's button uses this, so editing
    /// the plate or closing the form (`cancelCheck`) stops a lookup still waiting its turn.
    func startCheck(in store: VehicleStore) {
        guard canCheck else { return }
        checkTask?.cancel()
        checkTask = Task { [weak self] in
            await self?.runCheck(in: store)
        }
    }

    /// Stops a check started by `startCheck`; a lookup still queued in the store is dropped
    /// before it reaches the city's site. The form goes back to unchecked.
    func cancelCheck() {
        checkTask?.cancel()
        checkTask = nil
        guard check == .checking else { return }
        generation += 1
        check = .notChecked
    }

    /// Runs `store.lookUp` for the current plate and records the result. A new check also
    /// clears the no-tickets confirmation.
    func runCheck(in store: VehicleStore) async {
        guard normalizedPlate != nil, check != .checking else { return }
        generation += 1
        let mine = generation
        confirmedNoTickets = false
        check = .checking
        let result: Check
        do {
            result = .checked(try await store.lookUp(plate: plateText))
        } catch is CancellationError {
            result = .notChecked
        } catch let error as VehicleStoreError {
            result = .failed(error.message)
        } catch {
            result = .failed(VehicleStoreError.portal(.unavailable(status: nil)).message)
        }
        // The plate changed while the city answered: that answer is for another plate.
        guard mine == generation else { return }
        check = result
    }

    /// The user authorizes recurring checks with the signed-in save button.
    /// Keep the checked draft for a retry until the server confirms the registration.
    func saveAndMonitor(in store: VehicleStore,
                        enroll: @MainActor (GarageRegistration) async throws -> Void) async throws -> Vehicle {
        guard !saving else { throw CancellationError() }
        guard let state else { throw VehicleStoreError.stateRequired }
        guard case .checked(let lookup) = check, lookup.plate == normalizedPlate else {
            throw VehicleStoreError.lookupRequired
        }
        let tickets = try store.validatedTickets(lookup, confirmedNoTickets: confirmedNoTickets)
        saving = true
        defer { saving = false }
        let candidate = Vehicle(id: UUID(), plate: lookup.plate, state: state,
                                nickname: Vehicle.normalizedNickname(nickname), kind: .car,
                                addedAt: lookup.checkedAt, lastChecked: lookup.checkedAt, lastSuccess: lookup.checkedAt)
        let car = AccountCar(candidate, state: state, license: licenseType,
                             history: tickets.map { SavedTicket($0, seenAt: lookup.checkedAt) })
        let registration = GarageRegistration(plate: lookup.plate, state: state.code, license_type: licenseType,
                                              notifications_enabled: notificationsEnabled, car: car)
        let name = nickname
        let confirmed = confirmedNoTickets
        try await enroll(registration)
        if store.accountBacked {
            let account = try await AccountStorage.load()
            guard let saved = account.cars.first(where: { $0.plate == lookup.plate && $0.state == state }) else {
                throw URLError(.badServerResponse)
            }
            store.apply(saved)
            return saved.vehicle
        }
        return try store.add(lookup, kind: .car, nickname: name, state: state,
                             confirmedNoTickets: confirmed)
    }

    /// Saves through `store.add`.
    func save(in store: VehicleStore) throws(VehicleStoreError) -> Vehicle {
        guard let plate = normalizedPlate else { throw .invalidPlate }
        guard case .checked(let lookup) = check, lookup.plate == plate else { throw .lookupRequired }
        return try store.add(
            lookup, kind: .car, nickname: nickname, state: state,
            confirmedNoTickets: confirmedNoTickets
        )
    }

    private func plateTextChanged(from oldValue: String) {
        if !isFillingFromScan { filledFromScan = false }
        guard PlateText.normalize(oldValue) != PlateText.normalize(plateText) else { return }
        checkTask?.cancel()
        checkTask = nil
        generation += 1
        check = .notChecked
        confirmedNoTickets = false
    }

    nonisolated static func == (lhs: VehicleDraft, rhs: VehicleDraft) -> Bool { lhs === rhs }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}
