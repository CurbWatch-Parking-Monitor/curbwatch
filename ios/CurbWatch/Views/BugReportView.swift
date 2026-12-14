import SentrySwift
import SwiftUI

struct BugReportView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if SentrySDK.isEnabled {
            SentrySDK.FeedbackFormView { config in
                config.configureForm = Monitoring.configureBugReport
            }
            .sentryReplayMask()
        } else {
            ContentUnavailableView {
                Label("Bug reporting is unavailable", systemImage: "ladybug")
            } description: {
                Text("You can report the issue by emailing hello@curbwatch.io.")
            } actions: {
                Button("Done") { dismiss() }
            }
        }
    }
}
