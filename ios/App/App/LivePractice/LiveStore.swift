import Foundation
import SwiftUI

// State for the native live practice screen. Reads the plan and the
// practice_live_sessions row from Supabase and sends every control action
// through live_session_command, the same server rules the web live screen
// uses, so a tap here, a tap on the web and (later) a tap on the watch all
// mean the same thing.
//
// Derived values (current activity, phase length, elapsed) mirror
// CommandScreen.jsx: the timer is never stored per tick, it's computed from
// current_phase_started_at, paused_at and total_paused_seconds.
@MainActor
final class LiveStore: ObservableObject {
    let api: LiveAPI
    let userId: String
    let sessionId: String
    let practiceId: String

    @Published var teamName: String
    @Published private(set) var session: LiveSessionRow?
    @Published private(set) var activities: [PlanActivity] = []
    @Published private(set) var now = Date()
    @Published private(set) var lastSynced: Date?
    @Published private(set) var sending = false
    @Published var errorMessage: String?

    var onClose: (@MainActor (String) -> Void)?

    private var ticker: Timer?
    private var pollTask: Task<Void, Never>?
    private var autoAdvanceKey: String?
    private let cues = LiveCues()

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
        UIApplication.shared.isIdleTimerDisabled = true
        ticker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        // Poll the session row every 2 seconds and the plan every 30 (a live
        // edit on the web changes the plan). Realtime can replace the fast
        // poll later; polling alone already keeps two devices within ~2s.
        pollTask = Task { [weak self] in
            var round = 0
            while !Task.isCancelled {
                guard let self else { return }
                if round % 15 == 0 { await self.loadPlan() }
                await self.loadSession()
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
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private var closed = false
    func close(reason: String = "closed") {
        guard !closed else { return }
        closed = true
        onClose?(reason)
    }

    // MARK: Loading

    private func loadPlan() async {
        do {
            let select = "id,position,type,name,duration_minutes,description,coaching_points,helper_name,scrimmage_config,scrimmage_rounds,"
                + "sublocations(name),coach:team_staff!practice_activities_team_staff_id_fkey(first_name,last_name),"
                + "station_blocks(rotate,station_duration_seconds,transition_duration_seconds,"
                + "stations(id,position,name,description,coaching_points,helper_name,group_label,archived_at,"
                + "coach:team_staff!stations_team_staff_id_fkey(first_name,last_name),sublocations(name)))"
            let acts: [PlanActivity] = try await api.select("practice_activities", [
                "select": select, "practice_id": "eq.\(practiceId)", "archived_at": "is.null", "order": "position",
            ])
            if acts != activities { activities = acts }
            if teamName.isEmpty {
                let header: [PracticeHeader] = try await api.select("practices", ["select": "name,teams(name)", "id": "eq.\(practiceId)"])
                teamName = header.first?.teams?.name ?? header.first?.name ?? ""
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadSession() async {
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
                let result: CommandResult = try await api.rpc("live_session_command", [
                    "p_session_id": sessionId,
                    "p_expected_version": current.version,
                    "p_operation_id": UUID().uuidString.lowercased(),
                    "p_command": command,
                    "p_args": args,
                ])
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

    // MARK: Derived state (mirrors CommandScreen.jsx)

    var liveActs: [PlanActivity] { activities }
    var index: Int {
        guard let id = session?.currentPracticeActivityId else { return 0 }
        return liveActs.firstIndex { $0.id == id } ?? 0
    }
    var current: PlanActivity? { liveActs.indices.contains(index) ? liveActs[index] : nil }
    var isBlock: Bool { current?.isBlock ?? false }
    var isScrimmage: Bool { current?.isScrimmage ?? false }
    var blockRotates: Bool { isBlock && (current?.rotates ?? true) }
    var stations: [PlanStation] { current?.liveStations ?? [] }
    var rotation: Int { session?.currentRotationNumber ?? 0 }
    var inTransition: Bool { session?.inTransition ?? false }
    var inIntro: Bool { session?.inBlockIntro ?? false }
    var scrimmageRound: Int { session?.scrimmageRoundIdx ?? 0 }
    var scrimmageRoundCount: Int { current?.scrimmageRoundCount ?? current?.scrimmageConfig?.rounds ?? 0 }
    var isController: Bool { session?.controllerUserId.lowercased() == userId }
    var isPaused: Bool { session?.pausedAt != nil }

    var phaseSeconds: Int {
        guard let cur = current else { return 0 }
        if isScrimmage { return inIntro ? 45 : (cur.durationMinutes ?? 0) * 60 }
        if isBlock {
            if inIntro { return cur.transitionSeconds > 0 ? cur.transitionSeconds : 120 }
            return blockRotates && inTransition ? cur.transitionSeconds : cur.stationSeconds
        }
        return (cur.durationMinutes ?? 0) * 60
    }

    var elapsed: Double {
        guard let s = session, let started = Timestamp.parse(s.currentPhaseStartedAt) else { return 0 }
        let end = Timestamp.parse(s.pausedAt) ?? now
        return end.timeIntervalSince(started) - Double(s.totalPausedSeconds)
    }
    var remaining: Double { Double(phaseSeconds) - elapsed }
    var progress: Double { phaseSeconds > 0 ? min(1, max(0, elapsed / Double(phaseSeconds))) : 0 }

    // What Next will do, for its label.
    var isFinalStep: Bool {
        if isBlock && (inIntro || (blockRotates && rotation < stations.count - 1)) { return false }
        if isScrimmage && (inIntro || scrimmageRound < scrimmageRoundCount - 1) { return false }
        return index >= liveActs.count - 1
    }
    var canGoBack: Bool {
        (isBlock && (inTransition || rotation > 0)) || (isScrimmage && !inIntro && scrimmageRound > 0) || index > 0
    }

    var phaseLabel: String {
        if isBlock {
            if inIntro { return "Introduce stations" }
            if inTransition { return "Transition" }
            return blockRotates ? "Rotation \(rotation + 1) of \(stations.count)" : "Stations"
        }
        if isScrimmage {
            if inIntro { return "Scrimmage intro" }
            let label = current?.scrimmageConfig?.roundLabel ?? "Round"
            return scrimmageRoundCount > 0 ? "\(label) \(scrimmageRound + 1) of \(scrimmageRoundCount)" : "Scrimmage"
        }
        return "Activity \(index + 1) of \(liveActs.count)"
    }

    var nextLabel: String {
        if isFinalStep { return "End Practice" }
        if isBlock && inIntro { return "Start Rotation 1" }
        if isBlock && blockRotates && !inTransition && rotation < stations.count - 1 { return "Rotate" }
        return "Next"
    }

    var upNext: [PlanActivity] { Array(liveActs.dropFirst(index + 1).prefix(3)) }

    var syncHealthy: Bool { lastSynced.map { now.timeIntervalSince($0) < 8 } ?? false }

    // MARK: Ticking: timed auto-advance and cues

    private var phaseKey: String {
        guard let s = session else { return "" }
        return [s.currentPracticeActivityId ?? "", "\(rotation)", "\(inTransition)", "\(inIntro)", "\(scrimmageRound)", s.currentPhaseStartedAt ?? ""].joined(separator: "|")
    }

    private func tick() {
        now = Date()
        guard let s = session, s.status == "active" else { return }
        let key = phaseKey
        cues.update(phaseKey: key, phaseSeconds: phaseSeconds, remaining: remaining, running: !isPaused)

        // Same rule as the web: a station transition or a block/scrimmage
        // intro moves itself on when its timer runs out. The server re-checks
        // the timing, so asking early is harmless.
        let timed = (isBlock && blockRotates && inTransition) || ((isBlock || isScrimmage) && inIntro)
        if timed, !isPaused, phaseSeconds > 0, elapsed >= Double(phaseSeconds), autoAdvanceKey != key {
            autoAdvanceKey = key
            send("auto_advance")
        }
    }
}
