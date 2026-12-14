import Foundation
import Observation
import Security
import UIKit
import UserNotifications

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
        let values: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(grant),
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
    private var grant: AccountGrant? {
        didSet {
            guard oldValue?.user.id != grant?.user.id else { return }
            let preferences = UserDefaults.standard
            saveParking = grant.map { preferences.bool(forKey: "syncParking.\($0.user.id)") } ?? false
            wantsPush = grant.map { preferences.bool(forKey: "ticketPush.\($0.user.id)") } ?? false
            permissionDenied = false
            pushError = nil
        }
    }
    private(set) var busy = false
    private(set) var needsRestore = true
    var message: String?
    var deletionConfirmed = false
    var user: AccountUser? { grant?.user }
    var expiresAt: Date? { grant?.expiresAt }

    init(api: AccountAPI = AccountAPI(), vault: any AccountVault = AccountKeychain()) {
        self.api = api
        self.vault = vault
    }

    func authenticate(_ form: AccountForm) async {
        guard !busy, grant == nil else { return }
        busy = true
        message = nil
        defer { busy = false }
        do {
            guard let documents = AccountDocuments.bundled else {
                throw AccountError.invalid("The account documents could not be loaded. Please update CurbWatch.")
            }
            var result = try await api.authenticate(form)
            result.localAcceptance = LegalAcceptance(privacy: documents.privacy.version,
                                                     terms: documents.terms.version, date: .now)
            do {
                try vault.store(result)
            } catch {
                try? await api.revoke(token: result.token)
                throw AccountError.storage
            }
            grant = result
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
            if wantsPush { await updatePush(true, prompt: false) }
        } catch AccountError.unauthorized {
            if grant?.token == current.token, !busy { invalidate() }
        } catch {
            // A network interruption shouldn't lock a driver out of an unexpired stay.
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
        // Only the authenticated endpoint's 204 confirms deletion. Device-only
        // records are shared across logins and have no account owner.
        guard grant?.token == current.token else { return }
        grant = nil
        message = nil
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

    private(set) var wantsPush = false
    private(set) var pushError: String?
    private(set) var permissionDenied = false
    var signedIn: Bool { token != nil }
    private(set) var saveParking = false
    var parkingOwner: Int? { saveParking ? user?.id : nil }

    func enableParking(_ value: Bool) {
        guard let user else { return }
        saveParking = value
        UserDefaults.standard.set(value, forKey: "syncParking.\(user.id)")
    }

    func privateRequest(_ path: String, method: String = "GET", body: Data? = nil,
                        query: [URLQueryItem] = []) async throws -> Data {
        guard let token else { throw URLError(.userAuthenticationRequired) }
        let data = try await MobileAPI.shared.send(path, method: method, token: token, body: body, query: query)
        guard token == self.token else { throw CancellationError() }
        return data
    }

    private func setPreference(_ value: Bool) {
        wantsPush = value
        if let user { UserDefaults.standard.set(value, forKey: "ticketPush.\(user.id)") }
        permissionDenied = false
        pushError = nil
    }

    func updatePush(_ enable: Bool, prompt: Bool = true) async {
        guard let token else { return }
        do {
            if !enable {
                try await MobileAPI.shared.send("devices/current/", method: "DELETE", token: token)
                if self.token == token { setPreference(false) }
                return
            }
            setPreference(true)
            let center = UNUserNotificationCenter.current()
            var status = await center.notificationSettings().authorizationStatus
            if prompt && status == .notDetermined {
                _ = try await center.requestAuthorization(options: [.alert, .sound])
                status = await center.notificationSettings().authorizationStatus
            }
            guard self.token == token, wantsPush else { return }
            if status == .authorized || status == .provisional || status == .ephemeral {
                UIApplication.shared.registerForRemoteNotifications()
            } else {
                permissionDenied = true
                try await MobileAPI.shared.send("devices/current/", method: "DELETE", token: token)
            }
        } catch { if self.token == token { pushFailed() } }
    }

    func register(_ address: Data) async {
        guard let token, wantsPush, !permissionDenied else { return }
        do {
            let hex = address.map { String(format: "%02x", $0) }.joined()
            let body = try JSONEncoder().encode(["platform": "ios", "token": hex])
            try await MobileAPI.shared.send("devices/current/", method: "PUT", token: token, body: body)
            guard self.token == token else { return }
            if !wantsPush || permissionDenied {
                try await MobileAPI.shared.send("devices/current/", method: "DELETE", token: token)
            }
            pushError = nil
        } catch { if self.token == token { pushFailed() } }
    }

    func pushFailed() {
        pushError = "Couldn’t update ticket alerts. Check your connection and try again."
    }
}
