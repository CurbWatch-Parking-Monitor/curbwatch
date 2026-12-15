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
    var vehicles: [Vehicle]? = nil
    @State private var isTestFlight = false

    var body: some View {
        Section {
            if let vehicles {
                NavigationLink {
                    MonitoringView(vehicles: vehicles)
                } label: {
                    Label("Ticket monitoring", systemImage: "car")
                }
            }
            TicketPushControls(showTest: isTestFlight)
        } header: {
            Text("Monitored vehicles")
        } footer: {
            Text("Get new tickets and status changes on this iPhone even when CurbWatch is closed. The first check saves existing tickets without alerting you.")
        }
        .task {
            // The same archive can ship to the App Store. Never trust its build label.
            isTestFlight = await Monitoring.Environment.current(fallback: nil) == .testflight
        }
    }
}

struct TicketPushControls: View {
    @Environment(AccountSession.self) private var account
    let showTest: Bool

    var body: some View {
        let push = account.push
        Toggle(isOn: Binding(
            get: { push.enabled },
            set: { enabled in Task { await push.update(enabled) } }
        )) {
            Label("Push alerts for monitored vehicles", systemImage: "bell.badge")
        }
        switch push.state {
        case .off: EmptyView()
        case .registering:
            HStack {
                ProgressView()
                Text("Registering this iPhone…")
            }
        case .denied:
            Link("Allow notifications in Settings", destination: URL(string: UIApplication.openNotificationSettingsURLString)!)
        case .failed(let message):
            Text(message).foregroundStyle(.red)
            Button("Retry") { Task { await push.update(push.enabled) } }
        case .registered:
            if showTest {
                Button {
                    Task { await push.test() }
                } label: {
                    HStack {
                        Label(push.testing ? "Queuing test…" : "Send test push", systemImage: "paperplane")
                        Spacer()
                        Text("TestFlight").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .disabled(push.testing)
                if let message = push.testMessage {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }
}
