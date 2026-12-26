import UIKit
import SwiftUI

// The app's window: the native SwiftUI app (Native/RootView). The website is
// no longer loaded inside the app.
class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        Self.styleNavigationBars()
        AuthModel.shared.start()

        let window = UIWindow(windowScene: windowScene)
        let root = RootHostingController(rootView: RootView(auth: .shared))
        root.view.backgroundColor = UIColor(hex: 0x0A1D15)
        window.rootViewController = root
        window.makeKeyAndVisible()
        self.window = window

        // Launched by tapping the email's sign-in link or a helper link.
        for activity in connectionOptions.userActivities { handle(activity) }
        #if DEBUG
        // Simulator QA only: SIMCTL_CHILD_ROP_QA_HELPER_TOKEN opens the helper screen.
        if let t = ProcessInfo.processInfo.environment["ROP_QA_HELPER_TOKEN"], !t.isEmpty,
           let url = URL(string: "https://example.com/live/\(t)") {
            Task { @MainActor in _ = HelperLinks.shared.handle(url: url) }
        }
        #endif
    }

    // Tapped the email's sign-in link with the app already running.
    func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        handle(userActivity)
    }

    private func handle(_ activity: NSUserActivity) {
        guard activity.activityType == NSUserActivityTypeBrowsingWeb, let url = activity.webpageURL else { return }
        Task { @MainActor in
            // A coach's helper link (/live/<token>) opens the helper screen, signed in or not.
            if HelperLinks.shared.handle(url: url) { return }
            AuthModel.shared.handle(url: url)
        }
    }

    // Titles in Barlow Condensed, like the website's screen titles.
    private static func styleNavigationBars() {
        let large = UIFont(name: "BarlowCondensed-Black", size: 36) ?? .systemFont(ofSize: 34, weight: .black)
        let inline = UIFont(name: "BarlowCondensed-Bold", size: 20) ?? .systemFont(ofSize: 17, weight: .bold)
        let appearance = UINavigationBar.appearance()
        appearance.largeTitleTextAttributes = [.font: UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: large)]
        appearance.titleTextAttributes = [.font: UIFontMetrics(forTextStyle: .headline).scaledFont(for: inline)]
        // Segmented choices inside forms.
        let segment = UIFont(name: "BarlowCondensed-Bold", size: 15) ?? .systemFont(ofSize: 14, weight: .bold)
        UISegmentedControl.appearance().setTitleTextAttributes([.font: segment], for: .normal)
    }
}
