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
// Timed moves (transitions, intros) now happen on the server even with every
// screen closed, and LockedCues schedules the next phase's cues ahead of such
// a move. Not covered yet: the Live Activity itself only changes once the app
// runs again (push updates need an APNs key from the Apple Developer account).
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
        if phaseSeconds > 150, remaining > 121 {
            add(id: ids.0, after: offset + remaining - 120, title: "Two minutes left", body: title, sound: "beep.wav")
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
