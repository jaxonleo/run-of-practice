import JavaScriptCore
import SwiftUI

// Scrimmage lineups (Everyone Rotates). The boards are made by the website's
// own code, bundled as scrimmage-engine.js (scripts/build_scrimmage_engine.mjs),
// so the app and the website can't drift apart. Practice Setup makes or
// repairs the board for who's here; the Builder edits the rules.

/// A scrimmage's rules: the loose JSON the website keeps in
/// scrimmage_config. Anything not edited here is carried along untouched.
struct ScrimmageRules: Equatable {
    static let fieldSlots = ["P", "C", "1B", "2B", "3B", "SS", "LF", "CF", "RF"]
    private(set) var json: String

    init(json: String?) { self.json = json ?? "{}" }

    var values: [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
    }

    mutating func set(_ key: String, _ value: Any) {
        var v = values
        v[key] = value
        if let data = try? JSONSerialization.data(withJSONObject: v, options: .sortedKeys), let s = String(data: data, encoding: .utf8) { json = s }
    }

    private func int(_ key: String, _ fallback: Int) -> Int {
        let n = (values[key] as? NSNumber)?.intValue ?? (values[key] as? String).flatMap(Int.init) ?? fallback
        return max(1, n)
    }

    var rounds: Int { get { int("rounds", 10) } set { set("rounds", newValue) } }
    var absPerHitter: Int { get { int("absPerHitter", 2) } set { set("absPerHitter", newValue) } }
    var catcherHold: Int { get { int("catcherHold", 2) } set { set("catcherHold", newValue) } }
    var pitcherRoundsMax: Int { get { int("pitcherRoundsMax", 1) } set { set("pitcherRoundsMax", newValue) } }
    /// Nil is Auto: everyone not in the field bats.
    var hittersPerRound: Int? {
        get { (values["hittersPerRound"] as? NSNumber)?.intValue }
        set { set("hittersPerRound", newValue.map { $0 as Any } ?? "auto") }
    }
    var slots: [String] { get { values["slots"] as? [String] ?? Self.fieldSlots } set { set("slots", newValue) } }
    var roundLabel: String { get { values["roundLabel"] as? String ?? "Round" } set { set("roundLabel", newValue) } }
    /// The label as shown: never blank.
    var unit: String { roundLabel.nilIfBlank ?? "Round" }

    var locks: [String: [String: Any]] { values["locks"] as? [String: [String: Any]] ?? [:] }
    /// Coach roles as every round starts with them (role id: who).
    var roles: [String: Any] {
        let who = values["roleAssignees"] as? [String: Any] ?? [:]
        return (values["coachRoles"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
            .reduce(into: [:]) { $0[$1] = who[$1] ?? NSNull() }
    }
}

typealias ScrimmageRounds = [[String: Any]]

@MainActor
enum ScrimmageEngine {
    private static let context: JSContext? = {
        guard let url = Bundle.main.url(forResource: "scrimmage-engine", withExtension: "js"),
              let source = try? String(contentsOf: url, encoding: .utf8), let c = JSContext() else { return nil }
        c.evaluateScript(source)
        c.evaluateScript("function ropBoard(fn, input, board) { return JSON.stringify(ROPScrimmage[fn](JSON.parse(input), board ? JSON.parse(board) : undefined).board) }")
        return c
    }()

    static func rounds(fromJSON json: String?) -> ScrimmageRounds? {
        guard let json, let r = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? ScrimmageRounds, !r.isEmpty else { return nil }
        return r
    }

    /// A new board for these players.
    static func generate(_ rules: ScrimmageRules, players: [Player]) -> ScrimmageRounds? {
        let seed = String(UUID().uuidString.lowercased().prefix(8))
        guard let made = run("generateScrimmageBoard", input(rules, players, rounds: rules.rounds, seed: seed), nil) else { return nil }
        return made.map { ["slots": $0["slots"] ?? [String: Any](), "coachRoles": rules.roles] }
    }

    /// The same board with the fewest changes that make it fit these players.
    static func repair(_ rounds: ScrimmageRounds, _ rules: ScrimmageRules, players: [Player]) -> ScrimmageRounds? {
        let seed = rules.values["seed"] as? String ?? "scrimmage"
        let bare = rounds.map { ["slots": $0["slots"] ?? [String: Any]()] }
        guard let made = run("repairScrimmageBoard", input(rules, players, rounds: rounds.count, seed: seed), bare) else { return nil }
        return made.enumerated().map { i, r in
            ["slots": r["slots"] ?? [String: Any](), "coachRoles": (rounds.indices.contains(i) ? rounds[i]["coachRoles"] : nil) ?? rules.roles]
        }
    }

    /// The board to start with, or nil when the one there already fits who's
    /// here (the website's Ready / Needs repair / Not generated).
    static func lineup(_ rules: ScrimmageRules, rounds: ScrimmageRounds?, present: [Player]) -> ScrimmageRounds? {
        guard !present.isEmpty else { return nil }
        guard let rounds else { return generate(rules, players: present) }
        let assigned = Set(rounds.flatMap { ($0["slots"] as? [String: Any] ?? [:]).values.compactMap { ($0 as? [String: Any])?["player_id"] as? String } })
        let playing = Set(present.map(\.id).filter { rules.locks[$0]?["sitOut"] as? Bool != true })
        return assigned == playing ? nil : repair(rounds, rules, players: present)
    }

    /// A planned board after its rules changed: the right number of rounds,
    /// nobody in a position that was turned off, then repaired.
    static func refit(_ rounds: ScrimmageRounds, _ rules: ScrimmageRules, players: [Player]) -> ScrimmageRounds? {
        let on = Set(rules.slots)
        var next: ScrimmageRounds = rounds.prefix(rules.rounds).map { r in
            var r = r
            r["slots"] = (r["slots"] as? [String: Any] ?? [:]).filter { on.contains($0.key) || !ScrimmageRules.fieldSlots.contains($0.key) }
            return r
        }
        while next.count < rules.rounds { next.append(["slots": [String: Any](), "coachRoles": rules.roles]) }
        return repair(next, rules, players: players)
    }

    private static func input(_ rules: ScrimmageRules, _ players: [Player], rounds: Int, seed: String) -> [String: Any] {
        let locks = rules.locks
        return [
            "players": players.filter { locks[$0.id]?["sitOut"] as? Bool != true }.map { p -> [String: Any] in
                ["id": p.id, "name": [p.firstName, p.lastName].compactMap { $0?.nilIfBlank }.joined(separator: " "),
                 "positions": p.positions ?? [], "locks": locks[p.id] ?? [:]]
            },
            "rounds": rounds, "slots": rules.slots, "hittersPerRound": rules.hittersPerRound.map { $0 as Any } ?? "auto",
            "catcherHold": rules.catcherHold, "pitcherRoundsMax": rules.pitcherRoundsMax, "roundLabel": rules.unit, "seed": seed,
        ]
    }

    private static func run(_ function: String, _ input: [String: Any], _ board: ScrimmageRounds?) -> ScrimmageRounds? {
        func text(_ v: Any) -> String? { (try? JSONSerialization.data(withJSONObject: v)).flatMap { String(data: $0, encoding: .utf8) } }
        guard let context, let i = text(input) else { return nil }
        var args: [Any] = [function, i]
        if let board { guard let b = text(board) else { return nil }; args.append(b) }
        context.exception = nil
        let out = context.objectForKeyedSubscript("ropBoard")?.call(withArguments: args)
        guard context.exception == nil, let out, out.isString else { return nil }
        return rounds(fromJSON: out.toString())
    }
}

// MARK: - Practice Setup

/// Makes sure every scrimmage in a practice has a board that fits who's here
/// before it starts. A board that can't be made never holds up the practice.
@MainActor
enum ScrimmageSetup {
    static func prepare(_ api: LiveAPI, sessionId: String, practiceId: String, present: [Player], userId: String) async {
        struct Act: Decodable { let id: String; let config: String?; let rounds: String? }
        struct Saved: Decodable { let rounds: String? }
        guard let acts: [Act] = try? await api.select("practice_activities", [
            "select": "id,config:scrimmage_config::text,rounds:scrimmage_rounds::text", "practice_id": "eq.\(practiceId)",
            "type": "eq.scrimmage", "archived_at": "is.null"]) else { return }
        for a in acts {
            guard let saved: [Saved] = try? await api.select("session_scrimmage_boards", [
                "select": "rounds::text", "live_session_id": "eq.\(sessionId)", "practice_activity_id": "eq.\(a.id)",
                "order": "created_at.desc", "limit": "1"]) else { continue }
            let now = ScrimmageEngine.rounds(fromJSON: saved.first?.rounds) ?? ScrimmageEngine.rounds(fromJSON: a.rounds)
            guard let board = ScrimmageEngine.lineup(ScrimmageRules(json: a.config), rounds: now, present: present) else { continue }
            try? await api.insertRows("session_scrimmage_boards", [[
                "live_session_id": sessionId, "practice_activity_id": a.id, "rounds": board, "created_by": userId]])
        }
    }
}

// MARK: - Rules

/// The website's Round rules, in the Builder and in a template.
struct ScrimmageRulesSections: View {
    @Binding var json: String?
    /// Is a lineup already planned (it's adjusted when the practice is saved)?
    let hasBoard: Bool

    private var rules: ScrimmageRules { ScrimmageRules(json: json) }
    private func bind<T>(_ path: WritableKeyPath<ScrimmageRules, T>) -> Binding<T> {
        Binding(get: { rules[keyPath: path] }, set: { v in
            var r = rules
            r[keyPath: path] = v
            json = r.json
        })
    }

    var body: some View {
        let r = rules
        let unit = r.unit.lowercased()
        ROPSection {
            Stepper(value: bind(\.rounds), in: 1...40) { LabeledContent("\(r.unit)s", value: "\(r.rounds)") }
            LabeledContent("Called") {
                TextField("Round", text: bind(\.roundLabel)).multilineTextAlignment(.trailing)
            }
        } header: { SectionLabel("Everyone rotates") } footer: {
            Text(hasBoard ? "The planned lineup is adjusted to these rules when you save the practice, and to who's there when it starts."
                 : "Players rotate through positions and at-bats as evenly as the roster allows. The lineup is made from who's there when practice starts.")
        }
        ROPSection {
            Toggle("Everyone not in the field bats", isOn: Binding(get: { r.hittersPerRound == nil }, set: { on in
                bind(\.hittersPerRound).wrappedValue = on ? nil : 3
            }))
            if let n = r.hittersPerRound {
                Stepper(value: Binding(get: { n }, set: { bind(\.hittersPerRound).wrappedValue = $0 }), in: 1...12) {
                    LabeledContent("Hitters per \(unit)", value: "\(n)")
                }
            }
            Stepper(value: bind(\.absPerHitter), in: 1...6) { LabeledContent("At-bats per hitter", value: "\(r.absPerHitter)") }
            Stepper(value: bind(\.catcherHold), in: 1...max(1, r.rounds)) {
                LabeledContent("Catcher stays for", value: "\(r.catcherHold) \(unit)\(r.catcherHold == 1 ? "" : "s")")
            }
            Stepper(value: bind(\.pitcherRoundsMax), in: 1...max(1, r.rounds)) {
                LabeledContent("Each pitcher throws", value: "\(r.pitcherRoundsMax) \(unit)\(r.pitcherRoundsMax == 1 ? "" : "s")")
            }
        } header: { SectionLabel("Rules") }
        ROPSection {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 56), spacing: 8)], spacing: 8) {
                ForEach(ScrimmageRules.fieldSlots, id: \.self) { s in
                    let on = r.slots.contains(s)
                    Button {
                        let next = ScrimmageRules.fieldSlots.filter { $0 == s ? !on : r.slots.contains($0) }
                        if !next.isEmpty { bind(\.slots).wrappedValue = next }
                    } label: {
                        Text(s).font(.condensed(16, .bold)).frame(maxWidth: .infinity, minHeight: 40)
                            .foregroundStyle(on ? .white : ROP.inkSoft)
                            .background(on ? ROP.buttonFill : ROP.surface, in: RoundedRectangle(cornerRadius: ROP.radiusMedium))
                            .overlay(RoundedRectangle(cornerRadius: ROP.radiusMedium).stroke(on ? .clear : ROP.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.vertical, 4)
        } header: { SectionLabel("Positions in the field") } footer: {
            Text("Turn P off for coach pitch, or outfield spots off for a small roster.")
        }
    }
}
