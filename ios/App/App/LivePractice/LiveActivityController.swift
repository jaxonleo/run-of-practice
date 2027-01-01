import ActivityKit
import Foundation
import UIKit
import UserNotifications

// Keeps the lock screen / Dynamic Island Live Activity in step with the
// native live screen, and covers the two-minute and time cues while the
// phone is locked.
//
// The activity is only updated when something it shows changes (the system
// draws the ticking clock itself). Cues for a locked phone are local
// notifications scheduled for the current phase when the app goes to the
// background and cleared when it comes back: the app can't run code on time
// while suspended, but the system can deliver a scheduled notification, with
// sound and vibration, at the exact second.
//
// With push registered (a signed build, and APNs configured on the server),
// the server also updates the activity and sends the cues itself, from the
// live session as it is at that moment (20261104000000); LockedCues is then
// skipped. Without push, LockedCues is the fallback: it's computed when the
// phone locks, so a change another coach makes after that isn't reflected.
@available(iOS 16.2, *)
final class LiveActivityController {
    private var activity: Activity<LivePracticeAttributes>?
    private var lastState: LivePracticeAttributes.ContentState?
    private var tokenTask: Task<Void, Never>?
    // Called with the activity's push token (hex) so the server can update the
    // lock screen itself (live_control_register_push, kind live_activity).
    var onPushToken: ((String) -> Void)?

    func update(teamName: String, practiceId: String, canControl: Bool, state: LivePracticeAttributes.ContentState) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        // Control changed hands: the buttons come or go with a new activity.
        if let old = activity, old.attributes.canControl != canControl, UIApplication.shared.applicationState == .active { end() }
        if activity == nil {
            // One practice, one activity: reuse ours after a relaunch, end any other.
            for existing in Activity<LivePracticeAttributes>.activities {
                if existing.attributes.practiceId == practiceId, existing.attributes.canControl == canControl, activity == nil {
                    activity = existing
                    watchPushToken(existing)
                } else {
                    Task { await existing.end(nil, dismissalPolicy: .immediate) }
                }
            }
        }
        if activity == nil {
            let attributes = LivePracticeAttributes(teamName: teamName, practiceId: practiceId, canControl: canControl)
            let content = ActivityContent(state: state, staleDate: nil)
            // Push updates need the push entitlement (a signed build); without
            // it the request throws, so fall back to app-driven updates only.
            if let pushed = try? Activity.request(attributes: attributes, content: content, pushType: .token) {
                activity = pushed
                watchPushToken(pushed)
            } else {
                activity = try? Activity.request(attributes: attributes, content: content, pushType: nil)
            }
            lastState = state
            return
        }
        guard state != lastState, let activity else { return }
        lastState = state
        Task { await activity.update(ActivityContent(state: state, staleDate: nil)) }
    }

    private func watchPushToken(_ activity: Activity<LivePracticeAttributes>) {
        tokenTask?.cancel()
        tokenTask = Task { [weak self] in
            for await data in activity.pushTokenUpdates {
                let hex = data.map { String(format: "%02x", $0) }.joined()
                await MainActor.run { self?.onPushToken?(hex) }
            }
        }
    }

    func end() {
        tokenTask?.cancel()
        tokenTask = nil
        let ending = activity
        activity = nil
        lastState = nil
        Task { await ending?.end(nil, dismissalPolicy: .immediate) }
    }
}

// Locked-phone cues as local notifications for the current phase.
enum LockedCues {
    private static let ids = ["rop.cue.warning", "rop.cue.time", "rop.cue.next.warning", "rop.cue.next.time"]

    static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    // remaining: seconds left in the phase now; phaseSeconds: its planned
    // length. following: the phase the server will start by itself when this
    // one runs out (LivePlan.followingTimedPhase), so its cues are covered
    // too with the phone still locked.
    static func schedule(title: String, remaining: Double, phaseSeconds: Int,
                         following: (startsIn: Double, seconds: Int, title: String)?) {
        clear()
        addCues(ids: (ids[0], ids[1]), title: title, remaining: remaining, phaseSeconds: phaseSeconds, offset: 0)
        if let next = following {
            addCues(ids: (ids[2], ids[3]), title: next.title, remaining: Double(next.seconds), phaseSeconds: next.seconds, offset: next.startsIn)
        }
    }

    private static func addCues(ids: (String, String), title: String, remaining: Double, phaseSeconds: Int, offset: Double) {
        let warning = CuePrefs.warningSeconds
        if warning > 0, phaseSeconds > warning + 30, remaining > Double(warning) + 1 {
            add(id: ids.0, after: offset + remaining - Double(warning), title: "\(CuePrefs.minutesWord(warning / 60)) left", body: title, sound: "beep.wav")
        }
        if remaining > 1 {
            add(id: ids.1, after: offset + remaining, title: "Time", body: title, sound: "whistle.wav")
        }
    }

    static func clear() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
    }

    private static func add(id: String, after seconds: Double, title: String, body: String, sound: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = UNNotificationSound(named: UNNotificationSoundName(sound))
        content.interruptionLevel = .timeSensitive
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }
}
