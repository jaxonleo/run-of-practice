import SwiftUI

// Player Out: the website's AbsencePicker. A coach records who told them in
// advance they'll miss a practice (planned_absences). Two ways in: from a
// practice ("Who's out?", tick players) or from a player (Home's Player Out
// or the player's profile: tick the upcoming practices they'll miss).
// start_or_join_live_session leaves these players out of the default
// present list, so Practice Setup picks it up with no extra work here.

struct PlannedAbsence: Decodable, Hashable {
    let practiceId: String
    let playerId: String
}

extension AppStore {
    func plannedAbsences(practiceIds: [String]) async -> [PlannedAbsence] {
        guard !practiceIds.isEmpty, let api = try? await api() else { return [] }
        return (try? await api.select("planned_absences", [
            "select": "practice_id,player_id", "practice_id": "in.(\(practiceIds.joined(separator: ",")))"])) ?? []
    }

    /// Makes the saved absences among `candidates` exactly `selected`: adds
    /// the new ones, removes the ones no longer ticked. The table has no
    /// update grant, so it's insert and delete only (like the website).
    func setAbsences(_ selected: Set<PlannedAbsence>, among candidates: [PlannedAbsence], existing: Set<PlannedAbsence>) async throws {
        let api = try await api()
        let candidateSet = Set(candidates)
        let toAdd = selected.subtracting(existing)
        let toRemove = existing.intersection(candidateSet).subtracting(selected)
        for a in toRemove {
            try await api.delete("planned_absences", filter: ["practice_id": "eq.\(a.practiceId)", "player_id": "eq.\(a.playerId)"])
        }
        if !toAdd.isEmpty {
            try await api.insertRows("planned_absences", toAdd.map {
                ["practice_id": $0.practiceId, "player_id": $0.playerId, "noted_by": userId]
            })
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

/// Tick the players who'll miss one practice.
private struct PlayersForPractice: View {
    @ObservedObject var store: AppStore
    let practice: Practice
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var existing: Set<PlannedAbsence> = []
    @State private var selected: Set<String> = []
    /// Nil when coach absences can't be kept.
    @State private var coachesWere: Set<String>?
    @State private var coachesOut: Set<String> = []
    @State private var loaded = false
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        let roster = store.players(of: practice.teamId)
        List {
            if let date = practice.date {
                let tz = store.team(practice.teamId)?.timeZone ?? .current
                ROPSection { Text("\(PracticeFormat.day(date, in: tz)) · \(PracticeFormat.time(date, in: tz))").foregroundStyle(ROP.textMuted) }
            }
            ROPSection {
                if roster.isEmpty { Text("No players on this team.").foregroundStyle(ROP.textMuted) }
                ForEach(roster) { p in
                    CheckRow(title: p.name, detail: p.jerseyNumber.map { "#\($0)" }, on: selected.contains(p.id)) {
                        if selected.contains(p.id) { selected.remove(p.id) } else { selected.insert(p.id) }
                    }
                }
            } header: { SectionLabel("Players") } footer: { Text("Players marked out start as absent when the practice begins.") }
            if coachesWere != nil {
                ROPSection("Coaches") {
                    ForEach(store.coaches(of: practice.teamId)) { c in
                        CheckRow(title: c.name.nilIfBlank ?? "Coach", detail: c.role == "head_coach" ? "Head coach" : nil, on: coachesOut.contains(c.id)) {
                            if coachesOut.contains(c.id) { coachesOut.remove(c.id) } else { coachesOut.insert(c.id) }
                        }
                    }
                }
            }
            if let error { ROPSection { Text(error).foregroundStyle(ROP.danger) } }
        }
        .ropForm()
        .navigationTitle("Who's out?")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(saving ? "Saving…" : "Save") { save(roster) }.disabled(saving || !loaded)
            }
        }
        .task {
            existing = Set(await store.plannedAbsences(practiceIds: [practice.id]))
            selected = Set(existing.map(\.playerId))
            coachesWere = await store.knownAbsences(practiceId: practice.id).coaches
            coachesOut = coachesWere ?? []
            loaded = true
        }
    }

    private func save(_ roster: [Player]) {
        saving = true; error = nil
        Task {
            do {
                try await store.setAbsences(Set(selected.map { PlannedAbsence(practiceId: practice.id, playerId: $0) }),
                                            among: roster.map { PlannedAbsence(practiceId: practice.id, playerId: $0.id) },
                                            existing: existing)
                if let coachesWere { try await store.setCoachAbsences(coachesOut, was: coachesWere, practiceId: practice.id) }
                onSaved()
            } catch { self.error = "Couldn't save. Please try again." }
            saving = false
        }
    }
}

/// Tick the upcoming practices one player will miss.
private struct PracticesForPlayer: View {
    @ObservedObject var store: AppStore
    let player: Player
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var existing: Set<PlannedAbsence> = []
    @State private var selected: Set<String> = []
    @State private var loaded = false
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        let practices = store.absenceCandidates(teamId: player.teamId)
        let tz = store.team(player.teamId)?.timeZone ?? .current
        List {
            ROPSection {
                if practices.isEmpty { Text("No upcoming practices scheduled.").foregroundStyle(ROP.textMuted) }
                ForEach(practices) { p in
                    CheckRow(title: p.date.map { PracticeFormat.day($0, in: tz) } ?? PracticeFormat.title(p),
                             detail: p.date.map { PracticeFormat.time($0, in: tz) }, on: selected.contains(p.id)) {
                        if selected.contains(p.id) { selected.remove(p.id) } else { selected.insert(p.id) }
                    }
                }
            } header: { SectionLabel(player.name) }
            if let error { ROPSection { Text(error).foregroundStyle(ROP.danger) } }
        }
        .ropForm()
        .navigationTitle("Mark out for…")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(saving ? "Saving…" : "Save") { save(practices) }.disabled(saving || !loaded)
            }
        }
        .task {
            let rows = await store.plannedAbsences(practiceIds: practices.map(\.id))
            existing = Set(rows.filter { $0.playerId == player.id })
            selected = Set(existing.map(\.practiceId))
            loaded = true
        }
    }

    private func save(_ practices: [Practice]) {
        saving = true; error = nil
        Task {
            do {
                try await store.setAbsences(Set(selected.map { PlannedAbsence(practiceId: $0, playerId: player.id) }),
                                            among: practices.map { PlannedAbsence(practiceId: $0.id, playerId: player.id) },
                                            existing: existing)
                onSaved()
            } catch { self.error = "Couldn't save. Please try again." }
            saving = false
        }
    }
}

private struct CheckRow: View {
    let title: String
    let detail: String?
    let on: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).foregroundStyle(ROP.ink)
                    if let detail { Text(detail).font(.footnote).foregroundStyle(ROP.textMuted) }
                }
                Spacer()
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundStyle(on ? ROP.danger : ROP.textDim)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityValue(on ? "Out" : "")
    }
}
