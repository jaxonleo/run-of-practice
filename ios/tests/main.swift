import Foundation

// Checks the no-signal queue (Shared/LiveOffline.swift) against a stand-in
// server that drops requests, answers late and moves on by itself.
// Run: bash scripts/test_live_offline.sh

var failures = 0
func check(_ ok: Bool, _ what: String) { if !ok { failures += 1; print("FAIL  \(what)") } }

let stations = (0..<3).map { i in
    try! JSONDecoder().decode(PlanStation.self, from: Data("{\"id\":\"s\(i)\",\"position\":\(i),\"name\":\"S\(i)\"}".utf8))
}
func plan(_ id: String, _ pos: Int, _ type: String, transition: Int = 60) -> PlanActivity {
    PlanActivity(id: id, position: pos, type: type, name: id, durationMinutes: 10,
                 scrimmageRoundCount: type == "scrimmage" ? 3 : nil,
                 stationBlocks: type == "station_block"
                    ? PlanStationBlock(rotate: true, stationDurationSeconds: 300, transitionDurationSeconds: transition, stations: stations) : nil)
}
let acts = [plan("a", 0, "activity"), plan("b", 1, "station_block"), plan("c", 2, "scrimmage"), plan("d", 3, "activity")]

func fresh() -> LiveSessionRow {
    LiveSessionRow(id: "x", status: "active", controllerUserId: "u", version: 1, currentPracticeActivityId: "a",
                   currentRotationNumber: 0, inTransition: false, inBlockIntro: false,
                   currentPhaseStartedAt: Timestamp.string(Date()), pausedAt: nil, totalPausedSeconds: 0, scrimmageRoundIdx: 0)
}

@MainActor final class Server {
    var row = fresh()
    var done = Set<String>()
    var clock = Date()
    /// 0 = never. Lost before arriving, and lost on the way back.
    var lostOut = 0.0, lostBack = 0.0
    var refuse = false

    func run(_ c: String, _ args: [String: Any], _ id: String, _ v: Int) throws -> CommandResult {
        if Double.random(in: 0..<1) < lostOut { throw URLError(.timedOut) }
        if refuse { throw LiveAPI.Failure(message: "only the controlling coach can do that", status: 403) }
        let answer: CommandResult
        if done.contains(id) { answer = CommandResult(status: "duplicate", session: row) }
        else if v != row.version { answer = CommandResult(status: "stale", session: row) }
        else {
            apply(c, args)
            done.insert(id)
            answer = CommandResult(status: "ok", session: row)
        }
        if Double.random(in: 0..<1) < lostBack { throw URLError(.networkConnectionLost) }
        return answer
    }
    func apply(_ c: String, _ args: [String: Any] = [:]) {
        if case .row(var next) = LivePredictor.apply(c, activityId: args["activity_id"] as? String,
            deltaSeconds: args["delta_seconds"] as? Int ?? 0, to: row, activities: acts, at: clock) {
            next.version = row.version + 1
            row = next
        }
    }
}

@MainActor final class Phone {
    let queue = LiveOfflineQueue()
    var row: LiveSessionRow
    var clock = Date()
    init(_ r: LiveSessionRow) { row = r }
    func tap(_ c: String, _ args: [String: Any] = [:], id: String = LiveOfflineQueue.newId()) {
        if case .row(let next) = LivePredictor.apply(c, activityId: args["activity_id"] as? String,
            deltaSeconds: args["delta_seconds"] as? Int ?? 0, to: row, activities: acts, at: clock) {
            queue.add(c, args: args, operationId: id, before: row, after: next)
            row = next
        }
    }
    func sync(_ s: Server) async -> LiveOfflineQueue.Replay {
        await queue.replay(from: s.row, now: { self.clock }) { try s.run($0, $1, $2, $3) }
    }
}

@MainActor func tests() async {
    // The whole plan, forwards, step by step.
    var r = fresh(); var trail: [String] = []
    while case .row(let n) = LivePredictor.apply("advance", to: r, activities: acts, at: Date()) {
        r = n
        trail.append("\(n.currentPracticeActivityId!)\(n.currentRotationNumber!)\(n.inBlockIntro ? "i" : "")\(n.inTransition ? "t" : "")r\(n.scrimmageRoundIdx!)")
    }
    check(trail == ["b0ir0", "b0r0", "b0tr0", "b1r0", "b1tr0", "b2r0", "c0ir0", "c0r0", "c0r1", "c0r2", "d0r0"], "walk through the plan: \(trail)")
    check(LivePredictor.apply("go_back", to: fresh(), activities: acts, at: Date()) == .nothing, "back at the start does nothing")

    // Simple: two taps, then signal.
    var s = Server(); var p = Phone(s.row)
    p.tap("advance"); p.tap("advance")
    p.clock += 90; s.clock += 90
    if case .caughtUp(let row) = await p.sync(s) {
        check(LivePosition(row) == LivePosition(p.row), "same place")
        check(abs(LivePredictor.elapsed(row, at: p.clock) - 90) < 2, "same clock, got \(LivePredictor.elapsed(row, at: p.clock))")
    } else { check(false, "caught up") }

    // The first tap did arrive; only its answer was lost.
    s = Server(); p = Phone(s.row)
    _ = try? s.run("advance", [:], "op1", 1)
    p.tap("advance", id: "op1"); p.tap("advance")
    if case .caughtUp(let row) = await p.sync(s) { check(row.version == 3 && LivePosition(row) == LivePosition(p.row), "no double move, version \(row.version)") }
    else { check(false, "caught up after a lost answer") }

    // The server finished a transition by itself while the phone did too.
    s = Server(); p = Phone(s.row)
    for _ in 0..<3 { s.apply("advance") }
    p.row = s.row
    p.tap("advance"); s.apply("advance"); p.tap("advance")
    if case .caughtUp(let row) = await p.sync(s) { check(LivePosition(row) == LivePosition(p.row), "transition not doubled") }
    else { check(false, "caught up with a self-advanced server") }

    // Paused without signal.
    s = Server(); p = Phone(s.row)
    p.clock += 30; p.tap("toggle_play"); p.clock += 100; s.clock = p.clock
    if case .caughtUp(let row) = await p.sync(s) {
        check(row.pausedAt != nil && abs(LivePredictor.elapsed(row, at: p.clock) - 30) < 2, "paused at 30, got \(LivePredictor.elapsed(row, at: p.clock))")
    } else { check(false, "caught up paused") }

    // Someone else took it elsewhere, or took control.
    s = Server(); p = Phone(s.row)
    p.tap("advance"); s.apply("jump_to", ["activity_id": "d"])
    if case .movedOn(let row) = await p.sync(s) { check(row.currentPracticeActivityId == "d" && !p.queue.isPending, "follows the other coach") }
    else { check(false, "noticed the other coach") }
    s = Server(); p = Phone(s.row); s.refuse = true
    p.tap("advance")
    if case .refused = await p.sync(s) { check(!p.queue.isPending, "let go when refused") } else { check(false, "refused") }

    // Anything goes: random taps on a terrible connection always end together.
    let taps = ["advance", "advance", "advance", "go_back", "toggle_play", "nudge"]
    for run in 0..<3000 {
        s = Server(); p = Phone(s.row)
        s.lostOut = 0.3; s.lostBack = 0.3
        var last: LiveOfflineQueue.Replay = .waiting
        for _ in 0..<Int.random(in: 1...12) {
            let gap = Double.random(in: 0...40)
            p.clock += gap; s.clock += gap
            if Bool.random(), p.queue.isPending {
                last = await p.sync(s)
                if case .caughtUp(let row) = last { p.row = row }
            }
            let t = taps.randomElement()!
            p.tap(t, t == "nudge" ? ["delta_seconds": -60] : [:])
        }
        var tries = 0
        while p.queue.isPending && tries < 500 {
            tries += 1
            last = await p.sync(s)
            if case .caughtUp(let row) = last {
                check(LivePosition(row) == LivePosition(p.row), "run \(run): place")
                check((row.pausedAt == nil) == (p.row.pausedAt == nil), "run \(run): pause")
                let gap = LivePredictor.elapsed(row, at: p.clock) - LivePredictor.elapsed(p.row, at: p.clock)
                check(abs(gap) < 3, "run \(run): clock off by \(gap)")
            } else if last != .waiting { check(false, "run \(run): \(last)"); break }
        }
        check(!p.queue.isPending, "run \(run): never settled")
    }
}

await tests()
print(failures == 0 ? "All good" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
