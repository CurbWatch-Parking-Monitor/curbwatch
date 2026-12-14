import Foundation
import Testing
@testable import CurbWatch

@Suite struct MonitoringTests {
    @Test func localBuildsNeverDefaultToProduction() {
        #expect(!Monitoring.isProduction(bundled: nil))
        #expect(!Monitoring.isProduction(bundled: "development"))
        #expect(!Monitoring.isProduction(bundled: ""))
        #if DEBUG || targetEnvironment(simulator)
        #expect(!Monitoring.isProduction(bundled: "production"))
        #else
        #expect(Monitoring.isProduction(bundled: "production"))
        #endif
    }

    @Test func operationNamesExcludeIdentifiers() {
        let url = MobileAPI.base.appendingPathComponent("vehicles/private-id/")
        #expect(Monitoring.operation(for: url) == "Vehicles")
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
