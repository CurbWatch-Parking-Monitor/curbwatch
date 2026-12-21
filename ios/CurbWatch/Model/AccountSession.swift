import Foundation
import Observation
import Security
import UIKit

protocol AccountVault {
    func load() throws -> AccountGrant?
    func store(_ grant: AccountGrant?) throws
}

struct AccountKeychain: AccountVault {
    var service = (Bundle.main.bundleIdentifier ?? "com.curbwatch.app") + ".account"
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service, kSecAttrAccount as String: "api.curbwatch.io"]
    }

    func load() throws -> AccountGrant? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw AccountError.storage }
        return try? JSONDecoder().decode(AccountGrant.self, from: data)
    }

    func store(_ grant: AccountGrant?) throws {
        guard let grant else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw AccountError.storage }
            return
        }
        // Persist only session credentials and the ID needed to validate /me.
        var credentials = grant
        credentials.user = AccountUser(id: grant.user.id, firstName: "", lastName: "", email: "")
        let values: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(credentials),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(values) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw AccountError.storage }
    }
}

@Observable @MainActor
final class AccountSession {
    private let api: AccountAPI
    private let vault: any AccountVault
    static let shared = AccountSession()
    private var token: String? { grant?.token }
    private(set) var mapStorage: MapStorage?
    private var grant: AccountGrant? {
        didSet {
            if oldValue?.token != grant?.token {
                if let previous = mapStorage {
                    Task { await previous.close() }
                }
                mapStorage = grant.map { current in
                    let credential = current.token
                    return MapStorage(token: credential) { [weak self] path in
                        guard let self else { throw CancellationError() }
                        return try await self.mapRequest(path, credential: credential)
                    }
                }
            }
            guard oldValue?.user.id != grant?.user.id else { return }
            if grant == nil, self === AccountSession.shared { Analytics.shared.clear() }
            if grant == nil { introduction = .idle }
            push.restore(grant)
        }
    }
    private(set) var busy = false
    private(set) var needsRestore = true
    var message: String?
    var deletionConfirmed = false
    var user: AccountUser? { grant?.user }
    var expiresAt: Date? { grant?.expiresAt }

    init(api: AccountAPI = AccountAPI(), vault: any AccountVault = AccountKeychain(),
         push: TicketPush = TicketPush()) {
        self.push = push
        self.api = api
        self.vault = vault
    }

    private func bindAnalytics() {
        guard self === AccountSession.shared, let token, let user else { return }
        Analytics.shared.bind(owner: user.id, pad: UIDevice.current.userInterfaceIdiom == .pad) { body in
            do {
                try await MobileAPI.shared.send("analytics/events/", token: token, body: body)
                return .accepted
            } catch let failure as MobileAPI.Failure {
                switch failure.status {
                case 401, 403: return .unauthorized
                case 429, 500...599: return .retry(failure.retryAfter)
                default: return .invalid(failure.eventIndex)
                }
            } catch { return .retry(nil) }
        }
    }

    // Only verified registration creates a new account and its first session.
    // Older accounts can have no saved tips, even after many sign-ins.
    private enum Introduction { case idle, newAccount, tour }
    private var introduction = Introduction.idle

    func shouldWelcome(seenTips: Set<FirstRunTour.Step>) -> Bool {
        introduction == .newAccount && !seenTips.contains(.welcome)
    }

    func respondToWelcome(startTour: Bool) {
        guard introduction == .newAccount else { return }
        introduction = startTour ? .tour : .idle
    }

    var tourPending: Bool { introduction == .tour }

    func takeTour() -> Bool {
        guard tourPending else { return false }
        introduction = .idle
        return true
    }

    func sendSignupCode(_ form: AccountForm) async -> Bool {
        guard !busy, grant == nil else { return false }
        busy = true
        message = nil
        defer { busy = false }
        do {
            try await api.requestSignupCode(form)
            return true
        } catch {
            message = ((error as? AccountError) ?? .unavailable).localizedDescription
            return false
        }
    }

    func authenticate(_ form: AccountForm) async {
        guard !busy, grant == nil else { return }
        busy = true
        message = nil
        defer { busy = false }
        do {
            let result = try await api.authenticate(form)
            do {
                try vault.store(result)
            } catch {
                try? await api.revoke(token: result.token)
                throw AccountError.storage
            }
            introduction = form.registering ? .newAccount : .idle
            grant = result
            bindAnalytics()
            await push.refresh()
        } catch {
            message = ((error as? AccountError) ?? .unavailable).localizedDescription
        }
    }

    func resume() async {
        if needsRestore {
            do {
                grant = try vault.load()
                needsRestore = false
                message = nil
            } catch {
                message = AccountError.storage.localizedDescription
                return
            }
        }
        expireIfNeeded()
        guard let current = grant, !busy else { return }
        do {
            let user = try await api.currentUser(token: current.token)
            guard grant?.token == current.token, !busy else { return }
            guard user.id == current.user.id else { invalidate(); return }
            grant?.user = user
            bindAnalytics()
            await push.refresh()
        } catch AccountError.unauthorized {
            if grant?.token == current.token, !busy { invalidate() }
        } catch {
            // A network interruption shouldn't lock a driver out of an unexpired stay.
        }
    }

    /// Only retry the read-only opening request. Keep the same credential across
    /// attempts, even if a different driver signs in during the delay.
    func snapshot(initial: Bool,
                  fetch: @MainActor () async throws -> AccountStorage = { try await AccountStorage.load() },
                  pause: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async throws -> AccountStorage {
        guard let credential = token else { throw CancellationError() }
        let delays: [Duration] = initial ? [.milliseconds(400), .milliseconds(1200)] : []
        var attempt = 0
        while true {
            try Task.checkCancellation()
            expireIfNeeded()
            guard token == credential else { throw CancellationError() }
            do {
                let data = try await fetch()
                try Task.checkCancellation()
                guard token == credential else { throw CancellationError() }
                return data
            } catch {
                try Task.checkCancellation()
                guard token == credential else { throw CancellationError() }
                if (error as? MobileAPI.Failure)?.status == 401 {
                    invalidate()
                    throw AccountError.unauthorized
                }
                guard attempt < delays.count, Self.isTemporary(error) else { throw error }
                try await pause(delays[attempt])
                attempt += 1
            }
        }
    }

    static func isTemporary(_ error: Error) -> Bool {
        if let failure = error as? MobileAPI.Failure {
            return [408, 500, 502, 503, 504].contains(failure.status)
        }
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .networkConnectionLost, .notConnectedToInternet, .timedOut, .dnsLookupFailed,
             .cannotFindHost, .cannotConnectToHost, .cancelled: return true
        default: return false
        }
    }

    func expireIfNeeded() {
        if let expiresAt, expiresAt <= .now { invalidate() }
    }

    private func invalidate() {
        grant = nil
        try? vault.store(nil)
        message = "Your session ended. Sign in again to continue."
    }

    func deleteAccount(password: String) async throws {
        guard let current = grant, !busy else { throw AccountError.unauthorized }
        busy = true
        defer { busy = false }
        do {
            try await api.deleteAccount(token: current.token, password: password)
        } catch AccountError.unauthorized {
            if grant?.token == current.token { invalidate() }
            throw AccountError.unauthorized
        }
        // Remove only the confirmed account's phone copy. Earlier shared files
        // cannot safely be attributed to this driver.
        guard grant?.token == current.token else { return }
        grant = nil
        message = nil
        do {
            try AccountParking.erase(owner: current.user.id)
        } catch {
            message = "Your account was deleted. Couldn’t remove its parking copy from this iPhone."
        }
        do {
            try vault.store(nil)
        } catch {
            message = "The account was deleted, but Keychain couldn’t clear the revoked session."
        }
        deletionConfirmed = true
    }

    func signOut() async {
        guard let current = grant, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try vault.store(nil)
        } catch {
            message = AccountError.storage.localizedDescription
            return
        }
        grant = nil
        message = nil
        do {
            try await api.revoke(token: current.token)
        } catch AccountError.unauthorized {
            // Already revoked.
        } catch {
            message = "Signed out on this iPhone. CurbWatch couldn’t confirm sign-out with the server."
        }
    }

    let push: TicketPush
    var signedIn: Bool { token != nil }

    private func mapRequest(_ path: String, credential: String) async throws -> Data {
        expireIfNeeded()
        guard token == credential else { throw CancellationError() }
        do {
            return try await privateRequest(path)
        } catch let error as MobileAPI.Failure where error.status == 401 {
            if token == credential { invalidate() }
            throw error
        }
    }

    func privateRequest(_ path: String, method: String = "GET", body: Data? = nil,
                        query: [URLQueryItem] = []) async throws -> Data {
        guard let token else { throw URLError(.userAuthenticationRequired) }
        let data = try await MobileAPI.shared.send(path, method: method, token: token, body: body, query: query)
        guard token == self.token else { throw CancellationError() }
        return data
    }
}
