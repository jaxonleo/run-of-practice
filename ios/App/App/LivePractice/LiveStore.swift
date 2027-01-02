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
    /// When it was scheduled and for how long, to tell how far behind it is.
    var schedule: (start: Date?, minutes: Int?) = (nil, nil)
    @Published private(set) var session: LiveSessionRow?
    @Published private(set) var activities: [PlanActivity] = []
    /// Groups, who's here and focus notes for the current activity
    /// (live_session_detail), refreshed when the activity changes.
    @Published private(set) var detail: LiveDetail?
    @Published private(set) var now = Date()
    @Published private(set) var lastSynced: Date?
    @Published private(set) var sending = false
    @Published var errorMessage: String?

    // Who's with whom (LiveGroups.swift).
    /// This coach's own rows on the team, to know which station is theirs.
    var myStaffIds: Set<String> = []
    /// Coaches who can be picked to lead something; empty when this coach can't change the plan.
    var coaches: [StaffMember] = []
    /// Everyone on the team's staff, to name who wrote a note.
    var staff: [StaffMember] = []
    /// The app's own data, for a player's full page.
    weak var appStore: AppStore?
    /// A player card asked for from the live screen, which shows it itself so
    /// it stays open when the practice moves on.
    @Published var cardRequest: PlayerCardTarget?
    /// Moves made here that the server doesn't have yet, per activity.
    @Published var groupEdits: [String: [GroupEdit]] = [:]
    /// Groups of activities other than the current one, as last read.
    @Published var planGroups: [String: [LiveGroup]] = [:]
    /// The player picked up to be moved.
    @Published var picked: String?
    /// Checklist steps ticked on this phone.
    @Published var ticked: Set<String> = []
    var savingGroups: Set<String> = []
    /// Goes up with each save, so a read that began before it is ignored.
    var groupGeneration = 0
    /// Arrived late and still to be given a place in later drills.
    var latecomers: Set<String> = []
    private var savingMarks = false

    var onClose: (@MainActor (String) -> Void)?
    /// The native app shows its own end-of-practice screen (title and a
    /// general note) when the practice ends, here or on another device; the
    /// web-shell path closes and lets the website show its end screen.
    var showsEndScreen = false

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
    private lazy var tokenAPI: LiveAPI = {
        let t = LiveAPI(baseURL: api.baseURL, anonKey: api.anonKey, accessToken: api.anonKey)
        t.timeout = 5
        return t
    }()
    // Taps made without signal, replayed when it's back (Shared/LiveOffline).
    private let offline = LiveOfflineQueue()
    /// The newest row the server sent, which offline taps are replayed onto.
    private var serverRow: LiveSessionRow?
    /// True while taps are waiting for signal.
    @Published private(set) var waitingToSync = false

    init(api: LiveAPI, userId: String, sessionId: String, practiceId: String, teamName: String) {
        self.api = api
        self.userId = userId
        self.sessionId = sessionId
        self.practiceId = practiceId
        self.teamName = teamName
    }

    /// Set for the sample practice, which runs on this phone alone.
    private(set) var sample: StarterPractice?
    var isSample: Bool { sample != nil }

    convenience init(sample: StarterPractice) {
        // Never used to send anything: every request is guarded by isSample.
        self.init(api: LiveAPI(baseURL: AppConfig.supabaseURL, anonKey: "", accessToken: ""), userId: "sample",
                  sessionId: "sample", practiceId: "sample", teamName: "Sample practice")
        self.sample = sample
        activities = sample.livePlan
        let now = Timestamp.string(Date())
        session = LiveSessionRow(id: "sample", status: "active", controllerUserId: "sample", version: 1,
                                 currentPracticeActivityId: activities.first?.id, currentRotationNumber: 0, inTransition: false, inBlockIntro: false,
                                 currentPhaseStartedAt: now, pausedAt: nil, totalPausedSeconds: 0, scrimmageRoundIdx: 0, setupConfirmedAt: now, createdAt: now)
        detail = sample.sampleDetail(for: activities.first?.id)
        schedule = (nil, sample.minutes)
    }

    private func sendSample(_ command: String, _ args: [String: Any]) {
        guard let row = session else { return }
        let step = command == "auto_advance" ? "advance" : command
        switch LivePredictor.apply(step, activityId: args["activity_id"] as? String, deltaSeconds: args["delta_seconds"] as? Int ?? 0,
                                   to: row, activities: activities, at: Date()) {
        case .row(let next):
            session = next
            if detail?.activityId != next.currentPracticeActivityId { detail = sample?.sampleDetail(for: next.currentPracticeActivityId) }
            if command != "auto_advance" { cues.tap() }
        case .end:
            session?.status = "completed"
            cues.stopAll()
            UIApplication.shared.isIdleTimerDisabled = false
        case .nothing: break
        }
    }

    // MARK: Lifecycle

    /// The practice running on this phone, for Siri and Shortcuts.
    static weak var current: LiveStore?

    func start() {
        if isSample {
            cues.activate()
            CuePrefs.liveScreenOpen = true
            UIApplication.shared.isIdleTimerDisabled = true
            ticker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
            return
        }
        Self.current = self
        cues.activate()
        CuePrefs.liveScreenOpen = true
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
            // Switched as the phone locks, a few seconds before the app is in
            // the background, so a locked phone's alerts are never silent.
            center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
                CuePrefs.liveScreenOpen = false
            },
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
                CuePrefs.liveScreenOpen = true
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
                await self.sendWaiting()
                round += 1
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    /// Sounds and voice on or off, here and in Settings.
    func toggleAudio() {
        let on = !CuePrefs.isOn
        CuePrefs.setAll(on)
        if on { cues.say("Audio on") } else { cues.stopAll() }
    }

    func stop() {
        if Self.current === self { Self.current = nil }
        ticker?.invalidate()
        ticker = nil
        pollTask?.cancel()
        pollTask = nil
        cues.deactivate()
        CuePrefs.liveScreenOpen = false
        LockedCues.clear()
        // Closing the screen leaves the watch running the practice.
        if !isSample, let session, session.status != "active" { WatchBridge.shared.clear() }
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
            "warningSeconds": CuePrefs.warningSeconds,
        ])
    }

    // MARK: Loading

    private func obtainControlToken() async {
        if let token: String = try? await api.rpc("create_live_control_token", ["p_session_id": sessionId]) {
            controlToken = token
            ControlCredential.save(.init(token: token, practiceId: practiceId, userId: userId))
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
                "p_token": controlToken, "p_kind": kind, "p_device_token": deviceToken, "p_environment": PushServer.environment,
            ])
            if ok == true, kind == "alert" {
                serverAlerts = true
                LockedCues.clear()
            }
        }
    }

    func loadState() async {
        guard !isSample else { return }
        guard let controlToken else { return await loadSession() }
        do {
            let state: ControlState = try await tokenAPI.rpc("live_control_state", ["p_token": controlToken])
            if state.activities != serverPlan {
                serverPlan = state.activities
                let known = Dictionary(activities.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                let merged = state.activities.map { $0.keepingExtras(from: known[$0.id]) }
                if merged != activities { activities = merged }
                // The plan is new to this phone or was edited: get its
                // checklists and equipment too.
                Task { await loadPlan(quietly: true) }
            }
            if let name = state.teamName, name != teamName { teamName = name; publishToWatch() }
            lastSynced = Date()
            await receive(state.session)
        } catch {
            // Offline for a moment: keep showing the last known state; the
            // sync dot in the header turns amber after a few missed polls.
        }
    }

    func loadDetail() async {
        let generation = groupGeneration
        do {
            var d: LiveDetail
            if let controlToken {
                d = try await tokenAPI.rpc("live_control_detail", ["p_token": controlToken])
            } else {
                d = try await api.rpc("live_session_detail", ["p_session_id": sessionId])
            }
            // Read while groups were being saved: what's on screen is newer.
            if generation != groupGeneration || !savingGroups.isEmpty, let now = detail, now.activityId == d.activityId { d.groups = now.groups }
            if d != detail { detail = d }
        } catch {
            // Keep the last groups on screen; the next poll tries again.
        }
    }

    // MARK: Groups and focus (current activity)

    func playerName(_ id: String) -> String { detail?.players[id]?.short ?? "Player" }

    /// For the group edits in LiveGroups.swift.
    func setCurrentGroups(_ groups: [LiveGroup]) { detail?.groups = groups }

    /// A drill's groups (partners/groups), present players only.
    var drillGroups: [[String]] {
        guard let id = current?.id, !isBlock else { return [] }
        return groups(for: id).map { $0.playerIds.filter { status(of: $0) == "present" } }.filter { !$0.isEmpty }
    }

    /// Station block: the round whose placement to show (during a rotation,
    /// where everyone is heading).
    var placementRound: Int { inTransition ? rotation + 1 : rotation }

    /// Who's at station i in that round: group (i - round) mod n, the same
    /// mapping as CommandScreen's rotatedStations.
    func playersAt(station i: Int) -> [String] {
        guard let id = current?.id, isBlock else { return [] }
        let n = stations.count
        guard n > 0 else { return [] }
        let number = groupNumber(atStation: i)
        return (groups(for: id).first { $0.groupNumber == number }?.playerIds ?? []).filter { status(of: $0) == "present" }
    }

    /// The group at station i now, or heading there during a rotation.
    func groupNumber(atStation i: Int) -> Int {
        let n = max(1, stations.count), r = blockRotates ? placementRound : 0
        return ((i - r % n) % n + n) % n + 1
    }

    /// Focus notes (player id -> note) for the current drill or a station.
    func focus(for targetId: String?) -> [String: String] {
        guard let targetId else { return [:] }
        return detail?.focus[targetId] ?? [:]
    }

    var presentCount: Int? {
        guard let d = detail else { return nil }
        return d.players.keys.filter { status(of: $0) == "present" }.count
    }

    // MARK: Roster and attendance (mid-practice)

    @Published private var pendingStatus: [String: String] = [:]
    /// Who said ahead of time they'd be out, late or leaving early.
    @Published private(set) var said: [String: PlannedStatus] = [:]
    func loadSaid() async { if !isSample, let now = await PlannedStatus.byPlayer(api, practiceId: practiceId) { said = now } }

    /// The team's players, by first name.
    var roster: [String] {
        (detail?.players ?? [:]).sorted { ($0.value.firstName ?? "", $0.value.lastInitial ?? "") < ($1.value.firstName ?? "", $1.value.lastInitial ?? "") }
            .map(\.key)
    }
    var rosterCount: Int { detail?.players.count ?? 0 }

    func status(of id: String) -> String {
        if let s = pendingStatus[id] { return s }
        if let s = detail?.statuses?[id] { return s }
        return detail?.presentIds.contains(id) == true ? "present" : "absent"
    }

    /// Present players in no group of the current activity (late arrivals).
    var unplaced: [String] { current.map { unplaced(in: $0.id) } ?? [] }

    /// One attendance change: a new session_attendance row (the latest row
    /// per player wins, as on the website and the helper screen). Uses the
    /// coach's own sign-in: rows record who marked them.
    func mark(_ playerId: String, _ newStatus: String) {
        guard status(of: playerId) != newStatus else { return }
        pendingStatus[playerId] = newStatus
        if isSample { return }
        if newStatus == "present" { latecomers.insert(playerId) } else { latecomers.remove(playerId) }
        Task { await saveMarks(); await placeLatecomers() }
    }

    /// Without signal a mark stays on this phone and goes out when it's back.
    private func saveMarks() async {
        guard !savingMarks else { return }
        savingMarks = true
        defer { savingMarks = false }
        while let (id, mark) = pendingStatus.first {
            do {
                let _: [IgnoredValue] = try await api.insert("session_attendance", [
                    "session_id": sessionId, "player_id": id, "status": mark, "marked_by": userId,
                ], select: "id")
                detail?.statuses = (detail?.statuses ?? [:]).merging([id: mark]) { $1 }
            } catch {
                if LiveOfflineQueue.isConnection(error) { return }
                errorMessage = "Couldn't save attendance. Try again."
            }
            if pendingStatus[id] == mark { pendingStatus[id] = nil }
        }
    }

    /// Anything done without signal that isn't on the server yet.
    private func sendWaiting() async {
        guard syncHealthy, session?.status == "active" else { return }
        if !pendingStatus.isEmpty { await saveMarks() }
        if !latecomers.isEmpty { await placeLatecomers() }
        for id in groupEdits.keys { await saveGroups(id) }
    }

    // MARK: Notes

    /// A note on the current activity (and optionally a station), or a
    /// general one for the whole practice (general: true; what the end
    /// screen saves, shown as End of Practice Notes on the website).
    func addNote(_ text: String, playerIds: [String], stationId: String?, general: Bool = false) async throws {
        guard !isSample else { throw LiveAPI.Failure(message: "Notes aren't saved in the sample practice.") }
        var row: [String: Any] = ["practice_id": practiceId, "text": text, "created_by": userId]
        if !general, let id = current?.id { row["practice_activity_id"] = id }
        if !general, let stationId { row["station_id"] = stationId }
        let notes: [NoteRow] = try await api.insert("notes", row, select: "id,text,created_at,practice_activity_id,station_id")
        guard let note = notes.first else { return }
        if !playerIds.isEmpty {
            // A failed tag shouldn't lose the note (same as createNote on the web).
            let _: [IgnoredValue]? = try? await api.insert("note_player_tags",
                playerIds.map { ["note_id": note.id, "player_id": $0] }, select: "note_id")
        }
    }

    func loadNotes() async -> [NoteRow] {
        guard !isSample else { return [] }
        return (try? await api.select("notes", [
            "select": "id,text,created_at,created_by,author_kind,author_label,practice_activity_id,station_id,note_player_tags(player_id)",
            "practice_id": "eq.\(practiceId)", "archived_at": "is.null", "order": "created_at.desc",
        ])) ?? []
    }

    // MARK: Scrimmage and benchmarks

    /// The current scrimmage's board, once detail has caught up with it.
    var scrimmageBoard: ScrimmageBoard? {
        guard let d = detail, d.activityId == current?.id, isScrimmage else { return nil }
        return d.scrimmage
    }

    /// Set when the team's plan has no benchmarks: the activity then runs as
    /// a plain timed drill and the record buttons go away (never an upsell).
    @Published var benchmarksLocked = false

    func benchmark(for targetId: String) -> BenchmarkTarget? {
        guard !benchmarksLocked, let d = detail, d.activityId == current?.id else { return nil }
        return d.benchmarks?.first { $0.targetId == targetId }
    }

    // MARK: Overview

    func jump(to activityId: String) { send("jump_to", ["activity_id": activityId]) }

    /// The plan as the server's live updates last sent it.
    private var serverPlan: [PlanActivity] = []

    func loadPlan(quietly: Bool = false) async {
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
            if !quietly { errorMessage = error.localizedDescription }
        }
    }

    func loadSession() async {
        do {
            let rows: [LiveSessionRow] = try await api.select("practice_live_sessions", ["select": "*", "id": "eq.\(sessionId)"])
            lastSynced = Date()
            if let row = rows.first { await receive(row) }
        } catch {
            // Offline for a moment: keep showing the last known state; the
            // sync dot in the header turns amber after a few missed polls.
        }
    }

    /// A polled row. While taps are waiting it means the signal is back, so
    /// they go out first; the coach's screen never jumps back meanwhile.
    private func receive(_ row: LiveSessionRow) async {
        if serverRow == nil || row.version >= serverRow!.version { serverRow = row }
        guard offline.isPending else { return apply(row) }
        await replayOffline()
    }

    private func apply(_ row: LiveSessionRow) {
        if serverRow == nil || row.version >= serverRow!.version { serverRow = row }
        // Never step backwards: a poll that left before a command landed can
        // arrive after it with an older version.
        if let current = session, current.id == row.id, row.version < current.version { return }
        if row != session { session = row }
        if row.status != "active" {
            cues.stopAll()
            ControlCredential.clear()
            LockedCues.clear()
            if #available(iOS 16.2, *) { (activityController as? LiveActivityController)?.end() }
            UIApplication.shared.isIdleTimerDisabled = false
            if !showsEndScreen {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.close(reason: "ended") }
            }
        }
    }

    // MARK: Commands

    func send(_ command: String, _ args: [String: Any] = [:]) {
        if isSample { return sendSample(command, args) }
        guard let current = session else { return }
        let automatic = command == "auto_advance"
        // Taps already waiting, or no answer for a while: act on the phone now
        // and let the server catch up.
        if offline.isPending || (lastSynced != nil && !syncHealthy) {
            if command == "end" { endAfterSync(args) } else { sendOffline(command, args) }
            return
        }
        guard !sending || automatic else { return }
        if !automatic { sending = true }
        Task {
            defer { if !automatic { sending = false } }
            let id = LiveOfflineQueue.newId()
            do {
                let result = try await request(command, args, id, current.version)
                apply(result.session)
                lastSynced = Date()
                if !automatic { cues.tap() }
            } catch {
                if LiveOfflineQueue.isConnection(error) {
                    // Same operation id, in case this one did arrive.
                    if session?.version == current.version { sendOffline(command, args, operationId: id) }
                } else if !automatic {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func request(_ command: String, _ args: [String: Any], _ operationId: String, _ version: Int) async throws -> CommandResult {
        var params: [String: Any] = [
            "p_expected_version": version, "p_operation_id": operationId, "p_command": command, "p_args": args,
        ]
        if let controlToken {
            params["p_token"] = controlToken
            return try await tokenAPI.rpc("live_control_command", params)
        }
        params["p_session_id"] = sessionId
        return try await api.rpc("live_session_command", params)
    }

    // MARK: Without signal

    private static let cantEnd = "There's no signal, so the practice can't be ended yet. Try again once you're connected."

    private func sendOffline(_ command: String, _ args: [String: Any], operationId: String = LiveOfflineQueue.newId()) {
        guard let row = session, isController else { return }
        let automatic = command == "auto_advance"
        // A finished transition moved on when its time ran out, even if the
        // phone was locked then.
        let at = automatic ? min(Date(), plan.phaseEnd ?? Date()) : Date()
        let step = automatic ? "advance" : command
        switch LivePredictor.apply(step, activityId: args["activity_id"] as? String, deltaSeconds: args["delta_seconds"] as? Int ?? 0,
                                   to: row, activities: activities, at: at) {
        case .row(let next):
            // An automatic one that did arrive is recorded under its own
            // name; the replay lines up by position either way.
            offline.add(step, args: args, operationId: operationId, before: row, after: next)
            session = next
            waitingToSync = true
            if !automatic { cues.tap() }
        case .end:
            errorMessage = Self.cantEnd
        case .nothing:
            break
        }
    }

    private func replayOffline() async {
        guard let row = serverRow else { return }
        let result = await offline.replay(from: row) { [weak self] command, args, id, version in
            guard let self else { throw URLError(.cancelled) }
            let answer = try await self.request(command, args, id, version)
            self.serverRow = answer.session
            self.lastSynced = Date()
            return answer
        }
        switch result {
        case .caughtUp(let row):
            settle(on: row)
        case .waiting:
            break
        case .movedOn(let row):
            let ended = row.status != "active"
            settle(on: row)
            if !ended { errorMessage = "The practice was moved from another device while this phone had no signal. Your screen now matches it." }
        case .refused(let message):
            waitingToSync = false
            session = serverRow
            errorMessage = message
        }
    }

    /// Back on the server's row, whatever this phone had worked out.
    private func settle(on row: LiveSessionRow) {
        waitingToSync = false
        serverRow = row
        session = row
        apply(row)
    }

    /// Ending needs the server: send what's waiting, then end.
    private func endAfterSync(_ args: [String: Any]) {
        guard !sending else { return }
        sending = true
        Task {
            defer { sending = false }
            await loadState()
            guard !offline.isPending, syncHealthy, let row = session, row.status == "active" else {
                if session?.status == "active" { errorMessage = Self.cantEnd }
                return
            }
            do { apply(try await request("end", args, LiveOfflineQueue.newId(), row.version).session) }
            catch { errorMessage = LiveOfflineQueue.isConnection(error) ? Self.cantEnd : error.localizedDescription }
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

    var pace: LivePlan.Pace? { plan.pace(scheduledStart: schedule.start, minutes: schedule.minutes) }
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
    var nextDetail: String? { plan.nextDetail }
    var upNext: [PlanActivity] { plan.upNext }

    /// No answer from the server for a while, or taps still waiting to reach it.
    var noSignal: Bool { waitingToSync || (lastSynced != nil && !syncHealthy) }
    var syncHealthy: Bool { isSample || (lastSynced.map { now.timeIntervalSince($0) < 8 } ?? false) }

    // MARK: Lock screen

    private func syncLiveActivity() {
        guard #available(iOS 16.2, *), let controller = activityController as? LiveActivityController, let state = plan.activityState else { return }
        controller.update(teamName: teamName, practiceId: practiceId, canControl: isController, state: state)
    }

    private func scheduleLockedCues() {
        let p = plan
        // Without signal the server's alerts can't arrive, so the phone's own do.
        guard p.isActive, !p.isPaused, !serverAlerts || !syncHealthy || waitingToSync else { return }
        LockedCues.schedule(title: p.displayTitle, remaining: p.remaining, phaseSeconds: p.phaseSeconds,
                            following: p.followingTimedPhase)
    }

    // MARK: Ticking: timed auto-advance and cues

    private func tick() {
        now = Date()
        let p = plan
        guard p.isActive else { return }
        let key = p.phaseKey
        cues.update(phaseKey: key, phaseSeconds: p.phaseSeconds, remaining: p.remaining, running: !p.isPaused,
                    advancesItself: p.advancesItself)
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
    typealias Group = LiveGroup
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
    let teamId: String?
    let presentIds: [String]
    /// Latest attendance per player (present / absent / left_early).
    var statuses: [String: String]?
    let players: [String: Person]
    var groups: [Group]
    let focus: [String: [String: String]]
    /// The current scrimmage's board (names already resolved), if it is one.
    let scrimmage: ScrimmageBoard?
    /// Benchmarks to record in the current activity (the drill or its stations).
    let benchmarks: [BenchmarkTarget]?
}

struct ScrimmageBoard: Decodable, Equatable {
    struct Role: Decodable, Equatable { let id: String; let label: String }
    struct Config: Decodable, Equatable {
        var roundLabel: String?
        var slots: [String]?
        var absPerHitter: Int?
        var coachRoles: [Role]?
        enum CodingKeys: String, CodingKey { case roundLabel, slots, absPerHitter, coachRoles }
        // The builder's config is loose JSON; a field that doesn't fit is skipped.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            roundLabel = try? c.decodeIfPresent(String.self, forKey: .roundLabel)
            slots = try? c.decodeIfPresent([String].self, forKey: .slots)
            absPerHitter = (try? c.decodeIfPresent(Int.self, forKey: .absPerHitter))
                ?? (try? c.decodeIfPresent(String.self, forKey: .absPerHitter)).flatMap { $0.flatMap { Int($0) } }
            coachRoles = try? c.decodeIfPresent([Role].self, forKey: .coachRoles)
        }
    }
    struct Round: Decodable, Equatable {
        /// Slot (P, C, 1B, ..., H1, H2, ...) -> who; nil is an open slot.
        let slots: [String: String?]
        let coachRoles: [String: String?]
        func name(_ slot: String) -> String? { slots[slot] ?? nil }
        var hitters: [String] {
            slots.keys.filter { $0.hasPrefix("H") && Int($0.dropFirst()) != nil }
                .sorted { Int($0.dropFirst())! < Int($1.dropFirst())! }
        }
    }
    let config: Config
    let source: String?
    let rounds: [Round]

    static let fieldSlots = ["P", "C", "1B", "2B", "SS", "3B", "LF", "CF", "RF"]
    var label: String { config.roundLabel ?? "Round" }
    var slots: [String] { config.slots ?? Self.fieldSlots }
}

struct BenchmarkTarget: Decodable, Equatable, Identifiable {
    let targetId: String
    let stationId: String?
    let benchmarkId: String
    let versionId: String?
    let occurrenceKey: String
    let title: String?
    var id: String { targetId }
}

struct NoteRow: Decodable, Identifiable, Equatable {
    struct Tag: Decodable, Equatable { let playerId: String }
    let id: String
    let text: String
    let createdAt: String
    let practiceActivityId: String?
    let stationId: String?
    let createdBy: String?
    let authorKind: String?
    let authorLabel: String?
    let notePlayerTags: [Tag]?
}
