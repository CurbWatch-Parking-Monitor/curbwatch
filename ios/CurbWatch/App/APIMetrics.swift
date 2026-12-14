// Sentry 9 exposes its metrics client as a mutable static property without
// concurrency annotations. Serialize our reads and never replace the client.
@preconcurrency import SentrySwift

@MainActor
enum APIMetrics {
    static func response(status: Int) {
        SentrySDK.metrics.count("curbwatch.api.responses", value: 1,
                                options: .init(attributes: ["status": status]))
    }

    static func transportFailure() {
        SentrySDK.metrics.count("curbwatch.api.transport_failures")
    }
}
