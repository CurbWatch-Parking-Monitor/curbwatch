import Foundation
import Observation
import Security
import UIKit
import UserNotifications

private enum SessionKeychain {
    static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.curbwatch.app.api.curbwatch.io",
         kSecAttrAccount as String: "session"]
    }

    static func read() -> String? {
        var result: CFTypeRef?
        var request = query
        request[kSecReturnData as String] = true
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func replace(_ token: String?) throws {
        let removed = SecItemDelete(query as CFDictionary)
        guard removed == errSecSuccess || removed == errSecItemNotFound else { throw CocoaError(.fileWriteNoPermission) }
        guard let token else { return }
        var record = query
        record[kSecValueData as String] = Data(token.utf8)
        record[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(record as CFDictionary, nil) == errSecSuccess else { throw CocoaError(.fileWriteUnknown) }
    }
}

struct AccountProfile: Decodable, Sendable {
    let id: Int
    let first_name: String
    let last_name: String
    let email: String
}

struct AccountResponse: Decodable, Sendable {
    let token: String
    let user: AccountProfile
}

@MainActor @Observable
final class MobileAccount {
    static let shared = MobileAccount()
    private let api = MobileAPI.shared
    private var token = SessionKeychain.read()
    private(set) var user: AccountProfile?
    private(set) var wantsPush = UserDefaults.standard.bool(forKey: "ticketPush")
    private(set) var pushError: String?
    private(set) var permissionDenied = false
    private(set) var restoring = false
    var signedIn: Bool { token != nil }
    private(set) var saveParking = false
    var parkingOwner: Int? { saveParking ? user?.id : nil }

    func enableParking(_ value: Bool) {
        guard let user else { return }
        saveParking = value
        UserDefaults.standard.set(value, forKey: "syncParking.\(user.id)")
    }

    private func apply(_ profile: AccountProfile) {
        user = profile
        saveParking = UserDefaults.standard.bool(forKey: "syncParking.\(profile.id)")
    }

    func authenticate(_ fields: [String: String], signup: Bool) async throws {
        let body = try JSONEncoder().encode(fields)
        let data = try await api.send(signup ? "auth/signup/" : "auth/login/", body: body)
        let result = try JSONDecoder().decode(AccountResponse.self, from: data)
        do {
            try SessionKeychain.replace(result.token)
        } catch {
            _ = try? await api.send("auth/logout/", token: result.token)
            throw error
        }
        token = result.token
        apply(result.user)
        setPreference(false)
    }

    func privateRequest(_ path: String, method: String = "GET", body: Data? = nil,
                        query: [URLQueryItem] = []) async throws -> Data {
        guard let token else { throw URLError(.userAuthenticationRequired) }
        let data = try await api.send(path, method: method, token: token, body: body, query: query)
        guard token == self.token else { throw CancellationError() }
        return data
    }

    func recover(_ fields: [String: String], confirm: Bool) async throws {
        let path = confirm ? "auth/password-reset/confirm/" : "auth/password-reset/"
        try await api.send(path, body: JSONEncoder().encode(fields))
    }

    func resume() async {
        guard let token, !restoring else { return }
        restoring = true
        defer { restoring = false }
        do {
            let data = try await api.send("auth/me/", method: "GET", token: token)
            guard self.token == token else { return }
            apply(try JSONDecoder().decode(AccountProfile.self, from: data))
            if wantsPush { await updatePush(true, prompt: false) }
        } catch let error as MobileAPI.Failure where error.status == 401 {
            if self.token == token { try? forget() }
        } catch {
            // Retain the session across temporary network failures.
        }
    }

    func logout() async throws {
        guard let token else { return }
        do { try await api.send("auth/logout/", token: token) }
        catch let error as MobileAPI.Failure where error.status == 401 { }
        try forget()
    }

    private func forget() throws {
        try SessionKeychain.replace(nil)
        saveParking = false
        user = nil
        token = nil
        setPreference(false)
    }

    private func setPreference(_ value: Bool) {
        wantsPush = value
        UserDefaults.standard.set(value, forKey: "ticketPush")
        permissionDenied = false
        pushError = nil
    }

    func updatePush(_ enable: Bool, prompt: Bool = true) async {
        guard let token else { return }
        do {
            if !enable {
                try await api.send("devices/current/", method: "DELETE", token: token)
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
                try await api.send("devices/current/", method: "DELETE", token: token)
            }
        } catch { if self.token == token { pushFailed() } }
    }

    func register(_ address: Data) async {
        guard let token, wantsPush, !permissionDenied else { return }
        do {
            let hex = address.map { String(format: "%02x", $0) }.joined()
            let body = try JSONEncoder().encode(["platform": "ios", "token": hex])
            try await api.send("devices/current/", method: "PUT", token: token, body: body)
            guard self.token == token else { return }
            if !wantsPush || permissionDenied {
                try await api.send("devices/current/", method: "DELETE", token: token)
            }
            pushError = nil
        } catch { if self.token == token { pushFailed() } }
    }

    func pushFailed() {
        pushError = "Couldn’t update ticket alerts. Check your connection and try again."
    }
}

@MainActor
final class PushDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { await MobileAccount.shared.register(deviceToken) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        MobileAccount.shared.pushFailed()
    }
}
