import ActivityKit
import Foundation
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
// Not covered yet: a phase change made elsewhere (another coach, the server)
// while this phone is locked reaches the lock screen only once the app runs
// again. Push updates for the activity need an APNs key (Apple Developer
// account).
@available(iOS 16.2, *)
final class LiveActivityController {
    private var activity: Activity<LivePracticeAttributes>?
    private var lastState: LivePracticeAttributes.ContentState?

    func update(teamName: String, practiceId: String, state: LivePracticeAttributes.ContentState) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        if activity == nil {
            // One practice, one activity: reuse ours after a relaunch, end any other.
            for existing in Activity<LivePracticeAttributes>.activities {
                if existing.attributes.practiceId == practiceId, activity == nil {
                    activity = existing
                } else {
                    Task { await existing.end(nil, dismissalPolicy: .immediate) }
                }
            }
        }
        if activity == nil {
            let attributes = LivePracticeAttributes(teamName: teamName, practiceId: practiceId)
            activity = try? Activity.request(attributes: attributes, content: ActivityContent(state: state, staleDate: nil), pushType: nil)
            lastState = state
            return
        }
        guard state != lastState, let activity else { return }
        lastState = state
        Task { await activity.update(ActivityContent(state: state, staleDate: nil)) }
    }

    func end() {
        let ending = activity
        activity = nil
        lastState = nil
        Task { await ending?.end(nil, dismissalPolicy: .immediate) }
    }
}

// Locked-phone cues as local notifications for the current phase.
enum LockedCues {
    private static let ids = ["rop.cue.warning", "rop.cue.time"]

    static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    // remaining: seconds left in the phase now; phaseSeconds: its planned length.
    static func schedule(title: String, remaining: Double, phaseSeconds: Int) {
        clear()
        if phaseSeconds > 150, remaining > 121 {
            add(id: ids[0], after: remaining - 120, title: "Two minutes left", body: title, sound: "beep.wav")
        }
        if remaining > 1 {
            add(id: ids[1], after: remaining, title: "Time", body: title, sound: "whistle.wav")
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
