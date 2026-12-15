import CoreLocation
import Observation

/// Live location with the modern Core Location async API.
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

    @ObservationIgnored private var awaitingDecision = false

    private func recordDecision() {
        guard awaitingDecision, authorization != .notDetermined else { return }
        awaitingDecision = false
        let result = authorization == .denied ? "denied" :
            (manager.accuracyAuthorization == .reducedAccuracy ? "limited" : "granted")
        Analytics.shared.record("permission_result", ["permission": "location", "result": result])
    }

    func refreshAuthorization() {
        defer { recordDecision() }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: authorization = .allowed
        case .denied, .restricted: authorization = .denied
        default: authorization = .notDetermined
        }
    }

    /// A denial stops the stream. Returning from Settings must restart it, but
    /// foregrounding alone should never trigger a new permission prompt.
    func resumeIfAuthorized() {
        refreshAuthorization()
        if authorization == .allowed {
            start()
        } else if authorization == .denied {
            stop()
        }
    }

    /// Starts updates. The first call shows the system permission prompt.
    func start() {
        guard updates == nil else { return }
        awaitingDecision = manager.authorizationStatus == .notDetermined
        isRequesting = true
        session = CLServiceSession(authorization: .whenInUse)
        updates = Task { [weak self] in
            do {
                for try await update in CLLocationUpdate.liveUpdates() {
                    guard let self, !Task.isCancelled else { return }
                    self.handle(update)
                }
            } catch {
                // A transient error must leave Locate free to retry.
            }
            if !Task.isCancelled { self?.stop() }
        }
    }

    func stop() {
        updates?.cancel()
        updates = nil
        session?.invalidate()
        session = nil
        location = nil
        isRequesting = false
    }

    private func handle(_ update: CLLocationUpdate) {
        defer { recordDecision() }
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
