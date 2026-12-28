import Foundation
import WatchConnectivity
import WatchKit

// The watch side of a live practice. The iPhone (WatchBridge) says which
// practice is live and hands over a practice-scoped control token; from there
// the watch reads the session and plan (live_control_state) and sends
// commands (live_control_command) itself with only the anon key, the same
// rules the iPhone and web screens use, so a tap here is exactly a tap there.
// The token lasts the whole practice, so it keeps working with the phone
// locked. Derived state comes from LivePlan (Shared/).
@MainActor
final class WatchStore: NSObject, ObservableObject {
    static let shared = WatchStore()

    @Published private(set) var api: LiveAPI?
    private var controlToken = ""
    @Published private(set) var userId = ""
    @Published private(set) var sessionId = ""
    @Published private(set) var practiceId = ""
    @Published private(set) var teamName = ""
    @Published private(set) var session: LiveSessionRow?
    @Published private(set) var activities: [PlanActivity] = []
    @Published private(set) var now = Date()
    @Published private(set) var sending = false
    @Published var errorMessage: String?
    /// The iPhone answers right now (the app there needn't be open).
    @Published private(set) var phoneReachable = false
    /// How long before the end the wrist taps, in seconds (0: no warning).
    private var warningSeconds = 120
    /// Over, and already seen as over: not shown again.
    private var finishedSession = ""

    private var ticker: Timer?
    private var pollTask: Task<Void, Never>?
    private var autoAdvanceKey: String?
    private var warnedKey: String?
    private var timeKey: String?

    /// Practice mode (PracticeWorkout): keeps this loop running with the wrist down.
    let workout = PracticeWorkout()
    private var foreground = false

    var plan: LivePlan { LivePlan(session: session, activities: activities, userId: userId, now: now) }
    var hasPractice: Bool { api != nil && !sessionId.isEmpty }

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    // MARK: The loop: on screen, or all practice once practice mode is on

    func becameActive() {
        foreground = true
        if let session, session.status != "active" { finishedSession = session.id; clearPractice() }
        resume()
        checkPhone()
        syncWorkout()
    }

    /// Opened by the phone for a practice: start practice mode right away
    /// (we may be in the background) and the loop with it. If no live
    /// practice shows up within a minute, stop again.
    func launchedForPractice() {
        resume()
        Task {
            await workout.start()
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            if !(plan.isActive && hasPractice) {
                workout.stop()
                if !foreground { pause() }
            }
        }
    }

    func resignedActive() {
        foreground = false
        // In practice mode the app keeps running in the background; without
        // it, watchOS suspends us anyway, so stop cleanly.
        if !workout.running { pause() }
    }

    /// Start practice mode when a live practice reaches the open app (a
    /// workout can only start in the foreground), end it with the practice.
    private func syncWorkout() {
        if plan.isActive && hasPractice {
            if !workout.running && foreground { Task { await workout.start() } }
        } else if workout.running {
            workout.stop()
            if !foreground { pause() }
        }
    }

    func resume() {
        guard ticker == nil else { return }
        ticker = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        pollTask = Task { [weak self] in
            var round = 0
            while !Task.isCancelled {
                guard let self else { return }
                if self.hasPractice { await self.loadState() }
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

    /// With no practice yet, ask the phone instead of only waiting to be told.
    fileprivate func checkPhone() {
        phoneReachable = WCSession.default.activationState == .activated && WCSession.default.isReachable
        if phoneReachable && !hasPractice { Task { _ = await refreshFromPhone() } }
    }

    fileprivate func apply(context: [String: Any]) {
        guard (context["active"] as? Bool) == true,
              let urlString = context["supabaseUrl"] as? String, let url = URL(string: urlString),
              let anonKey = context["anonKey"] as? String,
              let token = context["controlToken"] as? String,
              let sid = context["sessionId"] as? String, sid != finishedSession else {
            // Practice over (or nothing live): back to the waiting screen.
            if session?.status == "active" || api == nil { clearPractice() }
            return
        }
        if sid != sessionId || api == nil {
            workout.reset()
            api = LiveAPI(baseURL: url, anonKey: anonKey, accessToken: anonKey)
            session = nil
            activities = []
        }
        controlToken = token
        sessionId = sid
        userId = ((context["userId"] as? String) ?? "").lowercased()
        practiceId = (context["practiceId"] as? String) ?? ""
        teamName = (context["teamName"] as? String) ?? ""
        warningSeconds = (context["warningSeconds"] as? Int) ?? 120
    }

    private func clearPractice() {
        api = nil
        sessionId = ""
        session = nil
        activities = []
        syncWorkout()
    }

    // Ask the phone for its latest context when a request is refused (say,
    // the phone started a new run). Only works while the phone is reachable.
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

    private func loadState() async {
        guard let api else { return }
        do {
            let state: ControlState = try await api.rpc("live_control_state", ["p_token": controlToken])
            if state.activities != activities { activities = state.activities }
            if let name = state.teamName { teamName = name }
            applyRow(state.session)
        } catch {
            _ = await refreshFromPhone()
        }
    }

    private func applyRow(_ row: LiveSessionRow) {
        if let current = session, current.id == row.id, row.version < current.version { return }
        if row != session { session = row }
        syncWorkout()
    }

    // MARK: Commands

    func send(_ command: String, _ args: [String: Any] = [:], retried: Bool = false) {
        guard let api, let current = session, !sending || command == "auto_advance" else { return }
        if command != "auto_advance" { sending = true }
        Task {
            do {
                let result: CommandResult = try await api.rpc("live_control_command", [
                    "p_token": controlToken,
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
        if warningSeconds > 0, p.phaseSeconds > warningSeconds + 30, remaining <= Double(warningSeconds), remaining > Double(warningSeconds) - 5, warnedKey != key {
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
        Task { @MainActor in
            if !context.isEmpty { self.apply(context: context) }
            self.checkPhone()
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in self.checkPhone() }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        Task { @MainActor in self.apply(context: applicationContext) }
    }
}
