import Observation
import UIKit
import UserNotifications

/// The push registration belongs to the current server session.
@MainActor @Observable
final class TicketPush {
    enum State: Equatable {
        case off, registering, denied, registered, failed(String)
    }

    private(set) var enabled = false
    private(set) var state: State = .off
    private(set) var testing = false
    private(set) var testMessage: String?
    private static let unavailable = "The server isn’t accepting ticket alerts right now. Try again later."

    private var session: String?
    private var preference = ""
    private let defaults: UserDefaults?
    private let permission: (Bool) async throws -> Bool
    private let requestToken: () -> Void
    private let send: (String, String, String, Data?) async throws -> Void
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var timeout: Task<Void, Never>?

    init(defaults: UserDefaults? = nil,
         permission: @escaping (Bool) async throws -> Bool = TicketPush.authorize,
         requestToken: @escaping () -> Void = { UIApplication.shared.registerForRemoteNotifications() },
         send: @escaping (String, String, String, Data?) async throws -> Void = { path, method, token, body in
             try await MobileAPI.shared.send(path, method: method, token: token, body: body)
         }) {
        self.defaults = defaults
        self.permission = permission
        self.requestToken = requestToken
        self.send = send
    }

    private static func authorize(prompt: Bool) async throws -> Bool {
        let center = UNUserNotificationCenter.current()
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional, .ephemeral: return true
        case .notDetermined where prompt:
            return try await center.requestAuthorization(options: [.alert, .sound])
        default: return false
        }
    }

    func restore(_ grant: AccountGrant?) {
        timeout?.cancel()
        session = grant?.token
        preference = grant.map { "ticketPush.\($0.user.id)" } ?? ""
        enabled = grant != nil && defaults?.bool(forKey: preference) == true
        state = .off
        testing = false
        testMessage = nil
    }

    func restoreRegistration(_ registered: Bool) async {
        guard session != nil, state == .off, registered, !enabled else { return }
        await update(true, prompt: false)
    }

    func refresh() async {
        guard session != nil, state != .registering else { return }
        if enabled || defaults?.bool(forKey: preference + ".removing") == true {
            await update(enabled, prompt: false)
        }
    }

    func update(_ enable: Bool, prompt: Bool = true) async {
        guard let session else { return }
        timeout?.cancel()
        enabled = enable
        defaults?.set(enable, forKey: preference)
        defaults?.set(!enable, forKey: preference + ".removing")
        testMessage = nil
        state = enable ? .registering : .off
        if !enable {
            await sync(nil, session: session)
            return
        }
        do {
            let allowed = try await permission(prompt)
            guard session == self.session, enabled else { return }
            guard allowed else {
                state = .denied
                await sync(nil, session: session)
                return
            }
            requestToken()
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(20))
                if !Task.isCancelled { self?.registrationFailed() }
            }
        } catch {
            if session == self.session { registrationFailed() }
        }
    }

    func registrationFailed() {
        guard enabled, state == .registering else { return }
        state = .failed("Couldn’t register this iPhone with Apple. Try again.")
    }

    func register(_ address: Data) async {
        guard let session, enabled, state != .denied, state != .off else { return }
        timeout?.cancel()
        state = .registering
        await sync(address, session: session)
    }

    // Keep writes in order, including token rotations and opt-outs during a PUT.
    private func sync(_ address: Data?, session: String) async {
        let previous = pending
        let task = Task {
            await previous?.value
            guard self.session == session else { return }
            do {
                if let address {
                    guard enabled, state != .denied else { return }
                    let hex = address.map { String(format: "%02x", $0) }.joined()
                    let environment = Bundle.main.object(forInfoDictionaryKey: "APNSEnvironment") as? String
                    let body = try JSONEncoder().encode(["platform": "ios", "token": hex,
                                                        "apns_environment": environment ?? ""])
                    try await send("devices/current/", "PUT", session, body)
                    if self.session == session, enabled, state != .denied { state = .registered }
                } else {
                    try await send("devices/current/", "DELETE", session, nil)
                    if self.session == session { defaults?.removeObject(forKey: preference + ".removing") }
                }
            } catch {
                guard self.session == session else { return }
                if address == nil {
                    if !enabled { state = .failed("Couldn’t turn off push alerts. Please retry.") }
                } else if enabled, state != .denied {
                    switch (error as? MobileAPI.Failure)?.status {
                    case 409: state = .failed("Push alerts aren’t available for this build of CurbWatch.")
                    case 503: state = .failed(Self.unavailable)
                    default: state = .failed("Couldn’t register for ticket alerts. Check your connection and try again.")
                    }
                }
            }
        }
        pending = task
        await task.value
    }

    func test() async {
        guard let session, state == .registered, !testing else { return }
        testing = true
        testMessage = nil
        defer { if session == self.session { testing = false } }
        do {
            try await send("devices/current/test/", "POST", session, nil)
            guard self.session == session, state == .registered else { return }
            testMessage = "Test queued. Look for a CurbWatch test alert in Notification Center."
        } catch {
            guard self.session == session, state == .registered else { return }
            switch (error as? MobileAPI.Failure)?.status {
            case 409: state = .failed("Retry registration to receive alerts on this iPhone.")
            case 503: state = .failed(Self.unavailable)
            case 429: testMessage = "Wait a minute before sending another test."
            default: testMessage = "Couldn’t queue the test. Try again later."
            }
        }
    }
}
