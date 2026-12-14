import SwiftUI

struct LegalLinks: View {
    var body: some View {
        Section {
            Link("Privacy Policy", destination: MobileAPI.privacyURL)
            Link("Terms and Conditions", destination: MobileAPI.termsURL)
        }
    }
}

struct AccountPushSettings: View {
    @Environment(AccountSession.self) private var account

    var body: some View {
        Section {
            Toggle("Monitored vehicle alerts", isOn: Binding(
                get: { account.wantsPush },
                set: { enabled in Task { await account.updatePush(enabled) } }
            ))
            if account.permissionDenied {
                Link("Allow notifications in Settings", destination: URL(string: UIApplication.openNotificationSettingsURLString)!)
            }
            if let message = account.pushError {
                Text(message).foregroundStyle(.red)
                Button("Retry") { Task { await account.updatePush(account.wantsPush) } }
            }
        } footer: {
            Text("Alerts cover vehicles monitored by your account. Plates saved only on this phone aren’t enrolled automatically.")
        }
    }
}
