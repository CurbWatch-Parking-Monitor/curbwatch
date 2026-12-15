import SentrySwift
import SwiftUI

struct BugReportView: View {
    @Environment(AccountSession.self) private var account
    @Environment(\.dismiss) private var dismiss
    @State private var message = ""

    var body: some View {
        if SentrySDK.isEnabled {
            NavigationStack {
                Form {
                    Section {
                        TextField("What happened? What did you expect?", text: $message, axis: .vertical)
                            .lineLimit(5...12)
                            .accessibilityIdentifier("io.sentry.feedback.form.message")
                    } header: {
                        Text("Description")
                    } footer: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Leave out plates, ticket numbers and personal details.")
                            let count = message.unicodeScalars.count
                            let limit = Monitoring.BugReport.messageLimit
                            if count > limit {
                                Text("Your report is too long (\(count)/\(limit) characters).")
                                    .foregroundStyle(.red)
                            } else if count >= limit * 9 / 10 {
                                Text("\(count) of \(limit) characters")
                            }
                        }
                    }
                    Section {
                        Button("Send report", action: send)
                            .disabled(!Monitoring.BugReport.validMessage(message))
                            .accessibilityIdentifier("io.sentry.feedback.form.submit")
                    } footer: {
                        if account.user != nil {
                            Text("Your report sends your account ID to Sentry. When available, we include your name and sign-in email so we can send you updates.")
                        }
                    }
                }
                .navigationTitle("Report a bug")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", role: .cancel) { dismiss() }
                            .accessibilityIdentifier("io.sentry.feedback.form.cancel")
                    }
                }
            }
            .sentryReplayMask()
            .onChange(of: account.user?.id) { _, _ in dismiss() }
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

    private func send() {
        guard let report = Monitoring.BugReport(message: message, account: account.user) else { return }
        report.send()
        dismiss()
    }
}
