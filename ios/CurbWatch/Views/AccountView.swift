import SwiftUI

struct LegalLinks: View {
    @State private var document: AccountDocument?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button("Privacy Policy") { document = .privacy }
            Button("Terms and Conditions") { document = .terms }
        }
        .buttonStyle(.borderless)
        .sheet(item: $document) { LegalReader(document: $0) }
    }
}

struct AccountPushSettings: View {
    let model: RiskModel
    @State private var isTestFlight = false

    var body: some View {
        Section {
            if AccountSession.shared.signedIn {
                NavigationLink {
                    MonitoringView(model: model)
                } label: {
                    Label("Ticket monitoring", systemImage: "car")
                }
            }
            TicketPushControls(showTest: isTestFlight)
        } header: {
            Text("Ticket alerts")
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
            Text("Allow notifications for CurbWatch in iPhone Settings.")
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
