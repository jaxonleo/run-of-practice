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
final class WatchBridge: NSObject, WCSessionDelegate {
    static let shared = WatchBridge()

    private var context: [String: Any] = ["active": false]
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
        launchWatchApp(for: newContext["sessionId"] as? String)
    }

    /// Opens the watch app straight into practice mode (a workout session)
    /// once per practice, so the coach doesn't have to find it on the watch.
    private func launchWatchApp(for sessionId: String?) {
        guard let sessionId, launchedFor != sessionId, HKHealthStore.isHealthDataAvailable(),
              WCSession.isSupported(), WCSession.default.activationState == .activated,
              WCSession.default.isPaired, WCSession.default.isWatchAppInstalled else { return }
        launchedFor = sessionId
        let config = HKWorkoutConfiguration()
        config.activityType = .other
        config.locationType = .outdoor
        HKHealthStore().startWatchApp(with: config) { _, _ in }
    }

    func clear() {
        context = ["active": false]
        push()
    }

    private func push() {
        let session = WCSession.default
        guard WCSession.isSupported(), session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        // updateApplicationContext drops a dictionary identical to the last
        // one; the timestamp makes every publish count.
        try? session.updateApplicationContext(context.merging(["sentAt": Date().timeIntervalSince1970]) { $1 })
    }

    // MARK: WCSessionDelegate

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        DispatchQueue.main.async { self.push() }
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) {
        // The user switched watches; activate for the new one.
        session.activate()
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        DispatchQueue.main.async { replyHandler(self.context) }
    }
}
