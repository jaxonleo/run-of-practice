import SwiftUI
import UIKit

// The player board on a TV: AirPlay (Screen Mirroring) or a cable, from an
// iPad or an iPhone. While a practice is on screen the TV shows the board
// instead of a copy of the coach's screen. Nothing to pair in the app: the
// coach mirrors as usual and the board takes the TV's place.
//
// iOS 27 asks for this up front (a scene accessory registered by the live
// screen); before that the system offers the TV as a scene of its own, which
// AppDelegate routes here.
@MainActor
final class BoardCast: ObservableObject {
    static let shared = BoardCast()
    /// The practice to show; nil leaves the TV mirroring.
    @Published var store: LiveStore?
    /// A TV is showing the board right now.
    @Published var onTV = false
}

final class BoardSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var watcher: Task<Void, Never>?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        watcher = Task { @MainActor [weak self] in
            // Follows the live screen: a practice opened after the TV was
            // connected takes it over, and closing it hands the TV back.
            for await store in BoardCast.shared.$store.values {
                guard let self else { return }
                if let store {
                    let w = UIWindow(windowScene: scene)
                    w.rootViewController = UIHostingController(rootView: BoardContent(store: store).preferredColorScheme(.dark))
                    w.isHidden = false
                    self.window = w
                } else {
                    self.window?.isHidden = true
                    self.window = nil
                }
                BoardCast.shared.onTV = store != nil
            }
        }
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        watcher?.cancel()
        window = nil
        Task { @MainActor in BoardCast.shared.onTV = false }
    }
}

/// Sits in the live screen and offers its practice to a connected TV for as
/// long as the screen is up.
struct BoardCaster: UIViewControllerRepresentable {
    let store: LiveStore
    let enabled: Bool

    func makeUIViewController(context: Context) -> Host { Host() }
    func updateUIViewController(_ host: Host, context: Context) { host.offer(store, enabled) }
    static func dismantleUIViewController(_ host: Host, coordinator: ()) { host.end() }

    final class Host: UIViewController {
        private var registration: Any?
        private weak var offered: LiveStore?

        override func viewDidLoad() {
            super.viewDidLoad()
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
            if #available(iOS 27.0, *) {
                let config = UISceneConfiguration()
                config.delegateClass = BoardSceneDelegate.self
                registration = registerSceneAccessory(.externalNonInteractive(sceneConfiguration: config))
            }
        }

        func offer(_ store: LiveStore, _ enabled: Bool) {
            loadViewIfNeeded()
            offered = store
            if #available(iOS 27.0, *), let r = registration as? UISceneAccessoryRegistration, r.isEnabled != enabled { r.isEnabled = enabled }
            let want = enabled ? store : nil
            guard BoardCast.shared.store !== want else { return }
            // Not while SwiftUI is updating views.
            DispatchQueue.main.async { BoardCast.shared.store = want }
        }

        func end() {
            if #available(iOS 27.0, *), let r = registration as? UISceneAccessoryRegistration { unregisterSceneAccessory(r) }
            registration = nil
            let mine = offered
            DispatchQueue.main.async { if BoardCast.shared.store === mine { BoardCast.shared.store = nil } }
        }
    }
}
