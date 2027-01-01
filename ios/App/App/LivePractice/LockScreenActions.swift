import ActivityKit
import Foundation
import Security
import UIKit

// What the lock screen's buttons do. Next asks first ("Start Partner Pass
// Series?"), since a phone in a pocket gets touched. Works from the server's
// own row with the practice's control token, so it is right even if the app
// was asleep or closed; with no signal it falls back to the live screen's
// own copy, which catches up later.
@MainActor
enum LockScreenActions {
    private typealias Practice = Activity<LivePracticeAttributes>

    static func install() {
        LockScreenControls.handler = { step, practiceId, from in await run(step, practiceId, from) }
    }

    private static func run(_ step: String, _ practiceId: String, _ from: String) async {
        guard let activity = Practice.activities.first(where: { $0.attributes.practiceId == practiceId }) else { return }
        if step == "cancel" { return await show(activity, activity.content.state, nil) }
        let store = LiveStore.current.flatMap { $0.practiceId == practiceId ? $0 : nil }
        let saved = ControlCredential.load().flatMap { $0.practiceId == practiceId ? $0 : nil }
        let api = LiveAPI(baseURL: AppConfig.supabaseURL, anonKey: AppConfig.anonKey, accessToken: AppConfig.anonKey)
        api.timeout = 6

        // Taps already waiting for signal are ahead of the server.
        var server: ControlState?
        if let saved, store?.waitingToSync != true {
            do { server = try await api.rpc("live_control_state", ["p_token": saved.token]) } catch {
                if !LiveOfflineQueue.isConnection(error) { return await show(activity, activity.content.state, .init(text: "Open the app to control this practice.")) }
            }
        }
        let plan: LivePlan
        if let server, let saved { plan = LivePlan(session: server.session, activities: server.activities, userId: saved.userId, now: Date()) }
        else if let store { plan = store.plan }
        else { return await show(activity, activity.content.state, .init(text: saved == nil ? "Open the app to control this practice." : "No signal. Try again in a moment.")) }

        guard plan.isActive else { return await activity.end(nil, dismissalPolicy: .immediate) }
        guard let now = plan.activityState else { return }
        guard plan.isController else { return await show(activity, now, .init(text: "Another coach is running this practice.")) }
        if step == "ask" || step == "go" {
            guard !plan.isFinalStep else { return await show(activity, now, .init(text: "This is the last activity. End practice in the app.")) }
            // Moved on since the question was asked: ask about what's next now.
            guard step == "go", from == plan.phaseKey else {
                return await show(activity, now, .init(text: question(plan), yes: "Yes", from: plan.phaseKey))
            }
        }
        let command = step == "pause" ? "toggle_play" : (step == "add" ? "nudge" : "advance")
        let args: [String: Any] = step == "add" ? ["delta_seconds": -60] : [:]
        if let server, let saved {
            do {
                let result: CommandResult = try await api.rpc("live_control_command", [
                    "p_token": saved.token, "p_expected_version": server.session.version, "p_operation_id": LiveOfflineQueue.newId(),
                    "p_command": command, "p_args": args])
                let after = LivePlan(session: result.session, activities: server.activities, userId: saved.userId, now: Date())
                if let state = after.activityState { await show(activity, state, nil) }
                await store?.loadState()
            } catch { await show(activity, now, .init(text: "That didn't go through. Try again.")) }
        } else if let store {
            store.send(command, args)
            if let state = store.plan.activityState { await show(activity, state, nil) }
        }
    }

    private static func question(_ plan: LivePlan) -> String {
        if let next = plan.nextDetail { return "Start \(next)?" }
        if plan.isBlock && plan.inIntro { return plan.blockRotates ? "Start rotation 1?" : "Start the stations?" }
        if plan.isBlock && plan.inTransition { return "Start rotation \(plan.rotation + 2)?" }
        if plan.isBlock { return "Rotate the groups?" }
        return plan.isScrimmage ? "Start the scrimmage?" : "Move on?"
    }

    private static func show(_ activity: Practice, _ state: LivePracticeAttributes.ContentState, _ prompt: LivePracticeAttributes.Prompt?) async {
        var state = state
        state.prompt = prompt
        await activity.update(ActivityContent(state: state, staleDate: nil))
        guard let prompt else { return }
        // A question nobody answers goes away by itself.
        let hold = UIApplication.shared.beginBackgroundTask()
        Task {
            try? await Task.sleep(for: .seconds(12))
            if activity.content.state.prompt == prompt {
                var clear = activity.content.state
                clear.prompt = nil
                await activity.update(ActivityContent(state: clear, staleDate: nil))
            }
            UIApplication.shared.endBackgroundTask(hold)
        }
    }
}

extension LivePlan {
    /// What the lock screen shows for where the practice is.
    var activityState: LivePracticeAttributes.ContentState? {
        guard let end = phaseEnd else { return nil }
        return .init(title: displayTitle, phaseLabel: phaseLabel, phaseEnd: end, phaseStart: end.addingTimeInterval(-Double(phaseSeconds)),
                     pausedRemaining: isPaused ? Int(remaining.rounded()) : nil, nextUp: upNext.first?.name, inTransition: inTransition,
                     overtime: !isPaused && remaining < 0)
    }
}

/// The running practice's control token, kept so the lock screen still works
/// after the system has closed the app. It opens this one practice and expires.
struct ControlCredential: Codable {
    let token: String, practiceId: String, userId: String

    private static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "rop.live-control",
                                               kSecAttrAccount as String: "current"]

    static func save(_ c: ControlCredential) {
        guard let data = try? JSONEncoder().encode(c) else { return }
        SecItemDelete(query as CFDictionary)
        SecItemAdd(query.merging([kSecValueData as String: data,
                                  kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, nil)
    }
    static func load() -> ControlCredential? {
        var out: AnyObject?
        guard SecItemCopyMatching(query.merging([kSecReturnData as String: true]) { $1 } as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(ControlCredential.self, from: data)
    }
    static func clear() { SecItemDelete(query as CFDictionary) }
}
