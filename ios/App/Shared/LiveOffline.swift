import Foundation

// Keeps a practice moving when the phone has no signal. The coach's taps are
// applied to a local copy of the session row (same rules as
// live_session_command on the server), and replayed in order, each with its
// own operation id, once the server answers again.

/// Where a practice is, without the clock.
struct LivePosition: Equatable {
    let activityId: String?
    let rotation: Int
    let inTransition: Bool
    let inIntro: Bool
    let round: Int

    init(_ row: LiveSessionRow) {
        activityId = row.currentPracticeActivityId
        rotation = row.currentRotationNumber ?? 0
        inTransition = row.inTransition
        inIntro = row.inBlockIntro
        round = row.scrimmageRoundIdx ?? 0
    }
}

/// What a command will do, worked out on the phone. Mirrors
/// live_session_command_core; the server's answer always replaces it.
enum LivePredictor {
    enum Outcome: Equatable {
        case row(LiveSessionRow)
        /// Would finish the practice, which only the server can do.
        case end
        case nothing
    }

    static func apply(_ command: String, activityId: String? = nil, deltaSeconds: Int = 0,
                      to row: LiveSessionRow, activities: [PlanActivity], at now: Date) -> Outcome {
        guard row.status == "active" else { return .nothing }
        var next = row
        switch command {
        case "toggle_play":
            if let paused = Timestamp.parse(row.pausedAt) {
                next.totalPausedSeconds += Int(now.timeIntervalSince(paused).rounded(.down))
                next.pausedAt = nil
            } else {
                next.pausedAt = Timestamp.string(now)
            }
            return .row(next)
        case "nudge":
            next.totalPausedSeconds -= deltaSeconds
            return .row(next)
        case "end":
            return .end
        case "jump_to":
            guard let target = activities.first(where: { $0.id == activityId }) else { return .nothing }
            return .row(enter(target, row, now))
        default:
            break
        }

        guard !activities.isEmpty else { return .nothing }
        let index = activities.firstIndex { $0.id == row.currentPracticeActivityId } ?? 0
        let current = activities[index]
        let rotation = row.currentRotationNumber ?? 0
        let round = row.scrimmageRoundIdx ?? 0

        if command == "go_back" {
            if current.isBlock && row.inTransition { return .row(rotate(to: rotation, row, now)) }
            if current.isBlock && rotation > 0 { return .row(rotate(to: rotation - 1, row, now)) }
            if current.isScrimmage && !row.inBlockIntro && round > 0 {
                next.scrimmageRoundIdx = round - 1
                return .row(next)
            }
            return index > 0 ? .row(enter(activities[index - 1], row, now)) : .nothing
        }
        guard command == "advance" else { return .nothing }

        if current.isBlock {
            if row.inBlockIntro { return .row(rotate(to: 0, row, now)) }
            if current.rotates && rotation < current.liveStations.count - 1 {
                if !row.inTransition && current.transitionSeconds > 0 {
                    next.inTransition = true
                    return .row(restartClock(next, now))
                }
                return .row(rotate(to: rotation + 1, row, now))
            }
        }
        if current.isScrimmage {
            if row.inBlockIntro {
                next.inBlockIntro = false
                next.inTransition = false
                return .row(restartClock(next, now))
            }
            // The clock keeps running through a scrimmage's rounds.
            if round < (current.scrimmageRoundCount ?? current.scrimmageConfig?.rounds ?? 0) - 1 {
                next.scrimmageRoundIdx = round + 1
                return .row(next)
            }
        }
        return index < activities.count - 1 ? .row(enter(activities[index + 1], row, now)) : .end
    }

    private static func enter(_ a: PlanActivity, _ row: LiveSessionRow, _ now: Date) -> LiveSessionRow {
        var next = rotate(to: 0, row, now)
        next.currentPracticeActivityId = a.id
        next.scrimmageRoundIdx = 0
        next.inBlockIntro = a.isBlock || a.isScrimmage
        return next
    }

    private static func rotate(to n: Int, _ row: LiveSessionRow, _ now: Date) -> LiveSessionRow {
        var next = row
        next.currentRotationNumber = n
        next.inTransition = false
        next.inBlockIntro = false
        return restartClock(next, now)
    }

    private static func restartClock(_ row: LiveSessionRow, _ now: Date) -> LiveSessionRow {
        var next = row
        next.currentPhaseStartedAt = Timestamp.string(now)
        next.pausedAt = nil
        next.totalPausedSeconds = 0
        return next
    }

    static func elapsed(_ row: LiveSessionRow, at now: Date) -> Double {
        guard let started = Timestamp.parse(row.currentPhaseStartedAt) else { return 0 }
        return (Timestamp.parse(row.pausedAt) ?? now).timeIntervalSince(started) - Double(row.totalPausedSeconds)
    }
}

/// Taps waiting for the server, and the practice as the coach sees it.
@MainActor
final class LiveOfflineQueue {
    struct Entry {
        let command: String
        let args: [String: Any]
        let operationId: String
        let before: LivePosition
    }

    enum Replay: Equatable {
        /// Everything is on the server; this is its row.
        case caughtUp(LiveSessionRow)
        /// Still no answer. Try again after the next good poll.
        case waiting
        /// The practice went somewhere else meanwhile, so the taps were let go.
        case movedOn(LiveSessionRow)
        /// The server said no (another coach took control, for one).
        case refused(String)
    }

    typealias Send = (_ command: String, _ args: [String: Any], _ operationId: String, _ version: Int) async throws -> CommandResult

    private(set) var entries: [Entry] = []
    private(set) var local: LiveSessionRow?
    private var clockChanged = false
    private var replaying = false
    private var serverErrors = 0

    var isPending: Bool { local != nil }

    /// Records a tap already applied to `after`. A pause or added minute isn't
    /// replayed: the clock is matched once at the end.
    func add(_ command: String, args: [String: Any] = [:], operationId: String, before: LiveSessionRow, after: LiveSessionRow) {
        if command == "toggle_play" || command == "nudge" {
            clockChanged = true
        } else {
            entries.append(Entry(command: command, args: args, operationId: operationId, before: LivePosition(before)))
        }
        local = after
    }

    func clear() {
        entries = []
        local = nil
        clockChanged = false
        serverErrors = 0
    }

    /// No answer at all, or one that isn't the server's (a wifi sign-in page).
    nonisolated static func isConnection(_ error: Error) -> Bool {
        if let failure = error as? LiveAPI.Failure { return (failure.status ?? 0) >= 500 }
        return error is URLError || error is DecodingError
    }

    func replay(from row: LiveSessionRow, now: () -> Date = Date.init, send: Send) async -> Replay {
        guard isPending, !replaying else { return .waiting }
        replaying = true
        defer { replaying = false }
        var server = row
        do {
            // Taps can arrive while this runs; they join the end of the line.
            for _ in 0..<200 {
                guard let local else { return .waiting }
                guard server.status == "active" else { return letGo(server) }
                if let entry = entries.first {
                    let answer = try await send(entry.command, entry.args, entry.operationId, server.version)
                    guard isPending else { return .waiting }
                    server = answer.session
                    if answer.status != "stale" { entries.removeFirst() }
                    guard server.status == "active", lineUp(with: server) else { return letGo(server) }
                    continue
                }
                guard LivePosition(server) == LivePosition(local) else { return letGo(server) }
                clockChanged = false
                if (server.pausedAt == nil) != (local.pausedAt == nil) {
                    let answer = try await send("toggle_play", [:], Self.newId(), server.version)
                    if answer.status == "stale" { return .waiting }
                    server = answer.session
                    continue
                }
                let at = now()
                let behind = Int((LivePredictor.elapsed(local, at: at) - LivePredictor.elapsed(server, at: at)).rounded())
                if abs(behind) >= 2 {
                    let answer = try await send("nudge", ["delta_seconds": behind], Self.newId(), server.version)
                    if answer.status == "stale" { return .waiting }
                    server = answer.session
                }
                if entries.isEmpty && !clockChanged {
                    clear()
                    return .caughtUp(server)
                }
            }
            return letGo(server)
        } catch {
            guard Self.isConnection(error) else {
                clear()
                return .refused(error.localizedDescription)
            }
            // A server that keeps failing on one tap shouldn't hold the rest.
            if error is LiveAPI.Failure {
                serverErrors += 1
                if serverErrors >= 5 { return letGo(server) }
            }
            return .waiting
        }
    }

    nonisolated static func newId() -> String { UUID().uuidString.lowercased() }

    private func letGo(_ server: LiveSessionRow) -> Replay {
        clear()
        return .movedOn(server)
    }

    /// Finds the server's place in the line, skipping taps it no longer needs
    /// (it starts a finished transition's next rotation by itself).
    private func lineUp(with server: LiveSessionRow) -> Bool {
        let place = LivePosition(server)
        if let i = entries.firstIndex(where: { $0.before == place }) {
            entries.removeFirst(i)
            return true
        }
        guard let local, place == LivePosition(local) else { return false }
        entries = []
        return true
    }
}
