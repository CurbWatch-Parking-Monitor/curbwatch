import SwiftUI
import UIKit

/// Plays the launch splash once per launch, in a window of its own above the app's.
///
/// The panel is a sheet, and UIKit presents sheets above everything else in the app's
/// window, so the splash can't be an overlay there. The app loads beneath it meanwhile, so
/// the map and panel are ready when the splash fades away. The launch screen is the
/// splash's first frame (`LaunchBackground`), so the hand-off from iOS is seamless.
@MainActor
enum LaunchSplash {
    private static var window: UIWindow?
    private static var observer: NSObjectProtocol?

    /// Call from the app's `init`. The splash goes up as the first scene comes on screen,
    /// before the app's own window draws anything, so the map never shows ahead of it. With
    /// several windows open (iPhone Duo), it plays in the one in front.
    static func prepare() {
        #if DEBUG
        // Allow quick iteration in Xcode without changing normal cold launches.
        guard !ProcessInfo.processInfo.arguments.contains("-CWSkipSplash"), VehiclesDemo.page == nil else { return }
        #endif
        observer = NotificationCenter.default.addObserver(
            forName: UIScene.willEnterForegroundNotification, object: nil, queue: .main
        ) { notification in
            let scene = notification.object as? UIWindowScene
            MainActor.assumeIsolated { play(in: scene) }
        }
    }

    private static func play(in scene: UIWindowScene?) {
        guard let scene, let observer else { return }
        NotificationCenter.default.removeObserver(observer)
        self.observer = nil

        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.backgroundColor = .clear
        let host = UIHostingController(rootView: LaunchSplashView { finish() })
        host.view.backgroundColor = .clear
        window.rootViewController = host
        window.isHidden = false
        // Draw the first frame now, so it's on screen in the same pass as the app's first frame.
        window.layoutIfNeeded()
        self.window = window
    }

    private static func finish() {
        window?.isHidden = true
        window = nil
    }
}
