import Foundation

// Everything the native live screens work out from the plan and the
// practice_live_sessions row: where we are, how long this phase is, what
// Next will do, and what to call it. Pure values, shared by the iPhone screen
// (LiveStore), the Apple Watch (WatchStore) and the Live Activity.
//
// Mirrors CommandScreen.jsx (and live_session_command on the server, which
// has the final say on what Next actually does). The timer is never stored
// per tick: elapsed comes from current_phase_started_at, paused_at and
// total_paused_seconds.
struct LivePlan {
    let session: LiveSessionRow?
    let activities: [PlanActivity]
    let userId: String
    let now: Date

    var index: Int {
        guard let id = session?.currentPracticeActivityId else { return 0 }
        return activities.firstIndex { $0.id == id } ?? 0
    }
    var current: PlanActivity? { activities.indices.contains(index) ? activities[index] : nil }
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
    var isActive: Bool { session?.status == "active" }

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

    // When this phase's planned time runs out. Independent of "now" while
    // running, so it only moves with a phase change, a pause or a +-1m.
    var phaseEnd: Date? {
        guard let s = session, let started = Timestamp.parse(s.currentPhaseStartedAt) else { return nil }
        return started.addingTimeInterval(Double(s.totalPausedSeconds + phaseSeconds))
    }

    // What Next will do, for its label.
    var isFinalStep: Bool {
        if isBlock && (inIntro || (blockRotates && rotation < stations.count - 1)) { return false }
        if isScrimmage && (inIntro || scrimmageRound < scrimmageRoundCount - 1) { return false }
        return index >= activities.count - 1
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
        return "Activity \(index + 1) of \(activities.count)"
    }

    var nextLabel: String {
        if isFinalStep { return "End Practice" }
        if isBlock && inIntro { return "Start Rotation 1" }
        if isBlock && blockRotates && !inTransition && rotation < stations.count - 1 { return "Rotate" }
        return "Next"
    }

    /// What Next goes to, when that has a name of its own.
    var nextDetail: String? {
        if isFinalStep { return nil }
        if isBlock && (inIntro || (blockRotates && rotation < stations.count - 1)) { return nil }
        if isScrimmage {
            if inIntro { return nil }
            if scrimmageRound < scrimmageRoundCount - 1 { return "\(current?.scrimmageConfig?.roundLabel ?? "Round") \(scrimmageRound + 2)" }
        }
        return activities.indices.contains(index + 1) ? activities[index + 1].name : nil
    }

    var upNext: [PlanActivity] { Array(activities.dropFirst(index + 1).prefix(3)) }

    // Short title for small spaces (watch, lock screen): the current
    // station's name during a rotation, the destination during a transition.
    var displayTitle: String {
        guard let cur = current else { return "" }
        if isBlock && inTransition, stations.indices.contains(rotation + 1) {
            return "Rotate to \(stations[rotation + 1].name ?? "next station")"
        }
        if isBlock && blockRotates && !inIntro, stations.indices.contains(rotation) {
            return stations[rotation].name ?? cur.name ?? "Stations"
        }
        return cur.name ?? "Untitled"
    }

    // Changes whenever a new phase starts; cues and auto-advance fire at most
    // once per key.
    var phaseKey: String {
        guard let s = session else { return "" }
        return [s.currentPracticeActivityId ?? "", "\(rotation)", "\(inTransition)", "\(inIntro)", "\(scrimmageRound)", s.currentPhaseStartedAt ?? ""].joined(separator: "|")
    }

    // When this phase is a timed one (a transition or an intro), the server
    // starts the next phase on its own the moment it runs out, so that
    // phase's start time and length are already known: lets a locked phone
    // schedule cues past the move. Nil for phases that wait for a tap.
    var followingTimedPhase: (startsIn: Double, seconds: Int, title: String)? {
        guard let cur = current, isActive, !isPaused else { return nil }
        let startsIn = max(0, remaining)
        if isBlock && inIntro {
            let title = blockRotates ? (stations.first?.name ?? cur.name ?? "Stations") : (cur.name ?? "Stations")
            return (startsIn, cur.stationSeconds, title)
        }
        if isBlock && blockRotates && inTransition, stations.indices.contains(rotation + 1) {
            return (startsIn, cur.stationSeconds, stations[rotation + 1].name ?? "Next station")
        }
        if isScrimmage && inIntro {
            return (startsIn, (cur.durationMinutes ?? 0) * 60, cur.name ?? "Scrimmage")
        }
        return nil
    }

    /// A transition or an intro, which moves on when its time is up.
    var advancesItself: Bool {
        (isBlock && blockRotates && inTransition) || ((isBlock || isScrimmage) && inIntro)
    }

    // A station transition or a block/scrimmage intro that has run out moves
    // itself on (the server re-checks the timing, so asking early is harmless).
    var autoAdvanceDue: Bool {
        return isActive && advancesItself && !isPaused && phaseSeconds > 0 && elapsed >= Double(phaseSeconds)
    }
}

// Ahead or behind, measured against the scheduled end (livePace and
// currentActRemainingSecs in constants.js, same rules and rounding).
extension LivePlan {
    struct Pace: Equatable {
        /// Whole minutes past the end the plan is heading for; negative is early.
        let minutesBehind: Int
        let end: Date
        let projectedEnd: Date
    }

    /// Nil without a set length or end time to measure against.
    func pace(scheduledStart: Date?, minutes: Int?) -> Pace? {
        guard let minutes, minutes > 0, let session, current != nil else { return nil }
        let runStart = Timestamp.parse(session.setupConfirmedAt ?? session.createdAt)
        var anchor = scheduledStart
        // Run on another day or hours off: measured from its real start.
        if let run = runStart, anchor.map({ abs(run.timeIntervalSince($0)) > 3 * 3600 }) ?? true { anchor = run }
        guard let anchor else { return nil }
        let later = activities.dropFirst(index + 1).reduce(0) { $0 + Self.runSeconds($1) }
        let projected = now.addingTimeInterval(currentActivityRemaining + Double(later))
        let end = anchor.addingTimeInterval(Double(minutes) * 60)
        return Pace(minutesBehind: Int((projected.timeIntervalSince(end) / 60).rounded()), end: end, projectedEnd: projected)
    }

    /// What's left of this phase (never negative) and of the activity after it.
    private var currentActivityRemaining: Double {
        guard let cur = current else { return 0 }
        let r = max(0, remaining)
        if isBlock {
            let n = stations.count, sd = cur.stationSeconds, td = cur.transitionSeconds
            if !blockRotates { return r + Double(inIntro ? sd : 0) }
            if inIntro { return r + Double(n * sd + max(0, n - 1) * td) }
            let left = max(0, n - 1 - rotation)
            return r + Double(inTransition ? left * sd + max(0, left - 1) * td : left * (sd + td))
        }
        if isScrimmage { return r + Double(inIntro ? (cur.durationMinutes ?? 0) * 60 : 0) }
        return r
    }

    /// How long an activity takes live, with the intro that runs by itself.
    private static func runSeconds(_ a: PlanActivity) -> Int {
        if a.isBlock {
            let intro = a.transitionSeconds > 0 ? a.transitionSeconds : 120
            let n = a.rotates ? a.liveStations.count : 1
            return intro + n * a.stationSeconds + max(0, n - 1) * a.transitionSeconds
        }
        return (a.durationMinutes ?? 0) * 60 + (a.isScrimmage ? 45 : 0)
    }
}
