import Foundation
import MarketplaceKit
import SentrySwift
import Testing
@testable import CurbWatch

@Suite struct MonitoringTests {
    @Test func distributedBuildsNeverReplaySessionsOrErrors() {
        #expect(!Monitoring.Environment.testflight.allowsReplay)
        #expect(!Monitoring.Environment.production.allowsReplay)
        #if DEBUG
        #expect(Monitoring.Environment.development.allowsReplay)
        #else
        #expect(!Monitoring.Environment.development.allowsReplay)
        #endif
    }

    @Test func installSourceOverridesArchiveLabel() {
        typealias Environment = Monitoring.Environment
        #expect(Environment.resolve(distributor: .testFlight, fallback: "production") == .testflight)
        #expect(Environment.resolve(distributor: .appStore, fallback: "testflight") == .production)
        #expect(Environment.resolve(distributor: .other, fallback: "development") == .development)
        #expect(Environment.resolve(distributor: nil, fallback: "testflight") == .testflight)
        #expect(Environment.resolve(distributor: nil, fallback: "production") == .production)
        #expect(Environment.resolve(distributor: nil, fallback: nil) == .development)
        #expect(Environment.resolve(distributor: nil, fallback: "unknown") == .development)
    }

    @Test func onlyConfirmedTestFlightInstallsCanShowTestPush() {
        typealias Environment = Monitoring.Environment
        #expect(Environment.resolve(distributor: .testFlight, fallback: nil) == .testflight)
        #expect(Environment.resolve(distributor: .appStore, fallback: nil) != .testflight)
        #expect(Environment.resolve(distributor: .other, fallback: nil) != .testflight)
        #expect(Environment.resolve(distributor: nil, fallback: nil) != .testflight)
    }

    @Test func bugReportIncludesAccountAndFeedbackContact() throws {
        let account = AccountUser(id: 42, firstName: " Alex ", lastName: "Van Lee\n", email: " alex@example.org ")
        let report = try #require(Monitoring.BugReport(message: "Map froze", account: account))
        let feedback = report.feedback.serialize()
        #expect(feedback["message"] as? String == "Map froze")
        #expect(feedback["name"] as? String == "Alex Van Lee")
        #expect(feedback["contact_email"] as? String == "alex@example.org")
        let user = try #require(report.scope.serialize()["user"] as? [String: Any])
        #expect(user["id"] as? String == "42")
        #expect(user["name"] as? String == "Alex Van Lee")
        #expect(user["email"] as? String == "alex@example.org")
        #expect(user["data"] as? [String: String] == ["first_name": "Alex", "last_name": "Van Lee"])
    }

    @Test func bugReportsNeverReuseContactDetailsAcrossAccounts() throws {
        let first = AccountUser(id: 1, firstName: "Alex", lastName: "", email: "alex@example.org")
        let original = try #require(Monitoring.BugReport(message: "First", account: first))
        #expect(original.feedback.serialize()["name"] as? String == "Alex")

        let restored = AccountUser(id: 2, firstName: "", lastName: " ", email: "\n")
        let next = try #require(Monitoring.BugReport(message: "Next", account: restored))
        #expect(next.scope.serialize()["user"] as? [String: String] == ["id": "2"])
        #expect(next.feedback.serialize()["contact_email"] == nil)
        #expect(next.feedback.serialize()["name"] == nil)

        let anonymous = try #require(Monitoring.BugReport(message: "Signed out", account: nil))
        #expect(anonymous.scope.serialize()["user"] == nil)
        #expect(anonymous.feedback.serialize()["name"] == nil)
        #expect(anonymous.feedback.serialize()["contact_email"] == nil)
    }

    @Test func bugReportsRespectSentryMessageLimits() {
        #expect(Monitoring.BugReport(message: " \t\n\u{1C}", account: nil) == nil)
        let limit = String(repeating: "e\u{301}", count: 2_048)
        #expect(Monitoring.BugReport(message: limit, account: nil) != nil)
        #expect(Monitoring.BugReport(message: limit + "!", account: nil) == nil)
    }

    @Test func operationNamesExcludeIdentifiers() {
        let url = MobileAPI.base.appendingPathComponent("vehicles/private-id/")
        #expect(Monitoring.operation(for: url) == "Vehicles")
        let rankings = MobileAPI.base.appendingPathComponent("streets/leaderboards/")
        #expect(Monitoring.operation(for: rankings) == "Street rankings")
        #expect(Monitoring.operation(for: MobileAPI.base.appendingPathComponent("private-id")) == "API")
    }

    @Test func configuration() {
        let bundled = "https://example@bundle.invalid/1"
        let runtime = "https://example@runtime.invalid/2"
        #expect(Monitoring.dsn(environment: [:], bundled: nil) == nil)
        #expect(Monitoring.dsn(environment: [:], bundled: "$(SENTRY_IOS_DSN)") == nil)
        #expect(Monitoring.dsn(environment: [:], bundled: bundled) == bundled)
        #expect(Monitoring.dsn(environment: ["SENTRY_IOS_DSN": ""], bundled: bundled) == nil)
        #expect(Monitoring.dsn(environment: ["SENTRY_IOS_DSN": runtime], bundled: bundled) == runtime)
    }
}
