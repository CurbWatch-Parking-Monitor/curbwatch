import Foundation
import Testing
import UserNotifications
@testable import CurbWatch

@MainActor
@Suite struct TicketPushTests {
    private let grant = AccountGrant(token: "first", expiresAt: .distantFuture,
                                     user: AccountUser(id: 42, firstName: "Test", lastName: "Driver",
                                                       email: "test@example.invalid"))

    private final class Vault: AccountVault {
        func load() -> AccountGrant? { nil }
        func store(_ grant: AccountGrant?) {}
    }

    @MainActor
    private final class Phone {
        let suite = "TicketPushTests.\(UUID())"
        lazy var defaults = UserDefaults(suiteName: suite)!
        var allowed = true
        var prompts: [Bool] = []
        var registrations = 0
        var requests: [String] = []
        var failure: Int?
        var body: Data?

        func client() -> TicketPush {
            TicketPush(defaults: defaults, permission: { prompt in
                self.prompts.append(prompt)
                return self.allowed
            }, requestToken: { self.registrations += 1 }, send: { path, method, token, data in
                self.requests.append("\(method) \(path) \(token)")
                self.body = data
                if let failure = self.failure { throw MobileAPI.Failure(failure, Data()) }
            })
        }
    }

    @Test func optInTokenRotationTestAndRemoval() async throws {
        let phone = Phone()
        defer { phone.defaults.removePersistentDomain(forName: phone.suite) }
        let push = phone.client()
        push.restore(grant)
        await push.refresh()
        await push.register(Data([1]))
        #expect(phone.prompts.isEmpty && phone.requests.isEmpty)
        await push.update(true)
        #expect(phone.prompts == [true])
        #expect(phone.registrations == 1)
        #expect(push.state == .registering)
        await push.test()
        #expect(phone.requests.isEmpty)
        await push.register(Data(repeating: 0x0b, count: 32))
        let payload = try JSONDecoder().decode([String: String].self, from: #require(phone.body))
        #expect(payload == ["platform": "ios", "token": String(repeating: "0b", count: 32),
                            "apns_environment": "development"])
        #expect(push.state == .registered)
        await push.register(Data(repeating: 0xff, count: 32))
        await push.test()
        #expect(push.testMessage?.contains("queued") == true)
        await push.update(false)
        await push.register(Data([2]))
        push.registrationFailed()
        #expect(!push.enabled && push.state == .off)
        #expect(phone.requests == ["PUT devices/current/ first", "PUT devices/current/ first",
                                   "POST devices/current/test/ first", "DELETE devices/current/ first"])
    }

    @Test func returningDriverRegistersOnSignInWithoutPrompting() async {
        let phone = Phone()
        defer { phone.defaults.removePersistentDomain(forName: phone.suite) }
        phone.defaults.set(true, forKey: "ticketPush.42")
        let push = phone.client()
        let api = AccountAPI { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let data = Data(#"{"token":"second","expires_at":"2099-01-01T10:00:00Z","user":{"id":42,"first_name":"Test","last_name":"Driver","email":"test@example.invalid"}}"#.utf8)
            return (data, response)
        }
        let account = AccountSession(api: api, vault: Vault(), push: push)
        await account.authenticate(AccountForm(email: grant.user.email, password: "password",
                                               acceptedPrivacy: true, acceptedTerms: true))
        #expect(phone.prompts == [false])
        #expect(phone.registrations == 1)
        await push.register(Data(repeating: 0xff, count: 32))
        await account.signOut()
        await push.register(Data([1]))
        #expect(phone.requests == ["PUT devices/current/ second"])
        #expect(!push.enabled && push.state == .off)
    }

    @Test func deniedAccessAndUnavailableServerNeverReportSuccess() async {
        let phone = Phone()
        defer { phone.defaults.removePersistentDomain(forName: phone.suite) }
        phone.allowed = false
        let push = phone.client()
        push.restore(grant)
        await push.update(true)
        await push.register(Data([1]))
        #expect(push.state == .denied)
        #expect(phone.requests == ["DELETE devices/current/ first"])
        #expect(phone.registrations == 0)
        phone.allowed = true
        for status in [409, 503] {
            phone.failure = status
            await push.refresh()
            await push.register(Data([1]))
            guard case .failed = push.state else { Issue.record("Expected registration failure"); return }
        }
        await push.test()
        #expect(phone.requests.count == 3)
        await push.update(false)
        phone.failure = nil
        let reopened = phone.client()
        reopened.restore(grant)
        await reopened.refresh()
        #expect(phone.requests.suffix(2) == ["DELETE devices/current/ first", "DELETE devices/current/ first"])
        #expect(!reopened.enabled && reopened.state == .off)
    }

    @Test func registrationRecoversWhenServerEnablesApplePush() async {
        let phone = Phone()
        defer { phone.defaults.removePersistentDomain(forName: phone.suite) }
        let push = phone.client()
        push.restore(grant)
        phone.failure = 503
        await push.update(true)
        await push.register(Data(repeating: 0x4a, count: 32))
        guard case .failed = push.state else { Issue.record("Server rejected registration"); return }
        await push.test()
        #expect(phone.requests == ["PUT devices/current/ first"])
        phone.failure = nil
        await push.refresh()
        await push.register(Data(repeating: 0x4a, count: 32))
        #expect(push.state == .registered)
        #expect(phone.prompts == [true, false])
        await push.test()
        #expect(phone.requests.last == "POST devices/current/test/ first")
    }

    @Test func ticketPushOpensVehiclesAndPreviewDoesNotNavigate() {
        func destination(_ value: String) -> NotificationPresenter.Destination? {
            let content = UNMutableNotificationContent()
            content.userInfo = ["destination": value]
            return .init(request: UNNotificationRequest(identifier: "remote", content: content, trigger: nil))
        }
        #expect(destination("vehicles") == .vehicles)
        #expect(destination("test") == nil)
    }
}
