import SentrySwift
import SwiftUI

@main
struct CurbWatchApp: App {
    @UIApplicationDelegateAdaptor(PushDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase
    @AppStorage("offlineGuest") private var guest = false
    private let account = MobileAccount.shared

    init() {
        Monitoring.start()
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if account.signedIn || guest || demo {
                    RiskHomeView()
                } else {
                    NavigationStack { AccountView(continueAsGuest: { guest = true }) }
                        .sentryReplayMask()
                }
            }
            .onChange(of: account.signedIn) { _, signedIn in
                if signedIn { guest = false }
            }
            .task(id: phase) {
                if phase == .active { await account.resume() }
            }
        }
    }

    private var demo: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-CWVehiclesDemo")
        #else
        false
        #endif
    }
}
