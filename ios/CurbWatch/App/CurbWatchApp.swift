import SwiftUI

@main
struct CurbWatchApp: App {
    // Background and foreground checks must join the same queue and write the same archive.
    @State private var model = RiskModel()
    @State private var account = AccountSession()

    init() {
        LaunchSplash.prepare()
    }

    var body: some Scene {
        let garage = model.garage
        WindowGroup {
            AccountRoot(model: model)
                .environment(account)
        }
        .backgroundTask(.appRefresh(TicketRefresh.identifier)) {
            await TicketRefresh.run(in: garage)
        }
    }
}
