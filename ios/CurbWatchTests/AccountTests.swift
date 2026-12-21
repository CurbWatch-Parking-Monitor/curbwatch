import Foundation
import Testing
@testable import CurbWatch

private final class MemoryVault: AccountVault {
    var value: AccountGrant?
    var locked = false
    func load() throws -> AccountGrant? {
        if locked { throw AccountError.storage }
        return value
    }
    func store(_ grant: AccountGrant?) throws {
        if locked { throw AccountError.storage }
        value = grant
    }
}

private let sampleUser = AccountUser(id: 8, firstName: "Alex", lastName: "Example", email: "alex@example.org")
private let sampleGrant = AccountGrant(token: "test-session", expiresAt: .now.addingTimeInterval(3600), user: sampleUser)
private let sampleForm = AccountForm(first: " Alex ", last: "Example", email: " alex@example.org ", password: " spaces preserved ",
                                     acceptedPrivacy: true, acceptedTerms: true)

private func reply(_ request: URLRequest, _ status: Int, _ body: String = "") -> (Data, URLResponse) {
    (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
}

@MainActor
@Suite struct AccountTests {
    @Test func confirmedDeletionRevokesOnlyTheSignedInAccount() async throws {
        let vault = MemoryVault()
        let session = AccountSession(api: AccountAPI { request in
            if request.httpMethod == "GET" {
                return reply(request, 200, String(decoding: try JSONEncoder().encode(sampleUser), as: UTF8.self))
            }
            #expect(request.url?.absoluteString == "https://api.curbwatch.io/api/v1/auth/delete-account/")
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-session")
            let body = try JSONDecoder().decode([String: String].self, from: #require(request.httpBody))
            #expect(body == ["current_password": " valid password "])
            return reply(request, 204)
        }, vault: vault)
        vault.value = sampleGrant
        // Restore using a local profile response before issuing the deletion.
        await session.resume()
        #expect(!session.shouldWelcome(seenTips: []))
        try await session.deleteAccount(password: " valid password ")
        #expect(vault.value == nil && session.user == nil)
        #expect(session.deletionConfirmed && !session.busy)
    }

    @Test(arguments: [200, 202, 400, 401, 404, 429, 500])
    func deletionRequiresAnExplicitServerConfirmation(status: Int) async {
        let vault = MemoryVault()
        vault.value = sampleGrant
        let session = AccountSession(api: AccountAPI { request in
            if request.httpMethod == "GET" {
                return reply(request, 200, String(decoding: try JSONEncoder().encode(sampleUser), as: UTF8.self))
            }
            return reply(request, status, #"{"current_password":["Incorrect current password."]}"#)
        }, vault: vault)
        await session.resume()
        await #expect(throws: AccountError.self) { try await session.deleteAccount(password: "incorrect") }
        #expect(!session.deletionConfirmed && !session.busy)
        #expect((session.user == nil) == (status == 401))
        #expect((vault.value == nil) == (status == 401))
    }

    @Test func deletionRequiresAPasswordBeforeSending() async {
        let api = AccountAPI { _ in
            Issue.record("An empty password must never reach the server")
            throw URLError(.badURL)
        }
        await #expect(throws: AccountError.self) { try await api.deleteAccount(token: "test", password: "") }
    }

    @Test func firstLaunchRequiresAuthentication() async {
        let session = AccountSession(api: AccountAPI { _ in
            Issue.record("No requests expected without a stored account")
            throw URLError(.badURL)
        }, vault: MemoryVault())
        await session.resume()
        #expect(!session.needsRestore)
        #expect(session.user == nil)
    }

    @Test(arguments: [true, false])
    func registrationAndLoginMatchTheAPI(registering: Bool) async throws {
        let vault = MemoryVault()
        var form = sampleForm
        form.registering = registering
        form.verificationCode = "012345"
        let session = AccountSession(api: AccountAPI { request in
            let action = registering ? "signup" : "login"
            #expect(request.url?.absoluteString == "https://api.curbwatch.io/api/v1/auth/\(action)/")
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            let values = try JSONDecoder().decode([String: String].self, from: #require(request.httpBody))
            var expected = ["email": "alex@example.org", "password": " spaces preserved "]
            if registering {
                expected["first_name"] = "Alex"
                expected["last_name"] = "Example"
                expected["code"] = "012345"
            }
            expected["privacy_version"] = AccountDocuments.bundled?.privacy.version
            expected["terms_version"] = AccountDocuments.bundled?.terms.version
            #expect(values == expected)
            let expiry = registering ? "2099-01-01T10:00:00.123456Z" : "2099-01-01T10:00:00Z"
            return reply(request, registering ? 201 : 200, """
            {"token":"test-session","expires_at":"\(expiry)","user":{"id":8,"first_name":"Alex","last_name":"Example","email":"alex@example.org"}}
            """)
        }, vault: vault)
        await session.resume()
        await session.authenticate(form)
        #expect(session.shouldWelcome(seenTips: []) == registering)
        #expect(!session.shouldWelcome(seenTips: [.welcome]))
        #expect(!session.takeTour())
        session.respondToWelcome(startTour: true)
        #expect(!session.shouldWelcome(seenTips: []))
        #expect(session.takeTour() == registering)
        #expect(!session.takeTour())
        #expect(session.user == sampleUser)
        #expect(vault.value?.token == "test-session")
        #expect(session.message == nil)
    }

    @Test(arguments: [true, false])
    func bothDocumentsRequiredBeforeNetwork(registering: Bool) async {
        let vault = MemoryVault()
        let session = AccountSession(api: AccountAPI { _ in
            Issue.record("Incomplete agreement must not issue an authentication request")
            throw URLError(.badURL)
        }, vault: vault)
        #expect(!AccountForm().acceptedPrivacy && !AccountForm().acceptedTerms)
        await session.resume()
        for (privacy, terms) in [(false, false), (true, false), (false, true)] {
            var form = sampleForm
            form.registering = registering
            form.acceptedPrivacy = privacy
            form.acceptedTerms = terms
            await session.authenticate(form)
            #expect(session.message?.contains("Privacy Policy") == true)
            #expect(session.user == nil && vault.value == nil)
        }
    }

    @Test func skipWelcomeKeepsTheSessionWithoutStartingTheTour() async {
        var form = sampleForm
        form.registering = true
        form.verificationCode = "012345"
        let session = AccountSession(api: AccountAPI { request in
            reply(request, 201, """
            {"token":"test-session","expires_at":"2099-01-01T10:00:00Z","user":{"id":8,"first_name":"Alex","last_name":"Example","email":"alex@example.org"}}
            """)
        }, vault: MemoryVault())
        await session.resume()
        await session.authenticate(form)
        #expect(session.shouldWelcome(seenTips: []))
        session.respondToWelcome(startTour: false)
        session.respondToWelcome(startTour: true)
        #expect(session.signedIn && !session.takeTour())
        #expect(!session.shouldWelcome(seenTips: []))
        #expect(FirstRunTour.accountTips == [.welcome, .search, .risk, .hourly, .parked, .vehicles, .discover])
    }

    @Test func returningWithoutSavedTipsNeverRestartsAnInterruptedTour() async {
        let vault = MemoryVault()
        let api = AccountAPI { request in
            switch request.url?.lastPathComponent {
            case "me": return reply(request, 200, String(decoding: try JSONEncoder().encode(sampleUser), as: UTF8.self))
            case "logout": return reply(request, 204)
            case "signup", "login":
                return reply(request, request.url?.lastPathComponent == "signup" ? 201 : 200, """
                {"token":"test-session","expires_at":"2099-01-01T10:00:00Z","user":{"id":8,"first_name":"Alex","last_name":"Example","email":"alex@example.org"}}
                """)
            default: throw URLError(.badURL)
            }
        }
        var form = sampleForm
        form.registering = true
        form.verificationCode = "012345"
        let first = AccountSession(api: api, vault: vault)
        await first.resume()
        await first.authenticate(form)
        #expect(first.shouldWelcome(seenTips: []))
        first.respondToWelcome(startTour: true)
        #expect(first.tourPending)

        // Relaunch before the first tip could be saved, then sign out and back in.
        let returning = AccountSession(api: api, vault: vault)
        await returning.resume()
        #expect(returning.signedIn && !returning.shouldWelcome(seenTips: []))
        #expect(!returning.takeTour())
        await returning.signOut()
        #expect(!returning.signedIn)
        await returning.authenticate(sampleForm)
        #expect(returning.signedIn && !returning.shouldWelcome(seenTips: []))
        returning.respondToWelcome(startTour: true)
        #expect(!returning.takeTour())
    }

    @Test func signupRequestsProofBeforeOpeningTheAccount() async throws {
        var form = sampleForm
        form.registering = true
        let vault = MemoryVault()
        let session = AccountSession(api: AccountAPI { request in
            #expect(request.url?.path == "/api/v1/auth/signup/code")
            let fields = try JSONDecoder().decode([String: String].self, from: #require(request.httpBody))
            #expect(fields["code"] == nil && fields["email"] == "alex@example.org")
            return reply(request, 202)
        }, vault: vault)
        await session.resume()
        let sent = await session.sendSignupCode(form)
        #expect(sent && !session.signedIn && vault.value == nil)
        for value in ["", "abc123", "１２３４５６", "00000", "1234567"] {
            form.verificationCode = value
            await session.authenticate(form)
            #expect(session.message?.contains("six-digit") == true)
            #expect(!session.shouldWelcome(seenTips: []) && vault.value == nil)
        }
    }

    @Test(arguments: [404, 405, 503])
    func signupStopsIfVerificationIsUnavailable(status: Int) async {
        var form = sampleForm
        form.registering = true
        let vault = MemoryVault()
        let session = AccountSession(api: AccountAPI { request in
            #expect(request.url?.path == "/api/v1/auth/signup/code")
            return reply(request, status)
        }, vault: vault)
        await session.resume()
        let sent = await session.sendSignupCode(form)
        #expect(!sent && !session.signedIn && !session.shouldWelcome(seenTips: []))
        #expect(vault.value == nil && !session.busy)
        #expect(session.message?.contains("Email verification is unavailable") == true)
    }

    @Test func rejectsIncompleteForms() throws {
        var form = sampleForm
        form.registering = true
        form.first = " "
        #expect(throws: AccountError.self) { try form.fields() }
        form.first = "Alex"
        form.password = "short"
        #expect(throws: AccountError.self) { try form.fields() }
        form.registering = false
        form.email = "bad"
        #expect(throws: AccountError.self) { try form.fields() }
    }

    @Test func duplicateEmailStaysOnTheForm() async {
        let session = AccountSession(api: AccountAPI { request in
            reply(request, 400, #"{"email":["This email is taken."]}"#)
        }, vault: MemoryVault())
        var form = sampleForm
        form.registering = true
        await session.resume()
        let sent = await session.sendSignupCode(form)
        #expect(!sent && session.user == nil)
        #expect(session.message == "This email is taken.")
        #expect(!session.busy)
    }

    @Test func resetMatchesMobileAPIAndKeepsLeadingZeros() async throws {
        let api = AccountAPI { request in
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            let fields = try JSONDecoder().decode([String: String].self, from: #require(request.httpBody))
            if request.url?.lastPathComponent == "password-reset" {
                #expect(request.url?.absoluteString == "https://api.curbwatch.io/api/v1/auth/password-reset/")
                #expect(fields == ["email": "alex@example.org"])
                return reply(request, 202)
            }
            #expect(request.url?.absoluteString == "https://api.curbwatch.io/api/v1/auth/password-reset/confirm/")
            #expect(fields == ["email": "alex@example.org", "code": "00123456", "new_password": " spaces preserved "])
            return reply(request, 204)
        }
        try await api.requestReset(email: sampleForm.email)
        try await api.confirmReset(email: sampleForm.email, code: " 00123456\n", newPassword: sampleForm.password)
    }

    @Test func invalidRecoveryInputDoesNotSpendAnAttempt() async {
        let api = AccountAPI { _ in
            Issue.record("Invalid input should not go to the server")
            throw URLError(.badURL)
        }
        await #expect(throws: AccountError.self) { try await api.requestReset(email: "bad") }
        for code in ["1", "123456789", "1234567A", "１２３４５６７８"] {
            await #expect(throws: AccountError.self) {
                try await api.confirmReset(email: sampleForm.email, code: code, newPassword: sampleForm.password)
            }
        }
        await #expect(throws: AccountError.self) {
            try await api.confirmReset(email: sampleForm.email, code: "00123456", newPassword: "short")
        }
    }

    @Test func resetRejectsUnexpectedResponsesAndExplainsRecoveryErrors() async {
        for status in [200, 204, 429, 503] {
            let api = AccountAPI { reply($0, status) }
            await #expect(throws: AccountError.self) { try await api.requestReset(email: sampleForm.email) }
        }
        for (status, body, message) in [
            (400, #"{"detail":"Invalid or expired code."}"#, "invalid or expired"),
            (400, #"{"new_password":["This password is too common."]}"#, "too common"),
            (429, "", "Too many attempts"),
            (202, "", "Couldn’t reach")
        ] {
            let api = AccountAPI { reply($0, status, body) }
            do {
                try await api.confirmReset(email: sampleForm.email, code: "12345678", newPassword: sampleForm.password)
                Issue.record("Only 204 confirms a password reset")
            } catch {
                #expect(error.localizedDescription.contains(message))
            }
        }
    }

    @Test func keychainRoundTripAndLogout() async throws {
        let vault = AccountKeychain(service: "CurbWatchTests.\(UUID())")
        defer { try? vault.store(nil) }
        try vault.store(sampleGrant)
        try vault.store(sampleGrant)
        let storedGrant = try vault.load()
        let credentials = try #require(storedGrant)
        #expect(credentials.user.id == sampleUser.id)
        #expect(credentials.user.email.isEmpty && credentials.user.firstName.isEmpty && credentials.user.lastName.isEmpty)
        let session = AccountSession(api: AccountAPI { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-session")
            if request.httpMethod == "GET" {
                #expect(request.url?.lastPathComponent == "me")
                return reply(request, 200, #"{"id":8,"first_name":"Alex","last_name":"Example","email":"alex@example.org"}"#)
            }
            #expect(request.url?.lastPathComponent == "logout")
            #expect(request.httpMethod == "POST")
            return reply(request, 204)
        }, vault: vault)
        await session.resume()
        #expect(session.user == sampleUser)
        await session.signOut()
        #expect(session.user == nil)
        #expect(try vault.load() == nil)
    }

    private func restoredSession() async -> AccountSession {
        let vault = MemoryVault()
        vault.value = sampleGrant
        let session = AccountSession(api: AccountAPI { request in
            reply(request, 200, #"{"id":8,"first_name":"Alex","last_name":"Example","email":"alex@example.org"}"#)
        }, vault: vault)
        await session.resume()
        return session
    }

    @Test func openingRecoversFromBriefConnectivityFailures() async throws {
        let session = await restoredSession()
        var requests = 0
        var delays: [Duration] = []
        let snapshot = try await session.snapshot(initial: true, fetch: {
            requests += 1
            if requests == 1 { throw URLError(.networkConnectionLost) }
            if requests == 2 { throw MobileAPI.Failure(503, Data()) }
            return AccountStorage(cars: [], profile: DriverPreferences(name: "Alex"),
                                  current: nil, pushRegistered: nil)
        }, pause: { delays.append($0) })
        #expect(requests == 3)
        #expect(delays == [.milliseconds(400), .milliseconds(1200)])
        #expect(snapshot.profile.name == "Alex")
        #expect(session.signedIn)
    }

    @Test func accountReadsStopAfterBoundedRetriesAndDoNotRetryThrottling() async {
        let session = await restoredSession()
        for (initial, status, expected) in [(true, 502, 3), (false, 502, 1), (true, 429, 1), (true, 400, 1)] {
            var requests = 0
            do {
                _ = try await session.snapshot(initial: initial, fetch: {
                    requests += 1
                    throw MobileAPI.Failure(status, Data())
                }, pause: { _ in })
                Issue.record("Unexpected account data")
            } catch {
                #expect((error as? MobileAPI.Failure)?.status == status)
            }
            #expect(requests == expected)
            #expect(session.signedIn)
        }
    }

    @Test func openingNeverRetriesRevokedCredentials() async {
        let session = await restoredSession()
        do {
            _ = try await session.snapshot(initial: true, fetch: {
                throw MobileAPI.Failure(401, Data())
            }, pause: { _ in Issue.record("Revoked session retried") })
            Issue.record("Unexpected account data")
        } catch {
            #expect(!session.signedIn)
        }
    }

    @Test func signingOutDuringBackoffStopsThePendingAccountRead() async {
        let session = await restoredSession()
        var requests = 0
        do {
            _ = try await session.snapshot(initial: true, fetch: {
                requests += 1
                throw URLError(.notConnectedToInternet)
            }, pause: { _ in await session.signOut() })
            Issue.record("Unexpected account data")
        } catch {
            #expect(error is CancellationError)
        }
        #expect(requests == 1)
    }

    @Test func revokedSessionIsCleared() async {
        let vault = MemoryVault()
        vault.value = sampleGrant
        let session = AccountSession(api: AccountAPI { reply($0, 401) }, vault: vault)
        await session.resume()
        #expect(session.user == nil)
        #expect(vault.value == nil)
        #expect(session.message != nil)
    }

    @Test func expiredSessionCannotRestoreOffline() async {
        let vault = MemoryVault()
        vault.value = AccountGrant(token: "expired", expiresAt: .distantPast, user: sampleUser)
        let session = AccountSession(api: AccountAPI { _ in
            Issue.record("Expired credentials should never be sent")
            throw URLError(.badURL)
        }, vault: vault)
        await session.resume()
        #expect(session.user == nil)
        #expect(vault.value == nil)
    }

    @Test func offlinePreservesAnUnexpiredSessionUntilSignOut() async {
        let vault = MemoryVault()
        vault.value = sampleGrant
        let session = AccountSession(api: AccountAPI { _ in throw URLError(.notConnectedToInternet) }, vault: vault)
        await session.resume()
        #expect(session.user == sampleUser)
        await session.signOut()
        #expect(session.user == nil)
        #expect(vault.value == nil)
        #expect(session.message != nil)
    }
}
