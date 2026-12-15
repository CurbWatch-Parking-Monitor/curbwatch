import Foundation
import Observation

// MARK: - Add form

/// The Add Vehicle form's state, kept by its page (`VehiclePage.add`) so it survives a
/// section switch and a trip to the scanner, and is dropped when the form is closed.
@MainActor
@Observable
final class VehicleDraft: Hashable {
    var plateText = "" {
        didSet {
            if PlateText.normalize(oldValue) != PlateText.normalize(plateText) { filledFromScan = false }
        }
    }

    var state: PlateState? = .newYork
    var licenseType = "PAS"
    var notificationsEnabled = true
    private(set) var saving = false
    var nickname = ""
    private(set) var filledFromScan = false

    init(plate: String = "") { self.plateText = plate }

    /// The plate as it would be saved, or nil.
    var normalizedPlate: String? { PlateText.validated(plateText) }

    /// The plate rule's message, once something invalid is typed.
    var plateProblem: String? {
        plateText.isEmpty || normalizedPlate != nil ? nil : PlateText.problem
    }

    var canSave: Bool { normalizedPlate != nil && state != nil && !saving }

    private var inputMethod = "typed"

    func fill(fromScan plate: String, method: String = "camera") {
        inputMethod = method
        plateText = plate
        filledFromScan = true
    }

    func saveAndMonitor(in store: VehicleStore,
                        enroll: @MainActor (GarageRegistration) async throws -> Void) async throws -> Vehicle {
        guard !saving else { throw CancellationError() }
        guard let state else { throw VehicleStoreError.stateRequired }
        guard let plate = normalizedPlate else { throw VehicleStoreError.invalidPlate }
        try store.validateAddition(plate)
        let correction = inputMethod == "typed" ? "not_applicable" : filledFromScan ? "unchanged" : "edited"
        Analytics.shared.record("registration_entered", ["method": inputMethod, "correction": correction])
        saving = true
        defer { saving = false }
        let candidate = Vehicle(id: UUID(), plate: plate, state: state,
                                nickname: Vehicle.normalizedNickname(nickname), kind: .car,
                                addedAt: .now, lastChecked: nil, lastSuccess: nil)
        let car = AccountCar(candidate, state: state, license: licenseType,
                             history: [])
        let registration = GarageRegistration(plate: plate, state: state.code, license_type: licenseType,
                                              notifications_enabled: notificationsEnabled, car: car)
        let name = nickname
        let owner = AccountSession.shared.user?.id
        try await enroll(registration)
        if store.accountBacked {
            guard owner == AccountSession.shared.user?.id else { throw CancellationError() }
            let account = try await AccountStorage.load()
            guard owner == AccountSession.shared.user?.id else { throw CancellationError() }
            guard let saved = account.cars.first(where: { $0.plate == plate && $0.state == state }) else {
                throw URLError(.badServerResponse)
            }
            store.apply(saved)
            return saved.vehicle
        }
        return try store.addEnrolled(plate, kind: .car, nickname: name, state: state)
    }

    nonisolated static func == (lhs: VehicleDraft, rhs: VehicleDraft) -> Bool { lhs === rhs }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}
