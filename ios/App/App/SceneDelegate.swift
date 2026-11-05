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
        let root = UIHostingController(rootView: RootView(auth: .shared))
        root.view.backgroundColor = UIColor(hex: 0x0A1D15)
        window.rootViewController = root
        window.makeKeyAndVisible()
        self.window = window

        // Launched by tapping the email's sign-in link.
        for activity in connectionOptions.userActivities { handle(activity) }
    }

    // Tapped the email's sign-in link with the app already running.
    func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        handle(userActivity)
    }

    private func handle(_ activity: NSUserActivity) {
        guard activity.activityType == NSUserActivityTypeBrowsingWeb, let url = activity.webpageURL else { return }
        Task { @MainActor in AuthModel.shared.handle(url: url) }
    }

    // Titles in Barlow Condensed, like the website's screen titles.
    private static func styleNavigationBars() {
        let large = UIFont(name: "BarlowCondensed-Black", size: 36) ?? .systemFont(ofSize: 34, weight: .black)
        let inline = UIFont(name: "BarlowCondensed-Bold", size: 20) ?? .systemFont(ofSize: 17, weight: .bold)
        let appearance = UINavigationBar.appearance()
        appearance.largeTitleTextAttributes = [.font: UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: large)]
        appearance.titleTextAttributes = [.font: UIFontMetrics(forTextStyle: .headline).scaledFont(for: inline)]
        let tab = UIFont(name: "BarlowCondensed-Bold", size: 11) ?? .systemFont(ofSize: 10, weight: .bold)
        UITabBarItem.appearance().setTitleTextAttributes([.font: tab], for: .normal)
    }
}
