import UIKit
import SwiftUI
import Capacitor

// Bridge between the web app and the native live practice screen.
//
// The web live screen (CommandScreen.jsx) calls open() once a practice is
// live; this presents LivePracticeView full screen over the web view. The web
// view keeps running underneath and stays the owner of the sign-in: it calls
// updateToken() whenever supabase-js refreshes the access token, so native
// code never spends the refresh token itself. When the native screen closes
// (the coach wants the full web controls, or the practice ended) it fires a
// "closed" event with a reason.
@objc(LivePracticePlugin)
public class LivePracticePlugin: CAPPlugin, CAPBridgedPlugin {
    public let identifier = "LivePracticePlugin"
    public let jsName = "LivePractice"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "open", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "updateToken", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "close", returnType: CAPPluginReturnPromise),
    ]

    private var store: LiveStore?
    private weak var host: UIViewController?

    @objc func open(_ call: CAPPluginCall) {
        guard
            let urlString = call.getString("supabaseUrl"), let url = URL(string: urlString),
            let anonKey = call.getString("anonKey"),
            let token = call.getString("accessToken"),
            let userId = call.getString("userId"),
            let sessionId = call.getString("sessionId"),
            let practiceId = call.getString("practiceId")
        else {
            call.reject("open needs supabaseUrl, anonKey, accessToken, userId, sessionId and practiceId")
            return
        }
        let api = LiveAPI(baseURL: url, anonKey: anonKey, accessToken: token)
        Task { @MainActor in
            if self.host != nil { call.resolve(); return }
            let store = LiveStore(api: api, userId: userId.lowercased(), sessionId: sessionId, practiceId: practiceId,
                                  teamName: call.getString("teamName") ?? "")
            store.onClose = { [weak self] reason in self?.dismiss(reason: reason) }
            let controller = UIHostingController(rootView: LivePracticeView(store: store))
            // Over, not instead of, the web view: it stays in the window so its
            // JavaScript (and supabase-js token refresh) keeps running.
            controller.modalPresentationStyle = .overFullScreen
            controller.overrideUserInterfaceStyle = .dark
            self.store = store
            self.host = controller
            self.bridge?.viewController?.present(controller, animated: true)
            store.start()
            call.resolve()
        }
    }

    @objc func updateToken(_ call: CAPPluginCall) {
        if let token = call.getString("accessToken") {
            Task { @MainActor in self.store?.updateAccessToken(token) }
        }
        call.resolve()
    }

    @objc func close(_ call: CAPPluginCall) {
        Task { @MainActor in self.dismiss(reason: "web") }
        call.resolve()
    }

    @MainActor private func dismiss(reason: String) {
        store?.stop()
        store = nil
        host?.dismiss(animated: true)
        host = nil
        notifyListeners("closed", data: ["reason": reason])
    }
}
