import SwiftUI

// Player profile: the website's PlayerProfile for one player on one team.
// Basics, positions and handedness, general notes, Player Focus (one note per
// skill category for the team's sport), upcoming practices they're marked out
// for, and notes coaches took about them in practice. The head coach edits
// the player (PlayerEditor) and focus notes; anyone on staff can mark them out.

private struct FocusArea: Decodable {
    let id: String
    let categoryId: String
    let note: String?
}

/// One version of a focus note. A nil note means it was cleared.
private struct FocusEntry: Decodable, Identifiable {
    let id: String
    let categoryId: String
    let note: String?
    let changedBy: String?
    let changedAt: String?
}

private struct PlayerNotesResult: Decodable {
    struct Note: Decodable, Identifiable {
        let id: String
        let text: String?
        let authorKind: String?
        let authorLabel: String?
        let createdBy: String?
        let createdAt: String?
    }
    let notes: [Note]?
    let hiddenCount: Int?
}

struct PlayerProfileView: View {
    @ObservedObject var store: AppStore
    let teamId: String
    private let initial: Player
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var editing = false
    @State private var markingOut: AbsenceMode?
    @State private var focus: [String: FocusArea] = [:]
    @State private var drafts: [String: String] = [:]
    /// Nil until loaded, or where the server doesn't keep it yet.
    @State private var history: [FocusEntry]?
    @State private var showingHistory: SkillCategory?
    /// What's on its way to the server, so leaving mid-save doesn't send it twice.
    @State private var sending: Set<String> = []
    @State private var savingCategory: String?
    @State private var savedCategory: String?
    @State private var notes: [PlayerNotesResult.Note] = []
    @State private var hiddenNotes = 0
    @State private var outFor: [(practice: Practice, status: PlannedStatus)] = []
    /// nil until loaded, or when this coach can't see development history.
    @State private var benchmarkCards: [PlayerBenchmarkReport.Card]?
    @State private var deleteNote: PlayerNotesResult.Note?
    @State private var error: String?
    @FocusState private var focusedCategory: String?

    init(store: AppStore, teamId: String, player: Player) {
        self.store = store
        self.teamId = teamId
        self.initial = player
    }

    private var player: Player { store.data.players.first { $0.id == initial.id } ?? initial }
    private var team: Team? { store.team(teamId) }
    private var canManage: Bool { store.canManage(teamId: teamId) }
    private var categories: [SkillCategory] {
        let sport = (team?.sport ?? "").lowercased()
        return store.data.library.categories.filter { ($0.sport ?? "").lowercased() == sport }
            .sorted { ($0.sortOrder ?? 0) < ($1.sortOrder ?? 0) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header
                Button("Out, late or leaving early") { markingOut = .forPlayer(player) }
                    .buttonStyle(.ropOutline)
                if !outFor.isEmpty { outCard }
                generalNotes
                SectionLabel("Player Focus").padding(.top, 6)
                focusCard
                if let benchmarkCards {
                    SectionLabel("Benchmarks").padding(.top, 6)
                    PlayerBenchmarksSection(cards: benchmarkCards)
                }
                if !notes.isEmpty || hiddenNotes > 0 {
                    SectionLabel("Practice Notes").padding(.top, 6)
                    notesCard
                }
            }
            .padding(16)
            .readableWidth()
        }
        .background(ROP.canvas)
        .ropInlineTitle(player.firstName ?? "Player")
        .toolbar {
            if canManage {
                ToolbarItem(placement: .primaryAction) { Button("Edit") { editing = true } }
            }
        }
        .sheet(isPresented: $editing) { if let team { PlayerEditor(store: store, team: team, player: player) } }
        .sheet(item: $markingOut) { AbsencePicker(store: store, mode: $0) { Task { await loadOut() } } }
        .ropConfirm("Delete this note?", isPresented: Binding(get: { deleteNote != nil }, set: { if !$0 { deleteNote = nil } }),
                            presenting: deleteNote) { n in
            Button("Delete", role: .destructive) { archive(n) }
        }
        .alert("Couldn't save", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
        .task { await load() }
        .refreshable { await store.refresh(); await load() }
        // Removed from the roster in the editor: nothing left to show.
        .onChange(of: store.data.players.contains { $0.id == initial.id }) { _, still in if !still { dismiss() } }
        .onChange(of: focusedCategory) { old, _ in if let old { commit(old) } }
        // Going back, or out of the app, with the cursor still in a note keeps it.
        .onDisappear { commitAll() }
        .onChange(of: scenePhase) { _, p in if p != .active { commitAll() } }
        .sheet(item: $showingHistory) { focusHistory($0) }
    }

    private func commitAll() { for id in Array(drafts.keys) { commit(id) } }

    private func focusHistory(_ c: SkillCategory) -> some View {
        NavigationStack {
            List {
                let entries = (history ?? []).filter { $0.categoryId == c.id }
                ForEach(entries) { e in
                    ROPSection {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(Timestamp.parse(e.changedAt).map { $0.formatted(.dateTime.month(.abbreviated).day().year()) } ?? "")
                                    .font(.barlow(14, .bold)).foregroundStyle(ROP.field)
                                if e.id == entries.first?.id { Text("Now").font(.barlow(12, .bold)).foregroundStyle(ROP.textMuted) }
                                Spacer()
                                Text(coachName(e.changedBy)).font(.barlow(13)).foregroundStyle(ROP.textMuted)
                            }
                            Text(e.note ?? "Cleared").font(.barlow(16)).foregroundStyle(e.note == nil ? ROP.textMuted : ROP.ink)
                        }
                    }
                }
            }
            .ropForm()
            .ropInlineTitle("\(c.name) history")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingHistory = nil } } }
        }
        .tint(ROP.field)
    }

    private func coachName(_ id: String?) -> String {
        guard let id else { return "" }
        return store.staff(of: teamId).first { $0.userId?.lowercased() == id.lowercased() }?.name.nilIfBlank ?? "A coach"
    }

    // MARK: Sections

    private var header: some View {
        Card(padding: 16) {
            HStack(alignment: .top, spacing: 12) {
                Text(player.jerseyNumber.flatMap { $0.isEmpty ? nil : "#\($0)" } ?? "–")
                    .font(.mono(20, .medium)).foregroundStyle(team.flatMap { Color(hexString: $0.colorPrimary) } ?? ROP.field)
                    .frame(minWidth: 44, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    Text(player.name).font(.condensed(26, .black)).foregroundStyle(ROP.ink)
                    Text(team?.name ?? "").font(.barlow(15)).foregroundStyle(ROP.textMuted)
                }
            }
            let positions = player.positions ?? []
            if positions.isEmpty {
                Text("No positions set").font(.barlow(14)).foregroundStyle(ROP.textDim)
            } else {
                HStack(spacing: 6) {
                    ForEach(positions, id: \.self) { pos in
                        Text(pos).font(.barlow(13, .bold)).foregroundStyle(ROP.field)
                            .padding(.horizontal, 9).padding(.vertical, 3)
                            .background(ROP.fieldTint, in: Capsule())
                    }
                }
            }
            let hands = RosterRules.handFields(team?.sport).compactMap { f -> (String, String)? in
                let v = f.key == "bats" ? player.bats : player.throwHand
                guard let v, !v.isEmpty else { return nil }
                return (f.label, RosterRules.handLabel(v))
            }
            if !hands.isEmpty {
                HStack(spacing: 22) {
                    ForEach(hands, id: \.0) { label, value in
                        VStack(alignment: .leading, spacing: 1) {
                            SectionLabel(label)
                            Text(value).font(.barlow(15, .bold)).foregroundStyle(ROP.ink)
                        }
                    }
                }
            }
        }
    }

    private var outCard: some View {
        let tz = team?.timeZone ?? .current
        return Card {
            SectionLabel("Upcoming practices", color: ROP.caution)
            ForEach(outFor, id: \.practice.id) { p in
                if let d = p.practice.date {
                    HStack {
                        Text("\(PracticeFormat.day(d, in: tz)) · \(PracticeFormat.time(d, in: tz))").font(.barlow(15)).foregroundStyle(ROP.ink)
                        Spacer()
                        Text(p.status.label).font(.barlow(14, .semibold)).foregroundStyle(p.status.color)
                    }
                }
            }
        }
    }

    private var generalNotes: some View {
        Card {
            SectionLabel("General Notes")
            if let n = player.notes, !n.isEmpty {
                Text(n).font(.barlow(15)).foregroundStyle(ROP.ink)
            } else {
                Text("No notes yet.").font(.barlow(14)).foregroundStyle(ROP.textDim)
            }
        }
    }

    @ViewBuilder private var focusCard: some View {
        if categories.isEmpty {
            Card { Text("No skill categories set up yet for \(team?.sport ?? "this sport").").font(.barlow(14)).foregroundStyle(ROP.textDim) }
        } else {
            Card {
                ForEach(categories) { c in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(c.name).font(.barlow(14, .bold)).foregroundStyle(ROP.inkSoft)
                            Spacer()
                            if savingCategory == c.id { Text("Saving…").font(.barlow(12)).foregroundStyle(ROP.textDim) }
                            if savedCategory == c.id { Text("Saved").font(.barlow(12, .bold)).foregroundStyle(ROP.field) }
                            if let n = history?.filter({ $0.categoryId == c.id }).count, n > 0 {
                                Button { focusedCategory = nil; showingHistory = c } label: {
                                    Label("History (\(n))", systemImage: "clock.arrow.circlepath").font(.barlow(13, .semibold)).foregroundStyle(ROP.field)
                                        .frame(minHeight: 32).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(c.name) history, \(n) entr\(n == 1 ? "y" : "ies")")
                            }
                        }
                        if canManage {
                            TextField("What's this player working on…", text: Binding(
                                get: { drafts[c.id] ?? focus[c.id]?.note ?? "" },
                                set: { drafts[c.id] = $0; if savedCategory == c.id { savedCategory = nil } }), axis: .vertical)
                                .font(.barlow(15))
                                .focused($focusedCategory, equals: c.id)
                                .submitLabel(.done)
                                .onSubmit { focusedCategory = nil }
                                .padding(10)
                                .background(ROP.surfaceSoft, in: RoundedRectangle(cornerRadius: ROP.radiusMedium))
                                .disabled(savingCategory == c.id)
                        } else {
                            let note = focus[c.id]?.note ?? ""
                            Text(note.isEmpty ? "Nothing yet" : note).font(.barlow(15)).foregroundStyle(note.isEmpty ? ROP.textDim : ROP.ink)
                        }
                    }
                    .padding(.bottom, 4)
                }
            }
        }
    }

    private var notesCard: some View {
        Card {
            if notes.isEmpty { Text("No notes from recent practices.").font(.barlow(14)).foregroundStyle(ROP.textDim) }
            ForEach(notes) { n in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(author(n)).font(.barlow(12)).foregroundStyle(ROP.textDim)
                        Spacer()
                        if canManage {
                            Button("Delete", role: .destructive) { deleteNote = n }.font(.barlow(12, .semibold))
                        }
                    }
                    Text(n.text ?? "").font(.barlow(15)).foregroundStyle(ROP.ink)
                }
                .padding(.bottom, 6)
                Divider()
            }
            if hiddenNotes > 0 {
                Text("\(hiddenNotes) older note\(hiddenNotes == 1 ? "" : "s") about \(player.firstName ?? "this player") from earlier practices \(hiddenNotes == 1 ? "isn't" : "aren't") shown here.")
                    .font(.barlow(13)).foregroundStyle(ROP.textDim)
            }
        }
    }

    private func author(_ n: PlayerNotesResult.Note) -> String {
        let who: String
        if n.authorKind == "anonymous" {
            who = (n.authorLabel?.isEmpty == false ? n.authorLabel! : "A helper") + " · Helper"
        } else if let c = store.staff(of: teamId).first(where: { $0.userId?.lowercased() == n.createdBy?.lowercased() }) {
            who = c.name.isEmpty ? "A coach" : "\(c.name) · \(c.role == "head_coach" ? "Head Coach" : "Assistant Coach")"
        } else {
            who = "A coach"
        }
        let date = Timestamp.parse(n.createdAt).map { $0.formatted(.dateTime.month(.abbreviated).day()) }
        return [who, date].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: Data

    private func load() async {
        guard let api = try? await store.api() else { return }
        async let f: [FocusArea] = api.select("player_focus_areas", ["select": "id,category_id,note", "player_id": "eq.\(initial.id)"])
        async let n: PlayerNotesResult = api.rpc("get_player_notes", ["p_player_id": initial.id])
        async let b: PlayerBenchmarkReport = api.rpc("get_player_benchmark_report", ["p_team_id": teamId, "p_player_id": initial.id])
        if let rows = try? await f { focus = Dictionary(rows.map { ($0.categoryId, $0) }, uniquingKeysWith: { $1 }) }
        await loadHistory()
        if let r = try? await n { notes = r.notes ?? []; hiddenNotes = r.hiddenCount ?? 0 }
        // Not allowed to see development history: the section stays hidden, like the website.
        benchmarkCards = (try? await b)?.cards
        await loadOut()
    }

    private func loadHistory() async {
        guard let api = try? await store.api() else { return }
        history = try? await api.select("player_focus_history", [
            "select": "id,category_id,note,changed_by,changed_at", "player_id": "eq.\(initial.id)", "order": "changed_at.desc", "limit": "200"])
    }

    private func loadOut() async {
        let candidates = store.absenceCandidates(teamId: teamId)
        let known = await store.plannedStatuses(practiceIds: candidates.map(\.id)).known
        outFor = candidates.compactMap { p in known[PlannedAbsence(practiceId: p.id, playerId: initial.id)].map { (p, $0) } }
    }

    /// setPlayerCategoryNote: one row per (player, category); clearing deletes
    /// it. Runs on after the coach has left the screen, and tries a few times,
    /// since there is nowhere left to tell them it failed.
    private func commit(_ categoryId: String) {
        guard let draft = drafts[categoryId], !sending.contains(categoryId) else { return }
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != (focus[categoryId]?.note ?? "") else { drafts[categoryId] = nil; return }
        sending.insert(categoryId)
        savingCategory = categoryId
        Task {
            var failure: Error?
            for attempt in 0..<3 {
                if attempt > 0 { try? await Task.sleep(for: .seconds(2)) }
                do { try await write(trimmed, categoryId); failure = nil; break } catch { failure = error }
            }
            sending.remove(categoryId)
            savingCategory = nil
            if let failure {
                error = "That focus note didn't save. \(failure.localizedDescription)"
                return
            }
            // Typed on while it saved: that's kept, and saves next.
            if drafts[categoryId] != draft { commit(categoryId); return }
            drafts[categoryId] = nil
            savedCategory = categoryId
            await loadHistory()
            try? await Task.sleep(for: .seconds(2.2))
            if savedCategory == categoryId { savedCategory = nil }
        }
    }

    private func write(_ note: String, _ categoryId: String) async throws {
        let api = try await store.api()
        let existing = focus[categoryId]
        if note.isEmpty {
            if let existing { try await api.delete("player_focus_areas", filter: ["id": "eq.\(existing.id)"]) }
        } else if let existing {
            try await api.patch("player_focus_areas", filter: ["id": "eq.\(existing.id)"], values: ["note": note])
        } else {
            try await api.insertRows("player_focus_areas", [[
                "player_id": initial.id, "category_id": categoryId, "note": note, "created_by": store.userId,
            ]])
        }
        let rows: [FocusArea] = try await api.select("player_focus_areas", ["select": "id,category_id,note", "player_id": "eq.\(initial.id)"])
        focus = Dictionary(rows.map { ($0.categoryId, $0) }, uniquingKeysWith: { $1 })
    }

    private func archive(_ n: PlayerNotesResult.Note) {
        Task {
            do {
                try await store.api().patch("notes", filter: ["id": "eq.\(n.id)"], values: ["archived_at": ISO8601DateFormatter().string(from: .now)])
                notes.removeAll { $0.id == n.id }
            } catch { self.error = "Couldn't delete the note. \(error.localizedDescription)" }
        }
    }
}
