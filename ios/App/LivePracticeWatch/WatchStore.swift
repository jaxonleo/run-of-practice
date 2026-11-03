import Foundation
import WatchConnectivity
import WatchKit

// The watch side of a live practice. The iPhone (WatchBridge) says which
// practice is live and hands over a Supabase access token; from there the
// watch reads the plan and session row and sends live_session_command itself,
// the same command the iPhone and web screens send, so a tap here is exactly
// a tap there. Derived state comes from LivePlan (Shared/).
@MainActor
final class WatchStore: NSObject, ObservableObject {
    static let shared = WatchStore()

    @Published private(set) var api: LiveAPI?
    @Published private(set) var userId = ""
    @Published private(set) var sessionId = ""
    @Published private(set) var practiceId = ""
    @Published private(set) var teamName = ""
    @Published private(set) var session: LiveSessionRow?
    @Published private(set) var activities: [PlanActivity] = []
    @Published private(set) var now = Date()
    @Published private(set) var sending = false
    @Published var errorMessage: String?

    private var ticker: Timer?
    private var pollTask: Task<Void, Never>?
    private var autoAdvanceKey: String?
    private var warnedKey: String?
    private var timeKey: String?

    var plan: LivePlan { LivePlan(session: session, activities: activities, userId: userId, now: now) }
    var hasPractice: Bool { api != nil && !sessionId.isEmpty }

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    // MARK: Foreground loop (only while the app is on screen)

    func resume() {
        guard ticker == nil else { return }
        ticker = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        pollTask = Task { [weak self] in
            var round = 0
            while !Task.isCancelled {
                guard let self else { return }
                if self.hasPractice {
                    if round % 15 == 0 || self.activities.isEmpty { await self.loadPlan() }
                    await self.loadSession()
                }
                round += 1
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    func pause() {
        ticker?.invalidate()
        ticker = nil
        pollTask?.cancel()
        pollTask = nil
    }

    // MARK: Phone hand-off

    fileprivate func apply(context: [String: Any]) {
        guard (context["active"] as? Bool) == true,
              let urlString = context["supabaseUrl"] as? String, let url = URL(string: urlString),
              let anonKey = context["anonKey"] as? String,
              let token = context["accessToken"] as? String,
              let sid = context["sessionId"] as? String else {
            // Practice over (or nothing live): back to the waiting screen.
            if session?.status == "active" || api == nil { clearPractice() }
            return
        }
        if sid != sessionId || api == nil {
            api = LiveAPI(baseURL: url, anonKey: anonKey, accessToken: token)
            session = nil
            activities = []
        } else {
            api?.accessToken = token
        }
        sessionId = sid
        userId = ((context["userId"] as? String) ?? "").lowercased()
        practiceId = (context["practiceId"] as? String) ?? ""
        teamName = (context["teamName"] as? String) ?? ""
    }

    private func clearPractice() {
        api = nil
        sessionId = ""
        session = nil
        activities = []
    }

    // Ask the phone for its latest context (fresh token) when a request is
    // refused. Only works while the phone is reachable.
    private func refreshFromPhone() async -> Bool {
        guard WCSession.default.isReachable else { return false }
        return await withCheckedContinuation { continuation in
            WCSession.default.sendMessage(["need": "context"], replyHandler: { reply in
                Task { @MainActor in
                    self.apply(context: reply)
                    continuation.resume(returning: true)
                }
            }, errorHandler: { _ in continuation.resume(returning: false) })
        }
    }

    // MARK: Loading

    private func loadPlan() async {
        guard let api else { return }
        let select = "id,position,type,name,duration_minutes,description,coaching_points,helper_name,scrimmage_config,scrimmage_rounds,"
            + "station_blocks(rotate,station_duration_seconds,transition_duration_seconds,stations(id,position,name,archived_at))"
        if let acts: [PlanActivity] = try? await api.select("practice_activities", [
            "select": select, "practice_id": "eq.\(practiceId)", "archived_at": "is.null", "order": "position",
        ]), acts != activities {
            activities = acts
        }
    }

    private func loadSession() async {
        guard let api else { return }
        do {
            let rows: [LiveSessionRow] = try await api.select("practice_live_sessions", ["select": "*", "id": "eq.\(sessionId)"])
            if let row = rows.first { applyRow(row) }
        } catch {
            _ = await refreshFromPhone()
        }
    }

    private func applyRow(_ row: LiveSessionRow) {
        if let current = session, current.id == row.id, row.version < current.version { return }
        if row != session { session = row }
    }

    // MARK: Commands

    func send(_ command: String, _ args: [String: Any] = [:], retried: Bool = false) {
        guard let api, let current = session, !sending || command == "auto_advance" else { return }
        if command != "auto_advance" { sending = true }
        Task {
            do {
                let result: CommandResult = try await api.rpc("live_session_command", [
                    "p_session_id": sessionId,
                    "p_expected_version": current.version,
                    "p_operation_id": UUID().uuidString.lowercased(),
                    "p_command": command,
                    "p_args": args,
                ])
                applyRow(result.session)
                if command != "auto_advance" { WKInterfaceDevice.current().play(.click) }
            } catch {
                if !retried, await refreshFromPhone() {
                    if command != "auto_advance" { sending = false }
                    send(command, args, retried: true)
                    return
                }
                if command != "auto_advance" {
                    errorMessage = "Couldn't reach the server."
                    WKInterfaceDevice.current().play(.failure)
                }
            }
            if command != "auto_advance" { sending = false }
        }
    }

    // MARK: Ticking: wrist taps and timed auto-advance

    private func tick() {
        now = Date()
        let p = plan
        guard p.isActive, !p.isPaused, p.phaseSeconds > 0 else { return }
        let key = p.phaseKey
        let remaining = p.remaining
        if p.phaseSeconds > 150, remaining <= 120, remaining > 115, warnedKey != key {
            warnedKey = key
            WKInterfaceDevice.current().play(.notification)
        }
        if remaining <= 0, remaining > -5, timeKey != key {
            timeKey = key
            WKInterfaceDevice.current().play(.stop)
        }
        if p.autoAdvanceDue, autoAdvanceKey != key {
            autoAdvanceKey = key
            send("auto_advance")
        }
    }
}

extension WatchStore: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        let context = session.receivedApplicationContext
        Task { @MainActor in self.apply(context: context) }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        Task { @MainActor in self.apply(context: applicationContext) }
    }
}
