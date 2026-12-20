import SentrySwift
import SwiftUI

@main
struct CurbWatchApp: App {
    @UIApplicationDelegateAdaptor(PushDelegate.self) private var delegate
    // Background and foreground checks must join the same queue and share account state.
    @State private var model = RiskModel()
    @State private var account = AccountSession.shared

    init() {
        Monitoring.start()
        LaunchSplash.prepare()
    }

    var body: some Scene {
        let garage = model.garage
        WindowGroup {
            AccountRoot(model: model)
                .environment(account)
        }
        .backgroundTask(.appRefresh(OfflineMaps.refreshID)) {
            await model.maps.refresh()
        }
        .backgroundTask(.appRefresh(TicketRefresh.identifier)) {
            await TicketRefresh.run(in: garage)
        }
    }
}
