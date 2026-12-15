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

    @Test func bugReportsOnlyAskForADescription() {
        let form = SentryUserFeedbackFormConfiguration()
        form.enableScreenshot = true
        Monitoring.configureBugReport(form)
        #expect(!form.useSentryUser)
        #expect(!form.showName)
        #expect(!form.showEmail)
        #expect(!form.enableScreenshot)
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
