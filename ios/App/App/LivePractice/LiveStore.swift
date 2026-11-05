import Foundation
import SwiftUI

// State for the native live practice screen. Reads the plan and the
// practice_live_sessions row from Supabase and sends every control action
// through live_session_command, the same server rules the web live screen
// uses, so a tap here, a tap on the web and (later) a tap on the watch all
// mean the same thing.
//
// Derived values (current activity, phase length, elapsed, labels) come from
// LivePlan (Shared/), the same logic the Apple Watch uses.
@MainActor
final class LiveStore: ObservableObject {
    let api: LiveAPI
    let userId: String
    let sessionId: String
    let practiceId: String

    @Published var teamName: String
    @Published private(set) var session: LiveSessionRow?
    @Published private(set) var activities: [PlanActivity] = []
    /// Groups, who's here and focus notes for the current activity
    /// (live_session_detail), refreshed when the activity changes.
    @Published private(set) var detail: LiveDetail?
    @Published private(set) var now = Date()
    @Published private(set) var lastSynced: Date?
    @Published private(set) var sending = false
    @Published var errorMessage: String?

    var onClose: (@MainActor (String) -> Void)?

    private var ticker: Timer?
    private var pollTask: Task<Void, Never>?
    private var autoAdvanceKey: String?
    private let cues = LiveCues()
    // LiveActivityController (iOS 16.2+), kept untyped so this class still
    // builds for the app's iOS 15 deployment target.
    private var activityController: Any?
    private var lifecycleObservers: [NSObjectProtocol] = []
    // Practice-scoped control token (create_live_control_token). Once we have
    // it, reads and commands go through live_control_state/live_control_command
    // with only the anon key, so they keep working after the coach's hourly
    // access token has expired with the phone locked. Until then (or if the
    // server refuses one) the signed-in paths below are used.
    private var controlToken: String?
    // True once the server has this device for push alerts; LockedCues stays
    // off then, so a locked phone never gets both.
    private var serverAlerts = false
    private var pushEnvironment: String {
        #if DEBUG
        return "sandbox"
        #else
        return "production"
        #endif
    }
    private lazy var tokenAPI = LiveAPI(baseURL: api.baseURL, anonKey: api.anonKey, accessToken: api.anonKey)

    init(api: LiveAPI, userId: String, sessionId: String, practiceId: String, teamName: String) {
        self.api = api
        self.userId = userId
        self.sessionId = sessionId
        self.practiceId = practiceId
        self.teamName = teamName
    }

    // MARK: Lifecycle

    func start() {
        cues.activate()
        LockedCues.requestPermission()
        // The Live Activity extension targets iOS 18 (its watch layout needs
        // it), so on iOS 17 there is no activity: alerts come as notifications.
        if #available(iOS 18.0, *) {
            let controller = LiveActivityController()
            controller.onPushToken = { [weak self] token in self?.registerPush(kind: "live_activity", deviceToken: token) }
            activityController = controller
        }
        WatchBridge.shared.start()
        let center = NotificationCenter.default
        lifecycleObservers = [
            center.addObserver(forName: .ropDeviceToken, object: nil, queue: .main) { [weak self] note in
                guard let token = note.object as? String else { return }
                Task { @MainActor in self?.registerPush(kind: "alert", deviceToken: token) }
            },
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.scheduleLockedCues() }
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                LockedCues.clear()
                Task { @MainActor in await self?.loadState() }
            },
        ]
        UIApplication.shared.isIdleTimerDisabled = true
        ticker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        // Poll every 2 seconds (with a control token, one call returns the
        // session and the plan, so live edits on the web show up too).
        // Realtime can replace the poll later; polling already keeps devices
        // within ~2s.
        pollTask = Task { [weak self] in
            var round = 0
            while !Task.isCancelled {
                guard let self else { return }
                if self.controlToken == nil { await self.obtainControlToken() }
                if self.controlToken != nil {
                    await self.loadState()
                } else {
                    if round % 15 == 0 { await self.loadPlan() }
                    await self.loadSession()
                }
                if round % 5 == 0 || self.detail?.activityId != self.session?.currentPracticeActivityId {
                    await self.loadDetail()
                }
                round += 1
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    func stop() {
        ticker?.invalidate()
        ticker = nil
        pollTask?.cancel()
        pollTask = nil
        cues.deactivate()
        LockedCues.clear()
        WatchBridge.shared.clear()
        lifecycleObservers.forEach { NotificationCenter.default.removeObserver($0) }
        lifecycleObservers = []
        if #available(iOS 16.2, *) { (activityController as? LiveActivityController)?.end() }
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private var closed = false
    func close(reason: String = "closed") {
        guard !closed else { return }
        closed = true
        onClose?(reason)
    }

    // The plugin calls this when the web view hands over a refreshed token
    // (used for getting the control token and for Take control).
    func updateAccessToken(_ token: String) {
        api.accessToken = token
    }

    // The watch only ever gets the control token (never the coach's sign-in).
    private func publishToWatch() {
        guard let controlToken else { return }
        WatchBridge.shared.publish([
            "supabaseUrl": api.baseURL.absoluteString,
            "anonKey": api.anonKey,
            "controlToken": controlToken,
            "userId": userId,
            "sessionId": sessionId,
            "practiceId": practiceId,
            "teamName": teamName,
        ])
    }

    // MARK: Loading

    private func obtainControlToken() async {
        if let token: String = try? await api.rpc("create_live_control_token", ["p_session_id": sessionId]) {
            controlToken = token
            publishToWatch()
            UIApplication.shared.registerForRemoteNotifications()
            let queued = pendingPush
            pendingPush = []
            queued.forEach { registerPush(kind: $0.kind, deviceToken: $0.token) }
        }
    }

    private var pendingPush: [(kind: String, token: String)] = []

    func registerPush(kind: String, deviceToken: String) {
        guard let controlToken else { pendingPush.append((kind, deviceToken)); return }
        Task {
            let ok: Bool? = try? await tokenAPI.rpc("live_control_register_push", [
                "p_token": controlToken, "p_kind": kind, "p_device_token": deviceToken, "p_environment": pushEnvironment,
            ])
            if ok == true, kind == "alert" {
                serverAlerts = true
                LockedCues.clear()
            }
        }
    }

    func loadState() async {
        guard let controlToken else { return await loadSession() }
        do {
            let state: ControlState = try await tokenAPI.rpc("live_control_state", ["p_token": controlToken])
            if state.activities != activities { activities = state.activities }
            if let name = state.teamName, name != teamName { teamName = name; publishToWatch() }
            apply(state.session)
            lastSynced = Date()
        } catch {
            // Offline for a moment: keep showing the last known state; the
            // sync dot in the header turns amber after a few missed polls.
        }
    }

    func loadDetail() async {
        do {
            let d: LiveDetail
            if let controlToken {
                d = try await tokenAPI.rpc("live_control_detail", ["p_token": controlToken])
            } else {
                d = try await api.rpc("live_session_detail", ["p_session_id": sessionId])
            }
            if d != detail { detail = d }
        } catch {
            // Keep the last groups on screen; the next poll tries again.
        }
    }

    // MARK: Groups and focus (current activity)

    func playerName(_ id: String) -> String { detail?.players[id]?.short ?? "Player" }

    /// A drill's groups (partners/groups), present players only.
    var drillGroups: [[String]] {
        guard let d = detail, d.activityId == current?.id, !isBlock else { return [] }
        let here = Set(d.presentIds)
        return d.groups.map { $0.playerIds.filter(here.contains) }.filter { !$0.isEmpty }
    }

    /// Station block: the round whose placement to show (during a rotation,
    /// where everyone is heading).
    var placementRound: Int { inTransition ? rotation + 1 : rotation }

    /// Who's at station i in that round: group (i - round) mod n, the same
    /// mapping as CommandScreen's rotatedStations.
    func playersAt(station i: Int) -> [String] {
        guard let d = detail, d.activityId == current?.id, isBlock else { return [] }
        let n = stations.count
        guard n > 0 else { return [] }
        let r = blockRotates ? placementRound : 0
        let groupNumber = ((i - r % n) % n + n) % n + 1
        let here = Set(d.presentIds)
        return (d.groups.first { $0.groupNumber == groupNumber }?.playerIds ?? []).filter(here.contains)
    }

    /// Focus notes (player id -> note) for the current drill or a station.
    func focus(for targetId: String?) -> [String: String] {
        guard let targetId else { return [:] }
        return detail?.focus[targetId] ?? [:]
    }

    var presentCount: Int? { detail?.presentIds.count }

    private func loadPlan() async {
        do {
            let select = PlanActivity.selectColumns
            let acts: [PlanActivity] = try await api.select("practice_activities", [
                "select": select, "practice_id": "eq.\(practiceId)", "archived_at": "is.null", "order": "position",
            ])
            if acts != activities { activities = acts }
            if teamName.isEmpty {
                let header: [PracticeHeader] = try await api.select("practices", ["select": "name,teams(name)", "id": "eq.\(practiceId)"])
                teamName = header.first?.teams?.name ?? header.first?.name ?? ""
                publishToWatch()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func loadSession() async {
        do {
            let rows: [LiveSessionRow] = try await api.select("practice_live_sessions", ["select": "*", "id": "eq.\(sessionId)"])
            if let row = rows.first { apply(row) }
            lastSynced = Date()
        } catch {
            // Offline for a moment: keep showing the last known state; the
            // sync dot in the header turns amber after a few missed polls.
        }
    }

    private func apply(_ row: LiveSessionRow) {
        // Never step backwards: a poll that left before a command landed can
        // arrive after it with an older version.
        if let current = session, current.id == row.id, row.version < current.version { return }
        if row != session { session = row }
        if row.status != "active" {
            cues.stopAll()
            LockedCues.clear()
            if #available(iOS 16.2, *) { (activityController as? LiveActivityController)?.end() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.close(reason: "ended") }
        }
    }

    // MARK: Commands

    func send(_ command: String, _ args: [String: Any] = [:]) {
        guard let current = session, !sending || command == "auto_advance" else { return }
        if command != "auto_advance" { sending = true }
        Task {
            defer { if command != "auto_advance" { sending = false } }
            do {
                var params: [String: Any] = [
                    "p_expected_version": current.version,
                    "p_operation_id": UUID().uuidString.lowercased(),
                    "p_command": command,
                    "p_args": args,
                ]
                let result: CommandResult
                if let controlToken {
                    params["p_token"] = controlToken
                    result = try await tokenAPI.rpc("live_control_command", params)
                } else {
                    params["p_session_id"] = sessionId
                    result = try await api.rpc("live_session_command", params)
                }
                apply(result.session)
                lastSynced = Date()
                if command != "auto_advance" { cues.tap() }
            } catch {
                if command != "auto_advance" { errorMessage = error.localizedDescription }
            }
        }
    }

    func next() { send("advance") }
    func back() { send("go_back") }
    func togglePause() { send("toggle_play") }
    func addMinute() { send("nudge", ["delta_seconds": -60]) }
    func removeMinute() { send("nudge", ["delta_seconds": 60]) }
    func endPractice() { send("end", ["status": "completed"]) }

    func takeControl() {
        guard let current = session else { return }
        Task {
            do {
                let rows: [LiveSessionRow] = try await api.update("practice_live_sessions",
                    filter: ["id": "eq.\(sessionId)", "version": "eq.\(current.version)"],
                    values: ["controller_user_id": userId, "version": current.version + 1])
                if let row = rows.first { apply(row) } else { await loadSession() }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: Derived state (Shared/LivePlan.swift)

    var plan: LivePlan { LivePlan(session: session, activities: activities, userId: userId, now: now) }
    var index: Int { plan.index }
    var current: PlanActivity? { plan.current }
    var isBlock: Bool { plan.isBlock }
    var isScrimmage: Bool { plan.isScrimmage }
    var blockRotates: Bool { plan.blockRotates }
    var stations: [PlanStation] { plan.stations }
    var rotation: Int { plan.rotation }
    var inTransition: Bool { plan.inTransition }
    var inIntro: Bool { plan.inIntro }
    var isController: Bool { plan.isController }
    var isPaused: Bool { plan.isPaused }
    var remaining: Double { plan.remaining }
    var progress: Double { plan.progress }
    var isFinalStep: Bool { plan.isFinalStep }
    var canGoBack: Bool { plan.canGoBack }
    var phaseLabel: String { plan.phaseLabel }
    var nextLabel: String { plan.nextLabel }
    var upNext: [PlanActivity] { plan.upNext }

    var syncHealthy: Bool { lastSynced.map { now.timeIntervalSince($0) < 8 } ?? false }

    // MARK: Lock screen

    private func syncLiveActivity() {
        let p = plan
        guard #available(iOS 16.2, *), let controller = activityController as? LiveActivityController,
              let end = p.phaseEnd else { return }
        let state = LivePracticeAttributes.ContentState(
            title: p.displayTitle,
            phaseLabel: p.phaseLabel,
            phaseEnd: end,
            phaseStart: end.addingTimeInterval(-Double(p.phaseSeconds)),
            pausedRemaining: p.isPaused ? Int(p.remaining.rounded()) : nil,
            nextUp: p.upNext.first?.name,
            inTransition: p.inTransition,
            overtime: !p.isPaused && p.remaining < 0)
        controller.update(teamName: teamName, practiceId: practiceId, state: state)
    }

    private func scheduleLockedCues() {
        let p = plan
        guard p.isActive, !p.isPaused, !serverAlerts else { return }
        LockedCues.schedule(title: p.displayTitle, remaining: p.remaining, phaseSeconds: p.phaseSeconds,
                            following: p.followingTimedPhase)
    }

    // MARK: Ticking: timed auto-advance and cues

    private func tick() {
        now = Date()
        let p = plan
        guard p.isActive else { return }
        let key = p.phaseKey
        cues.update(phaseKey: key, phaseSeconds: p.phaseSeconds, remaining: p.remaining, running: !p.isPaused)
        syncLiveActivity()
        // Same rule as the web: a finished transition or intro moves itself on.
        if p.autoAdvanceDue, autoAdvanceKey != key {
            autoAdvanceKey = key
            send("auto_advance")
        }
    }
}

// live_session_detail / live_control_detail.
struct LiveDetail: Decodable, Equatable {
    struct Group: Decodable, Equatable {
        let groupNumber: Int
        let playerIds: [String]
    }
    struct Person: Decodable, Equatable {
        let firstName: String?
        let lastInitial: String?
        let jerseyNumber: String?
        var short: String {
            let first = firstName ?? "Player"
            guard let l = lastInitial, !l.isEmpty else { return first }
            return "\(first) \(l)."
        }
    }
    let activityId: String?
    let presentIds: [String]
    let players: [String: Person]
    let groups: [Group]
    let focus: [String: [String: String]]
}
