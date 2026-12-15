import Foundation
import MapKit
import MarketplaceKit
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

    enum Environment: String, Sendable {
        case development, testflight, production

        var allowsReplay: Bool {
            #if DEBUG
            self == .development
            #else
            // A release must stay private even if the installer cannot be identified.
            false
            #endif
        }

        static func current(fallback: String?) async -> Self {
            let distributor = try? await AppDistributor.current
            return resolve(distributor: distributor, fallback: fallback)
        }

        // A TestFlight build may later ship in the App Store unchanged.
        static func resolve(distributor: AppDistributor?, fallback: String?) -> Self {
            switch distributor {
            case .testFlight: .testflight
            case .appStore: .production
            default: Self(rawValue: fallback ?? "") ?? .development
            }
        }
    }

    @MainActor
    static func start() {
        let environment = ProcessInfo.processInfo.environment
        let info = Bundle.main.infoDictionary
        guard environment["XCTestConfigurationFilePath"] == nil,
              let dsn = dsn(environment: environment, bundled: info?["SentryDSN"] as? String)
        else { return }

        #if DEBUG || targetEnvironment(simulator)
        configure(dsn: dsn, environment: .development)
        #else
        let fallback = info?["SentryEnvironment"] as? String
        Task { @MainActor in
            let channel = await Environment.current(fallback: fallback)
            configure(dsn: dsn, environment: channel)
        }
        #endif
    }

    private static func configure(dsn: String, environment: Environment) {
        let distributed = environment != .development
        SentrySDK.start { options in
            options.dsn = dsn
            options.environment = environment.rawValue
            options.tracesSampleRate = distributed ? 0.1 : 1.0
            options.configureProfiling = { profile in
                profile.sessionSampleRate = distributed ? 0.1 : 1
                profile.lifecycle = .trace
                profile.profileAppStarts = true
            }
            options.enableMetricKit = true
            options.sessionReplay.sessionSampleRate = environment.allowsReplay ? 1 : 0
            options.sessionReplay.onErrorSampleRate = environment.allowsReplay ? 1 : 0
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
        if environment.allowsReplay { SentrySDK.replay.pauseTouchTracking() }
    }

    struct BugReport {
        static let messageLimit = 4_096
        let feedback: SentryFeedback
        let scope = Scope()

        static func validMessage(_ message: String) -> Bool {
            // Sentry counts Unicode scalars and treats the ASCII separators as whitespace.
            message.unicodeScalars.count <= messageLimit && message.unicodeScalars.contains {
                !$0.properties.isWhitespace && !(0x1C...0x1F).contains($0.value)
            }
        }

        init?(message: String, account: AccountUser?) {
            guard Self.validMessage(message) else { return nil }
            let reporter = account.map { account in
                let user = User(userId: String(account.id))
                let first = account.firstName.trimmingCharacters(in: .whitespacesAndNewlines)
                let last = account.lastName.trimmingCharacters(in: .whitespacesAndNewlines)
                let email = account.email.trimmingCharacters(in: .whitespacesAndNewlines)
                // Restored sessions have only an ID until the account refresh succeeds.
                let name = [first, last].filter { !$0.isEmpty }.joined(separator: " ")
                if !name.isEmpty {
                    user.name = name
                    user.data = ["first_name": first, "last_name": last].filter { !$0.value.isEmpty }
                }
                if !email.isEmpty { user.email = email }
                return user
            }
            feedback = SentryFeedback(message: message, name: reporter?.name, email: reporter?.email, source: .custom)
            scope.setUser(reporter)
        }

        func send() {
            // Sentry 9's feedback API has no scope argument. Keep identity local to this capture.
            SentrySDK.internal.scope.withCurrentScope(scope) {
                SentrySDK.capture(feedback: feedback)
            }
        }
    }

    static func operation(for url: URL?) -> String {
        // Never use dynamic segments (vehicle IDs, street identifiers) as span names.
        switch url?.pathComponents.dropFirst(3).first {
        case "auth": "Account"
        case "devices": "Push registration"
        case "streets": url?.lastPathComponent == "leaderboards" ? "Street rankings" : "Nearby streets"
        case "parking": "Parking"
        case "vehicles": "Vehicles"
        case "tickets": "Tickets"
        case "notifications": "Notifications"
        default: "API"
        }
    }

    static func send(_ request: URLRequest, using session: URLSession,
                     delegate: (any URLSessionTaskDelegate)? = nil) async throws -> (Data, URLResponse) {
        guard SentrySDK.isEnabled, request.url?.host == MobileAPI.base.host,
              request.url?.scheme == "https" else { return try await session.data(for: request, delegate: delegate) }

        // Group requests by operation without collecting URLs, bodies or account IDs.
        var traced = request
        let span = SentrySDK.startTransaction(name: operation(for: request.url), operation: "http.client")
        traced.setValue(span.toTraceHeader().value(), forHTTPHeaderField: "sentry-trace")
        traced.setValue(span.baggageHttpHeader(), forHTTPHeaderField: "baggage")
        do {
            let result = try await session.data(for: traced, delegate: delegate)
            let status = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
            span.setData(value: status, key: "http.response.status_code")
            await APIMetrics.response(status: status)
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
            if !cancelled { await APIMetrics.transportFailure() }
            throw error
        }
    }
}
