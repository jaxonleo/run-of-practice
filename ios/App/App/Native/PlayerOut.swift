import SwiftUI

// Player Out: the website's AbsencePicker. A coach records who told them in
// advance they'll miss a practice (planned_absences), or part of one
// (planned_partial_attendance). Two ways in: from a practice ("Who's out?")
// or from a player (Home's Player Out or their profile).
// start_or_join_live_session leaves players who are out or late out of the
// default present list, so Practice Setup picks it up on its own.

struct PlannedAbsence: Decodable, Hashable {
    let practiceId: String
    let playerId: String
}

extension AppStore {
    /// What's been said about each player for each practice. Nobody listed is
    /// expected as usual. canPart is false where the server has no late or
    /// early yet.
    func plannedStatuses(practiceIds: [String]) async -> (known: [PlannedAbsence: PlannedStatus], canPart: Bool) {
        struct Part: Decodable { let practiceId: String; let playerId: String; let kind: String }
        guard !practiceIds.isEmpty, let api = try? await api() else { return ([:], false) }
        let filter = "in.(\(practiceIds.joined(separator: ",")))"
        async let outRows: [PlannedAbsence] = api.select("planned_absences", ["select": "practice_id,player_id", "practice_id": filter])
        async let partRows: [Part] = api.select("planned_partial_attendance", ["select": "practice_id,player_id,kind", "practice_id": filter])
        var known: [PlannedAbsence: PlannedStatus] = [:]
        let parts = try? await partRows
        for p in parts ?? [] { known[PlannedAbsence(practiceId: p.practiceId, playerId: p.playerId)] = PlannedStatus(rawValue: p.kind) }
        for o in (try? await outRows) ?? [] { known[o] = .out }
        return (known, parts != nil)
    }

    func plannedAbsences(practiceIds: [String]) async -> [PlannedAbsence] {
        await plannedStatuses(practiceIds: practiceIds).known.filter { $0.value == .out }.map(\.key)
    }

    /// Saves only what changed, all together.
    func setPlanned(_ now: [PlannedAbsence: PlannedStatus], was: [PlannedAbsence: PlannedStatus], canPart: Bool) async throws {
        let changed = Set(now.keys).union(was.keys).filter { (now[$0] ?? .coming) != (was[$0] ?? .coming) }
        guard !changed.isEmpty else { return }
        let api = try await api()
        if canPart {
            try await api.call("set_planned_attendance", ["p_changes": changed.map {
                ["practice_id": $0.practiceId, "player_id": $0.playerId, "status": (now[$0] ?? .coming).rawValue]
            }])
            return
        }
        for a in changed where now[a] != .out {
            try await api.delete("planned_absences", filter: ["practice_id": "eq.\(a.practiceId)", "player_id": "eq.\(a.playerId)"])
        }
        let add = changed.filter { now[$0] == .out }
        if !add.isEmpty {
            try await api.insertRows("planned_absences", add.map { ["practice_id": $0.practiceId, "player_id": $0.playerId, "noted_by": userId] })
        }
    }

    /// The team's upcoming practices a player could be marked out for.
    func absenceCandidates(teamId: String) -> [Practice] {
        upcoming.filter { $0.teamId == teamId && $0.status != "cancelled" }
    }
}

enum AbsenceMode: Identifiable {
    case forPractice(Practice)
    /// nil player: pick a team (when there's more than one) and a player first.
    case forPlayer(Player?)

    var id: String {
        switch self {
        case .forPractice(let p): return "practice:\(p.id)"
        case .forPlayer(let p): return "player:\(p?.id ?? "")"
        }
    }
}

struct AbsencePicker: View {
    @ObservedObject var store: AppStore
    let mode: AbsenceMode
    var onSaved: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @State private var path: [Step] = []
    @State private var player: Player?

    enum Step: Hashable { case players(teamId: String?), practices(Player) }

    var body: some View {
        NavigationStack(path: $path) {
            root
                .navigationDestination(for: Step.self) { step in
                    switch step {
                    case .players(let teamId): playerList(teamId: teamId)
                    case .practices(let p): PracticesForPlayer(store: store, player: p, onSaved: { onSaved(); dismiss() })
                    }
                }
        }
        .tint(ROP.field)
    }

    @ViewBuilder private var root: some View {
        switch mode {
        case .forPractice(let practice):
            PlayersForPractice(store: store, practice: practice, onSaved: { onSaved(); dismiss() })
        case .forPlayer(let preset?):
            PracticesForPlayer(store: store, player: preset, onSaved: { onSaved(); dismiss() })
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        case .forPlayer(nil):
            if store.data.teams.count > 1 { teamList } else { playerList(teamId: store.data.teams.first?.id) }
        }
    }

    /// Head-coach teams first, then assistant, then by name (the website's roleRank).
    private var teamList: some View {
        let teams = store.data.teams.sorted {
            let a = store.isHeadCoach(teamId: $0.id) ? 0 : 1, b = store.isHeadCoach(teamId: $1.id) ? 0 : 1
            return a != b ? a < b : $0.name < $1.name
        }
        return List {
            ROPSection("Which team?") {
                ForEach(teams) { t in
                    NavigationLink(value: Step.players(teamId: t.id)) {
                        HStack(spacing: 10) {
                            TeamBadge(team: t, size: 30)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(t.name).foregroundStyle(ROP.ink)
                                Text(store.isHeadCoach(teamId: t.id) ? "Head Coach" : "Assistant Coach").font(.footnote).foregroundStyle(ROP.textMuted)
                            }
                        }
                    }
                }
            }
        }
        .ropForm()
        .navigationTitle("Who's out?")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
    }

    private func playerList(teamId: String?) -> some View {
        let players = teamId.map { store.players(of: $0) } ?? []
        return List {
            ROPSection {
                if players.isEmpty { Text("No players yet.").foregroundStyle(ROP.textMuted) }
                ForEach(players) { p in
                    NavigationLink(value: Step.practices(p)) {
                        HStack {
                            Text(p.name).foregroundStyle(ROP.ink)
                            Spacer()
                            if let j = p.jerseyNumber, !j.isEmpty { Text("#\(j)").font(.mono(13)).foregroundStyle(ROP.textDim) }
                        }
                    }
                }
            }
        }
        .ropForm()
        .navigationTitle("Who's out?")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if path.isEmpty { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

private let dialHint = "Tap an icon to choose, or hold it and slide to a choice."

/// How each player, and coach, is expected at one practice.
private struct PlayersForPractice: View {
    @ObservedObject var store: AppStore
    let practice: Practice
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var was: [PlannedAbsence: PlannedStatus] = [:]
    @State private var now: [PlannedAbsence: PlannedStatus] = [:]
    @State private var canPart = true
    /// Nil when coach absences can't be kept.
    @State private var coachesWere: Set<String>?
    @State private var coachesOut: Set<String> = []
    @State private var tray: StatusTray?
    @State private var loaded = false
    @State private var saving = false
    @State private var error: String?

    private func key(_ id: String) -> PlannedAbsence { PlannedAbsence(practiceId: practice.id, playerId: id) }
    private func isCoach(_ id: String) -> Bool { id.hasPrefix("coach:") }
    private func options(_ id: String) -> [PlannedStatus] { isCoach(id) || !canPart ? [.coming, .out] : PlannedStatus.allCases }
    private func status(_ id: String) -> PlannedStatus {
        isCoach(id) ? (coachesOut.contains(String(id.dropFirst(6))) ? .out : .coming) : now[key(id)] ?? .coming
    }
    private func pick(_ id: String, _ s: PlannedStatus) {
        withAnimation(.snappy) {
            if isCoach(id) {
                let c = String(id.dropFirst(6))
                if s == .out { coachesOut.insert(c) } else { coachesOut.remove(c) }
            } else { now[key(id)] = s == .coming ? nil : s }
        }
    }
    private func row(_ id: String, _ title: String, _ detail: String?) -> some View {
        StatusRow(id: id, title: title, detail: detail, status: status(id), options: options(id), tray: $tray) { pick(id, $0) }
            .disabled(!loaded)
    }

    var body: some View {
        let roster = store.players(of: practice.teamId)
        List {
            ROPSection {
                if roster.isEmpty { Text("No players on this team.").foregroundStyle(ROP.textMuted) }
                ForEach(roster) { p in row(p.id, p.name, p.jerseyNumber?.nilIfBlank.map { "#\($0)" }) }
            } header: {
                VStack(alignment: .leading, spacing: 6) {
                    if let date = practice.date {
                        let tz = store.team(practice.teamId)?.timeZone ?? .current
                        Text("\(PracticeFormat.day(date, in: tz)) · \(PracticeFormat.time(date, in: tz))").font(.condensed(19, .bold)).foregroundStyle(ROP.ink)
                    }
                    Text(dialHint).font(.barlow(14)).foregroundStyle(ROP.textMuted)
                    SectionLabel("Players").padding(.top, 4)
                }
            } footer: { Text("Anyone out or arriving late starts unchecked when practice begins. Mark them here when they show up.") }
            if coachesWere != nil {
                ROPSection("Coaches") {
                    ForEach(store.coaches(of: practice.teamId)) { c in row("coach:" + c.id, c.name.nilIfBlank ?? "Coach", c.role == "head_coach" ? "Head coach" : nil) }
                }
            }
            if let error { ROPSection { Text(error).foregroundStyle(ROP.danger) } }
        }
        .ropForm()
        .scrollDisabled(tray != nil)
        .overlay { StatusTrayView(tray: $tray, current: status, options: options, pick: pick) }
        .navigationTitle("Who's out?")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(saving ? "Saving…" : "Save") { save() }.disabled(saving || !loaded)
            }
        }
        .interactiveDismissDisabled(tray != nil || now != was || coachesOut != (coachesWere ?? []))
        .task {
            async let players = store.plannedStatuses(practiceIds: [practice.id])
            async let coaches = store.coachAbsences(practiceId: practice.id)
            let found = await players
            was = found.known; now = found.known; canPart = found.canPart
            coachesWere = await coaches
            coachesOut = coachesWere ?? []
            loaded = true
        }
    }

    private func save() {
        saving = true; error = nil
        Task {
            do {
                try await store.setPlanned(now, was: was, canPart: canPart)
                if let coachesWere { try await store.setCoachAbsences(coachesOut, was: coachesWere, practiceId: practice.id) }
                onSaved()
            } catch { self.error = "Couldn't save. Please try again." }
            saving = false
        }
    }
}

/// How one player is expected at each upcoming practice.
private struct PracticesForPlayer: View {
    @ObservedObject var store: AppStore
    let player: Player
    let onSaved: () -> Void
    @State private var was: [PlannedAbsence: PlannedStatus] = [:]
    @State private var now: [PlannedAbsence: PlannedStatus] = [:]
    @State private var canPart = true
    @State private var tray: StatusTray?
    @State private var loaded = false
    @State private var saving = false
    @State private var error: String?

    private func key(_ practiceId: String) -> PlannedAbsence { PlannedAbsence(practiceId: practiceId, playerId: player.id) }
    private func options(_ id: String) -> [PlannedStatus] { canPart ? PlannedStatus.allCases : [.coming, .out] }
    private func pick(_ id: String, _ s: PlannedStatus) { withAnimation(.snappy) { now[key(id)] = s == .coming ? nil : s } }

    var body: some View {
        let practices = store.absenceCandidates(teamId: player.teamId)
        let tz = store.team(player.teamId)?.timeZone ?? .current
        List {
            ROPSection {
                if practices.isEmpty { Text("No upcoming practices scheduled.").foregroundStyle(ROP.textMuted) }
                ForEach(practices) { p in
                    StatusRow(id: p.id, title: p.date.map { PracticeFormat.day($0, in: tz) } ?? PracticeFormat.title(p),
                              detail: p.date.map { PracticeFormat.time($0, in: tz) }, status: now[key(p.id)] ?? .coming,
                              options: options(p.id), tray: $tray) { pick(p.id, $0) }
                        .disabled(!loaded)
                }
            } header: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(player.name).font(.condensed(19, .bold)).foregroundStyle(ROP.ink)
                    if !practices.isEmpty { Text(dialHint).font(.barlow(14)).foregroundStyle(ROP.textMuted) }
                }
            }
            if let error { ROPSection { Text(error).foregroundStyle(ROP.danger) } }
        }
        .ropForm()
        .scrollDisabled(tray != nil)
        .overlay { StatusTrayView(tray: $tray, current: { now[key($0)] ?? .coming }, options: options, pick: pick) }
        .navigationTitle("Who's out?")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(saving ? "Saving…" : "Save") { save() }.disabled(saving || !loaded)
            }
        }
        .interactiveDismissDisabled(tray != nil || now != was)
        .task {
            let found = await store.plannedStatuses(practiceIds: practices.map(\.id))
            was = found.known.filter { $0.key.playerId == player.id }
            now = was; canPart = found.canPart || practices.isEmpty
            loaded = true
        }
    }

    private func save() {
        saving = true; error = nil
        Task {
            do { try await store.setPlanned(now, was: was, canPart: canPart); onSaved() }
            catch { self.error = "Couldn't save. Please try again." }
            saving = false
        }
    }
}
