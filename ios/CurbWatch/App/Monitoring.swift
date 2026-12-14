import Foundation
import MapKit
import SentrySwift

enum Monitoring {
    static func dsn(environment: [String: String], bundled: String?) -> String? {
        // An explicit empty override disables monitoring, including in a configured build.
        let value = (environment["SENTRY_IOS_DSN"] ?? bundled ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URLComponents(string: value), url.scheme == "https",
              url.host != nil, url.user != nil, url.password == nil else { return nil }
        return value
    }

    static func isProduction(bundled: String?) -> Bool {
        #if DEBUG || targetEnvironment(simulator)
        false
        #else
        bundled == "production"
        #endif
    }

    static func start() {
        let environment = ProcessInfo.processInfo.environment
        let info = Bundle.main.infoDictionary
        guard environment["XCTestConfigurationFilePath"] == nil,
              let dsn = dsn(environment: environment, bundled: info?["SentryDSN"] as? String)
        else { return }
        let production = isProduction(bundled: info?["SentryEnvironment"] as? String)

        SentrySDK.start { options in
            options.dsn = dsn
            options.environment = production ? "production" : "development"
            options.tracesSampleRate = production ? 0.1 : 1.0
            options.configureProfiling = { profile in
                profile.sessionSampleRate = production ? 0.1 : 1
                profile.lifecycle = .trace
                profile.profileAppStarts = true
            }
            options.enableMetricKit = true
            options.sessionReplay.sessionSampleRate = production ? 0.01 : 1
            options.sessionReplay.onErrorSampleRate = 1
            options.sessionReplay.maskAllText = true
            options.sessionReplay.maskAllImages = true
            options.sessionReplay.maskedViewClasses = [MKMapView.self]
            options.sessionReplay.networkCaptureBodies = false

            // Instrument only our API below. Portal requests may contain private identifiers.
            options.sendDefaultPii = false
            options.enableNetworkTracking = false
            options.enableNetworkBreadcrumbs = false
            options.enableCaptureFailedRequests = false
            options.tracePropagationTargets = []
            options.enableAutoBreadcrumbTracking = false
            options.enableUserInteractionTracing = false
            options.enableFileIOTracing = false
        }
        SentrySDK.replay.pauseTouchTracking()
    }

    static func operation(for url: URL?) -> String {
        // Never use dynamic segments (vehicle IDs, street identifiers) as span names.
        switch url?.pathComponents.dropFirst(3).first {
        case "auth": "Account"
        case "devices": "Push registration"
        case "streets": "Nearby streets"
        case "parking": "Parking"
        case "vehicles": "Vehicles"
        case "tickets": "Tickets"
        case "notifications": "Notifications"
        default: "API"
        }
    }

    static func send(_ request: URLRequest, using session: URLSession) async throws -> (Data, URLResponse) {
        guard SentrySDK.isEnabled, request.url?.host == MobileAPI.base.host,
              request.url?.scheme == "https" else { return try await session.data(for: request) }

        // Group requests by operation without collecting URLs, bodies or account IDs.
        var traced = request
        let span = SentrySDK.startTransaction(name: operation(for: request.url), operation: "http.client")
        traced.setValue(span.toTraceHeader().value(), forHTTPHeaderField: "sentry-trace")
        traced.setValue(span.baggageHttpHeader(), forHTTPHeaderField: "baggage")
        do {
            let result = try await session.data(for: traced)
            let status = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
            span.setData(value: status, key: "http.response.status_code")
            SentrySDK.metrics.count("curbwatch.api.responses", value: 1,
                                    options: .init(attributes: ["status": status]))
            if status >= 500 || status == 0 {
                SentrySDK.logger.error("CurbWatch API failure", attributes: ["http.response.status_code": status])
                SentrySDK.capture(error: NSError(domain: "CurbWatch.API", code: status)) { scope in
                    scope.span = span
                }
                span.finish(status: .internalError)
            } else {
                span.finish(status: status >= 400 ? .invalidArgument : .ok)
            }
            return result
        } catch {
            let cancelled = (error as? URLError)?.code == .cancelled || error is CancellationError
            span.finish(status: cancelled ? .cancelled : .unavailable)
            if !cancelled { SentrySDK.metrics.count("curbwatch.api.transport_failures") }
            throw error
        }
    }
}
