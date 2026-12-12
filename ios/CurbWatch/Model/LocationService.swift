import CoreLocation
import Observation

/// Live location with the modern Core Location async API. Nothing leaves the device.
@MainActor
@Observable
final class LocationService {
    enum Authorization: Equatable { case notDetermined, denied, allowed }

    private(set) var authorization: Authorization = .notDetermined
    private(set) var location: CLLocation?
    /// True between asking for location and the first answer (a fix or a denial).
    private(set) var isRequesting = false

    @ObservationIgnored var onUpdate: ((CLLocation) -> Void)?
    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private var session: CLServiceSession?
    @ObservationIgnored private var updates: Task<Void, Never>?

    init() {
        refreshAuthorization()
    }

    func refreshAuthorization() {
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: authorization = .allowed
        case .denied, .restricted: authorization = .denied
        default: authorization = .notDetermined
        }
    }

    /// Starts updates. The first call shows the system permission prompt.
    func start() {
        guard updates == nil else { return }
        isRequesting = true
        session = CLServiceSession(authorization: .whenInUse)
        updates = Task { [weak self] in
            do {
                for try await update in CLLocationUpdate.liveUpdates() {
                    guard let self else { return }
                    self.handle(update)
                }
            } catch {
                self?.isRequesting = false
            }
        }
    }

    func stop() {
        updates?.cancel()
        updates = nil
        session?.invalidate()
        session = nil
        isRequesting = false
    }

    private func handle(_ update: CLLocationUpdate) {
        if update.authorizationDenied || update.authorizationDeniedGlobally || update.authorizationRestricted {
            authorization = .denied
            isRequesting = false
            stop()
            return
        }
        guard let location = update.location else { return }
        authorization = .allowed
        isRequesting = false
        self.location = location
        onUpdate?(location)
    }
}
