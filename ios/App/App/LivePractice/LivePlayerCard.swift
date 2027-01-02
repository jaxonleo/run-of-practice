import SwiftUI

// What a player is working on, from their name in a live practice. The
// skills this drill is tagged with come first; everything else about them is
// one tap further, and their full page another. The drill's part is already on
// the phone (live_session_detail), so it shows without signal too.

/// The drill or station a player is at, in some activity of the plan.
struct DrillSpot { let id: String; let name: String?; let isStation: Bool }

struct PlayerCardTarget: Identifiable {
    let playerId: String
    let activityId: String?
    var id: String { playerId }
}

/// A skill category and, for the drill, which of its skills are tagged.
struct DrillSkill: Equatable { let categoryId: String; let category: String; let skills: [String] }

struct PlayerCardInfo: Decodable {
    struct Named: Decodable { let name: String? }
    struct Focus: Decodable { let categoryId: String; let note: String?; let skillCategories: Named? }
    let firstName: String?
    let lastName: String?
    let positions: [String]?
    let notes: String?
    let playerFocusAreas: [Focus]?
}

struct PlayerPracticeNote: Decodable, Identifiable {
    let id: String
    let text: String?
    let authorKind: String?
    let authorLabel: String?
    let createdBy: String?
    let createdAt: String?
}
private struct PlayerPracticeNotes: Decodable { let notes: [PlayerPracticeNote]? }

@MainActor
extension LiveStore {
    /// Where a player is: the drill itself, or their station in a block.
    /// Nil for someone with no station yet.
    func spot(of playerId: String, in activityId: String?) -> DrillSpot? {
        guard let act = activities.first(where: { $0.id == activityId }) else { return nil }
        guard act.isBlock else { return DrillSpot(id: act.id, name: act.name, isStation: false) }
        let isNow = act.id == current?.id
        guard let number = groups(for: act.id).first(where: { $0.playerIds.contains(playerId) })?.groupNumber,
              let i = act.liveStations.indices.first(where: { (isNow ? groupNumber(atStation: $0) : $0 + 1) == number }) else { return nil }
        return DrillSpot(id: act.liveStations[i].id, name: act.liveStations[i].name ?? "Station \(i + 1)", isStation: true)
    }

    /// What they're working on that this drill is about, in a line.
    func focusLine(_ playerId: String, in activityId: String?) -> String? {
        spot(of: playerId, in: activityId).flatMap { focus(for: $0.id)[playerId] }
    }

    /// The skills a drill or station is tagged with, by category. Nil when
    /// they can't be read (no signal, or another coach's private drill).
    func skills(of spot: DrillSpot) async -> [DrillSkill]? {
        struct Row: Decodable {
            struct Drill: Decodable { let drillTags: [Link]? }
            struct Link: Decodable { let skillTags: Tag? }
            struct Tag: Decodable { let name: String?; let categoryId: String; let skillCategories: PlayerCardInfo.Named? }
            let activityLibrary: Drill?
            let libraryActivityId: String?
        }
        let table = spot.isStation ? "stations" : "practice_activities"
        let rows: [Row]? = try? await api.select(table, ["id": "eq.\(spot.id)",
            "select": "library_activity_id,activity_library(drill_tags(skill_tags(name,category_id,skill_categories(name))))"])
        guard let row = rows?.first else { return nil }
        if row.libraryActivityId != nil, row.activityLibrary == nil { return nil }
        let tags = (row.activityLibrary?.drillTags ?? []).compactMap(\.skillTags)
        // A drill this coach can't read comes back without its tags.
        return Dictionary(grouping: tags, by: \.categoryId).map { id, tags in
            DrillSkill(categoryId: id, category: tags.first?.skillCategories?.name ?? "Skill", skills: tags.compactMap(\.name).sorted())
        }.sorted { $0.category < $1.category }
    }

    func cardInfo(_ playerId: String) async -> PlayerCardInfo? {
        let rows: [PlayerCardInfo]? = try? await api.select("players", ["id": "eq.\(playerId)",
            "select": "first_name,last_name,positions,notes,player_focus_areas(category_id,note,skill_categories(name))"])
        return rows?.first
    }

    func practiceNotes(about playerId: String) async -> [PlayerPracticeNote]? {
        let r: PlayerPracticeNotes? = try? await api.rpc("get_player_notes", ["p_player_id": playerId])
        return r.map { $0.notes ?? [] }
    }

    /// Who wrote a note, by name; a helper's as they signed it.
    func author(kind: String?, label: String?, by userId: String?) -> String {
        NoteAuthor.name(kind: kind, label: label, by: userId, staff: staff)
    }
}

enum NoteAuthor {
    static func name(kind: String?, label: String?, by userId: String?, staff: [StaffMember]) -> String {
        if kind == "anonymous" { return (label?.nilIfBlank ?? "A helper") + " (helper)" }
        return staff.first { $0.userId != nil && $0.userId?.lowercased() == userId?.lowercased() }?.name.nilIfBlank ?? "A coach"
    }
}

struct LivePlayerCard: View {
    @ObservedObject var store: LiveStore
    let target: PlayerCardTarget
    /// Picks the player up to move them, where that makes sense.
    var onMove: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var info: PlayerCardInfo?
    @State private var skills: [DrillSkill]?
    @State private var notes: [PlayerPracticeNote]?
    @State private var loaded = false
    @State private var showsMore = false
    @State private var writing = false

    private var id: String { target.playerId }
    // As it was when the card opened, so it stays put if the practice moves on.
    @State private var spot: DrillSpot?
    @State private var line: String?
    private var areas: [PlayerCardInfo.Focus] {
        (info?.playerFocusAreas ?? []).filter { $0.note?.nilIfBlank != nil }.sorted { ($0.skillCategories?.name ?? "") < ($1.skillCategories?.name ?? "") }
    }
    private var drillCategories: Set<String> { Set((skills ?? []).map(\.categoryId)) }
    /// Without the skills (a drill this coach can't read), the drill's notes are known by their words.
    private var others: [PlayerCardInfo.Focus] {
        let shown = skills == nil ? Set((line ?? "").components(separatedBy: " · ")) : []
        return areas.filter { !drillCategories.contains($0.categoryId) && !shown.contains($0.note ?? "") }
    }
    /// With no skills on the drill there is nothing to put first, so it all shows.
    private var open: Bool { showsMore || (loaded && skills?.isEmpty != false && line == nil) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    actions
                    drill
                    if !loaded { ProgressView().tint(Palette.accent).frame(maxWidth: .infinity) }
                    else if info == nil { Text("The rest of their card needs a signal.").font(.system(size: 15)).foregroundColor(Palette.muted) }
                    else if open { more } else { moreButton }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Palette.background)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            guard spot == nil else { return }
            spot = store.spot(of: id, in: target.activityId)
            line = store.focusLine(id, in: target.activityId)
        }
        .task { await load() }
        .sheet(isPresented: $writing, onDismiss: { Task { notes = await store.practiceNotes(about: id) ?? notes } }) {
            NoteSheet(store: store, station: spot.flatMap { $0.isStation && target.activityId == store.current?.id ? $0.id : nil }, about: id)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if let n = store.detail?.players[id]?.jerseyNumber?.nilIfBlank {
                Text("#\(n)").font(.system(size: 22, weight: .heavy).monospacedDigit()).foregroundColor(Palette.accent)
            }
            VStack(alignment: .leading, spacing: 2) {
                let full = [info?.firstName, info?.lastName].compactMap { $0?.nilIfBlank }.joined(separator: " ")
                Text(full.nilIfBlank ?? store.playerName(id)).font(.system(size: 28, weight: .black)).foregroundColor(.white)
                if let p = info?.positions, !p.isEmpty { Text(p.joined(separator: ", ")).font(.system(size: 15, weight: .medium)).foregroundColor(Palette.muted) }
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 10) {
            if let onMove {
                Button { dismiss(); onMove() } label: { Label("Move", systemImage: "arrow.left.arrow.right").frame(maxWidth: .infinity).frame(height: 34) }
            }
            Button { writing = true } label: { Label("Add note", systemImage: "square.and.pencil").frame(maxWidth: .infinity).frame(height: 34) }
        }
        .font(.system(size: 16, weight: .semibold)).buttonStyle(.bordered).tint(.white)
    }

    // MARK: This drill

    @ViewBuilder private var drill: some View {
        if let spot {
            VStack(alignment: .leading, spacing: 8) {
                LiveLabel("Working on in \(spot.name ?? "this drill")")
                if let skills, !skills.isEmpty, info != nil {
                    ForEach(skills, id: \.categoryId) { s in
                        let note = areas.first { $0.categoryId == s.categoryId }?.note?.nilIfBlank
                        focusCard(s.category, note ?? "Nothing written yet.", detail: s.skills.joined(separator: ", "), strong: note != nil)
                    }
                } else if let line {
                    focusCard(nil, line, strong: true)
                } else if loaded, skills?.isEmpty == true {
                    Text("This drill has no skill tags, so here's everything.").font(.system(size: 15)).foregroundColor(Palette.muted)
                } else if loaded {
                    Text("Nothing written for this drill's skills.").font(.system(size: 15)).foregroundColor(Palette.muted)
                }
            }
        }
    }

    private func focusCard(_ title: String?, _ note: String, detail: String = "", strong: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title {
                (Text(title).foregroundColor(Palette.accent) + Text(detail.isEmpty ? "" : "  \(detail)").foregroundColor(Palette.muted))
                    .font(.system(size: 14, weight: .bold))
            }
            Text(note).font(.system(size: strong ? 20 : 16, weight: strong ? .semibold : .regular)).foregroundColor(strong ? .white : Palette.muted)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(strong ? Palette.accent.opacity(0.6) : .clear, lineWidth: 1.5))
        .accessibilityElement(children: .combine)
    }

    // MARK: Everything else

    private var moreButton: some View {
        Button { withAnimation { showsMore = true } } label: {
            let parts = [others.isEmpty ? nil : "\(others.count) more skill\(others.count == 1 ? "" : "s")",
                         notes.flatMap { $0.isEmpty ? nil : "\($0.count) note\($0.count == 1 ? "" : "s")" }].compactMap { $0 }
            HStack {
                Text(parts.isEmpty ? "Show more" : "Show more: " + parts.joined(separator: ", "))
                Spacer()
                Image(systemName: "chevron.down")
            }
            .font(.system(size: 16, weight: .bold)).foregroundColor(Palette.accent).frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var more: some View {
        VStack(alignment: .leading, spacing: 8) {
            LiveLabel(drillCategories.isEmpty && line == nil ? "Player focus" : "Also working on")
            if others.isEmpty { Text("Nothing else written yet.").font(.system(size: 15)).foregroundColor(Palette.muted) }
            ForEach(others, id: \.categoryId) { a in
                plain(a.skillCategories?.name ?? "Skill", a.note ?? "")
            }
        }
        if let general = info?.notes?.nilIfBlank {
            VStack(alignment: .leading, spacing: 8) { LiveLabel("General notes"); plain(nil, general) }
        }
        if let notes, !notes.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                LiveLabel("Practice notes")
                ForEach(notes.prefix(10)) { n in
                    let day = Timestamp.parse(n.createdAt).map { $0.formatted(.dateTime.month(.abbreviated).day()) }
                    plain([store.author(kind: n.authorKind, label: n.authorLabel, by: n.createdBy), day].compactMap { $0 }.joined(separator: "  ·  "), n.text ?? "")
                }
            }
        }
        if let app = store.appStore, let teamId = store.detail?.teamId, let player = app.data.players.first(where: { $0.id == id }) {
            NavigationLink { PlayerProfileView(store: app, teamId: teamId, player: player) } label: {
                HStack { Text("Full player page"); Spacer(); Image(systemName: "chevron.right") }
                    .font(.system(size: 16, weight: .bold)).foregroundColor(Palette.accent).frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func plain(_ title: String?, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let title { Text(title).font(.system(size: 13, weight: .bold)).foregroundColor(Palette.muted) }
            Text(text).font(.system(size: 16)).foregroundColor(.white)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }

    private func load() async {
        async let i = store.cardInfo(id)
        async let n = store.practiceNotes(about: id)
        if let spot = store.spot(of: id, in: target.activityId) { skills = await store.skills(of: spot) }
        info = await i
        notes = await n
        loaded = true
    }
}
