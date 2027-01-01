import UIKit
import HealthKit

@UIApplicationMain
class AppDelegate: UIResponder, UIApplicationDelegate {

    var window: UIWindow?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        // Taps on coach reminders route into the app (PushRouter).
        PushRouter.shared.install()
        CuePrefs.applyToLockedPhone()
        WatchBridge.shared.start()
        LockScreenActions.install()
        return true
    }

    // The watch app's workout permission (practice mode) is asked here, on
    // the iPhone, as it is for any companion watch app.
    func applicationShouldRequestHealthAuthorization(_ application: UIApplication) {
        HKHealthStore().handleAuthorizationForExtension { _, _ in }
    }

    func application(_ application: UIApplication,
                     configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        // A TV (before iOS 27; from 27 the live screen registers it): the
        // player board, never a second copy of the app.
        if connectingSceneSession.role == .windowExternalDisplayNonInteractive {
            let board = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
            board.delegateClass = BoardSceneDelegate.self
            return board
        }
        let config = UISceneConfiguration(name: "Default Configuration",
                                          sessionRole: connectingSceneSession.role)
        config.delegateClass = SceneDelegate.self
        return config
    }

    // APNs device token for server-sent live practice alerts; LiveStore
    // registers it for the session it's showing (LivePushRegistration).
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        NotificationCenter.default.post(name: .ropDeviceToken, object: deviceToken.map { String(format: "%02x", $0) }.joined())
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // No push entitlement (unsigned build) or no network: the iPhone keeps
        // scheduling its own alerts.
    }
}
