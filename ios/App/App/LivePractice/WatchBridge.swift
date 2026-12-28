import Foundation
import WatchConnectivity
import HealthKit

extension Notification.Name {
    // AppDelegate posts the APNs device token (hex) under this name.
    static let ropDeviceToken = Notification.Name("ropDeviceToken")
}

// Tells the Apple Watch app which practice is live and gives it what it needs
// to talk to Supabase itself (URL, anon key, the practice control token, ids).
// The watch then reads the session and sends live_control_command directly,
// so Next works over the watch's own Wi-Fi or cellular even when the phone is
// across the field. The phone answers the watch's "send me the latest"
// message (sent when a request comes back refused).
//
// Started when the app launches (also in the background, when the watch asks
// for something), so the watch is found before a practice begins. Closing the
// live screen leaves the watch running the practice; only the practice ending
// or signing out clears it.
final class WatchBridge: NSObject, ObservableObject, WCSessionDelegate {
    static let shared = WatchBridge()

    enum Status { case unavailable, notPaired, appMissing, ready }
    @Published private(set) var status = Status.unavailable

    /// Nil until this launch publishes or clears something, so a relaunch
    /// never tells the watch that a running practice is over.
    private var context: [String: Any]?
    private var launchedFor: String?

    func start() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        if session.delegate == nil { session.delegate = self }
        if session.activationState != .activated { session.activate() }
    }

    func publish(_ newContext: [String: Any]) {
        context = newContext.merging(["active": true]) { $1 }
        push()
        launchWatchApp()
    }

    /// Opens the watch app straight into practice mode (a workout session)
    /// once per practice, so the coach doesn't have to find it on the watch.
    private func launchWatchApp() {
        guard let context, context["active"] as? Bool == true, let sessionId = context["sessionId"] as? String, launchedFor != sessionId, HKHealthStore.isHealthDataAvailable(),
              WCSession.isSupported(), WCSession.default.activationState == .activated,
              WCSession.default.isPaired, WCSession.default.isWatchAppInstalled else { return }
        launchedFor = sessionId
        let config = HKWorkoutConfiguration()
        config.activityType = .other
        config.locationType = .outdoor
        HKHealthStore().startWatchApp(with: config) { started, _ in
            // Tried again when the watch next comes within reach.
            if !started { DispatchQueue.main.async { if self.launchedFor == sessionId { self.launchedFor = nil } } }
        }
    }

    func clear() {
        context = ["active": false]
        push()
    }

    private func push() {
        let session = WCSession.default
        guard let context, WCSession.isSupported(), session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        // updateApplicationContext drops a dictionary identical to the last
        // one; the timestamp makes every publish count.
        try? session.updateApplicationContext(context.merging(["sentAt": Date().timeIntervalSince1970]) { $1 })
    }

    private func watchChanged() {
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        status = !session.isPaired ? .notPaired : (session.isWatchAppInstalled ? .ready : .appMissing)
        push()
        launchWatchApp()
    }

    // MARK: WCSessionDelegate

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        DispatchQueue.main.async { self.watchChanged() }
    }

    /// Paired, unpaired, or the watch app installed or removed.
    func sessionWatchStateDidChange(_ session: WCSession) {
        DispatchQueue.main.async { self.watchChanged() }
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        guard session.isReachable else { return }
        DispatchQueue.main.async { self.launchWatchApp() }
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) {
        // The user switched watches; activate for the new one.
        session.activate()
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        DispatchQueue.main.async { 
            // After a relaunch: what the watch was last told.
            let last = session.applicationContext
            replyHandler(self.context ?? (last.isEmpty ? ["active": false] : last))
        }
    }
}
