import SwiftUI

// Teams: my teams, then a team's roster and coaches. The head coach adds,
// edits and removes players, invites and manages coaches (TeamEditing.swift).
struct TeamsView: View {
    @ObservedObject var store: AppStore
    @State private var creating = false

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                OfflineBanner(store: store)
                if store.data.loadedAt != nil && store.data.teams.isEmpty {
                    Card {
                        EmptyState(icon: "person.3", title: "No teams yet",
                                   message: "Create your own team, or when a head coach adds you to theirs, it shows up here.")
                        Button("New team") { creating = true }.buttonStyle(.ropPrimary)
                    }
                }
                ForEach(store.data.teams) { team in
                    NavigationLink(value: team) {
                        HStack(spacing: 12) {
                            TeamBadge(team: team, size: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(team.name).font(.condensed(20, .bold)).foregroundStyle(ROP.ink)
                                Text(summary(team)).font(.barlow(14)).foregroundStyle(ROP.textMuted)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(ROP.textDim)
                        }
                        .padding(12)
                        .background(ROP.surface, in: RoundedRectangle(cornerRadius: ROP.radiusLarge))
                        .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).stroke(ROP.border, lineWidth: 1))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
        }
        .background(ROP.canvas)
        .navigationTitle("Teams")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { creating = true } label: { Label("New team", systemImage: "plus") }
            }
        }
        .sheet(isPresented: $creating) { TeamEditor(store: store, team: nil) }
        .navigationDestination(for: Team.self) { TeamDetailView(store: store, team: $0) }
        .refreshable { await store.refresh() }
    }

    private func summary(_ team: Team) -> String {
        let players = store.players(of: team.id).count
        return [team.sport?.capitalized, "\(players) \(players == 1 ? "player" : "players")"].compactMap { $0 }.joined(separator: " · ")
    }
}

struct TeamDetailView: View {
    @ObservedObject var store: AppStore
    private let initial: Team
    /// The live copy, so a rename or color change shows right away.
    private var team: Team { store.team(initial.id) ?? initial }
    @Environment(\.dismiss) private var dismiss
    @State private var editingTeam = false
    @State private var section = 0
    @State private var sort: RosterSort = .firstName
    @State private var invites: [TeamInvite] = []
    @State private var editingPlayer: PlayerSheet?
    @State private var coachEditor: CoachEditorMode?
    @State private var permissionsFor: StaffKey?
    @State private var removeCoach: StaffMember?
    @State private var actionError: String?

    init(store: AppStore, team: Team) {
        self.store = store
        self.initial = team
    }

    private var canManage: Bool { store.canManage(teamId: team.id) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                OfflineBanner(store: store)
                HStack(spacing: 12) {
                    TeamBadge(team: team, size: 52)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(team.name).font(.condensed(28, .black)).foregroundStyle(ROP.ink)
                        if let sport = team.sport { Text(sport.capitalized).font(.barlow(15)).foregroundStyle(ROP.textMuted) }
                    }
                }
                NavigationLink { GoalsView(store: store, team: team) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "target").font(.title3.weight(.semibold)).foregroundStyle(ROP.field)
                                .frame(width: 36, height: 36).background(ROP.fieldTint, in: RoundedRectangle(cornerRadius: ROP.radiusMedium))
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Goals & Insights").font(.condensed(19, .bold)).foregroundStyle(ROP.ink)
                                Text("Targets, trends and practice history").font(.barlow(13)).foregroundStyle(ROP.textMuted)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(ROP.textDim)
                        }
                        .padding(12)
                        .background(ROP.surface, in: RoundedRectangle(cornerRadius: ROP.radiusLarge))
                        .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).stroke(ROP.border, lineWidth: 1))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                Picker("Section", selection: $section) {
                    Text("Roster").tag(0)
                    Text("Coaches").tag(1)
                }
                .pickerStyle(.segmented)
                if section == 0 { roster } else { coaches }
            }
            .padding(16)
        }
        .background(ROP.canvas)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if canManage {
                ToolbarItem(placement: .primaryAction) {
                    Button { editingTeam = true } label: { Label("Edit team", systemImage: "pencil") }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        if section == 0 { editingPlayer = PlayerSheet(player: nil) } else { coachEditor = .add(teamId: team.id) }
                    } label: { Label(section == 0 ? "Add player" : "Invite coach", systemImage: "plus") }
                }
            }
        }
        .sheet(isPresented: $editingTeam) { TeamEditor(store: store, team: team) { dismiss() } }
        .sheet(item: $editingPlayer) { PlayerEditor(store: store, team: team, player: $0.player) }
        .sheet(item: $coachEditor) { CoachEditor(store: store, mode: $0) { Task { await reloadInvites() } } }
        .sheet(item: $permissionsFor) { PermissionsSheet(store: store, team: team, staffId: $0.id) }
        .confirmationDialog("Remove \(removeCoach?.name ?? "coach")?", isPresented: Binding(get: { removeCoach != nil }, set: { if !$0 { removeCoach = nil } }),
                            titleVisibility: .visible, presenting: removeCoach) { c in
            Button("Remove", role: .destructive) { run { try await store.archiveStaff(c.id) } }
        } message: { c in Text("This removes \(c.name.isEmpty ? "this coach" : c.name) from \(team.name).") }
        .alert("Couldn't do that", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(actionError ?? "") }
        .task { await reloadInvites() }
        .refreshable { await store.refresh(); await reloadInvites() }
    }

    private func reloadInvites() async {
        guard canManage else { invites = []; return }
        invites = await store.loadInvites(teamId: team.id)
    }

    private func run(_ action: @escaping () async throws -> Void) {
        Task {
            do { try await action() } catch { actionError = rosterErrorMessage(error) }
            await reloadInvites()
        }
    }

    // MARK: Roster

    private var roster: some View {
        let players = store.players(of: team.id)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionLabel("\(players.count) \(players.count == 1 ? "player" : "players")")
                Spacer()
                if players.count > 1 {
                    Menu {
                        Picker("Sort", selection: $sort) {
                            ForEach(RosterSort.allCases) { Text($0.label).tag($0) }
                        }
                    } label: {
                        Label(sort.label, systemImage: "arrow.up.arrow.down").font(.barlow(14, .semibold)).foregroundStyle(ROP.field)
                    }
                }
            }
            if players.isEmpty {
                Card { EmptyState(icon: "person", title: "No players yet", message: canManage ? "Tap + to add your first player." : nil) }
            } else if sort == .position {
                ForEach(positionGroups(players), id: \.title) { group in
                    SectionLabel("\(group.title) (\(group.players.count))", color: group.title == "No position" ? ROP.textDim : ROP.fieldAccent)
                        .padding(.top, 4)
                    playerList(group.players)
                }
            } else {
                playerList(sorted(players))
            }
        }
    }

    private func playerList(_ players: [Player]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(players.enumerated()), id: \.element.id) { i, p in
                // Every coach can open a player's profile; the head coach edits from there.
                NavigationLink { PlayerProfileView(store: store, teamId: team.id, player: p) } label: { playerRow(p) }
                    .buttonStyle(.plain)
                if i < players.count - 1 { Divider().overlay(ROP.border).padding(.leading, 14) }
            }
        }
        .background(ROP.surface, in: RoundedRectangle(cornerRadius: ROP.radiusLarge))
        .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).stroke(ROP.border, lineWidth: 1))
    }

    private func playerRow(_ p: Player) -> some View {
        HStack(spacing: 12) {
            Text(p.jerseyNumber.flatMap { $0.isEmpty ? nil : "#\($0)" } ?? "–")
                .font(.mono(15, .medium)).foregroundStyle(ROP.field)
                .frame(width: 40, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(p.name).font(.barlow(17, .medium)).foregroundStyle(ROP.ink)
                if let notes = p.notes, !notes.isEmpty {
                    Text(notes).font(.barlow(13)).foregroundStyle(ROP.textMuted).lineLimit(1)
                }
            }
            Spacer()
            if let pos = p.positions, !pos.isEmpty {
                Text(pos.joined(separator: "/")).font(.barlow(14)).foregroundStyle(ROP.textMuted).lineLimit(1)
            }
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(ROP.textDim)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    private func sorted(_ players: [Player]) -> [Player] {
        players.sorted { a, b in
            switch sort {
            case .firstName: return (a.firstName ?? "").localizedCaseInsensitiveCompare(b.firstName ?? "") == .orderedAscending
            case .lastName: return (a.lastName ?? "").localizedCaseInsensitiveCompare(b.lastName ?? "") == .orderedAscending
            case .jersey: return (Int(a.jerseyNumber ?? "") ?? Int.max) < (Int(b.jerseyNumber ?? "") ?? Int.max)
            case .position: return false
            }
        }
    }

    /// Same as the website's Group: By Position: the sport's own position
    /// order, a player under each of their positions, then "No position".
    private func positionGroups(_ players: [Player]) -> [(title: String, players: [Player])] {
        let byFirst: (Player, Player) -> Bool = { ($0.firstName ?? "").localizedCaseInsensitiveCompare($1.firstName ?? "") == .orderedAscending }
        let order = RosterRules.positions(team.sport)
        let used = Set(players.flatMap { $0.positions ?? [] })
        let heads = order.filter(used.contains) + used.subtracting(order).sorted()
        var out = heads.map { pos in (title: pos, players: players.filter { ($0.positions ?? []).contains(pos) }.sorted(by: byFirst)) }
        let none = players.filter { ($0.positions ?? []).isEmpty }.sorted(by: byFirst)
        if !none.isEmpty { out.append((title: "No position", players: none)) }
        return out
    }

    // MARK: Coaches

    private var coaches: some View {
        // Head coach first, then everyone else in the server's order.
        let staff = store.staff(of: team.id).enumerated()
            .sorted { ($0.element.role == "head_coach" ? 0 : 1, $0.offset) < ($1.element.role == "head_coach" ? 0 : 1, $1.offset) }
            .map(\.element)
        return VStack(alignment: .leading, spacing: 8) {
            SectionLabel("\(staff.count) \(staff.count == 1 ? "coach" : "coaches")")
            VStack(spacing: 0) {
                if staff.isEmpty { EmptyState(icon: "person.2", title: "No coaches listed") }
                ForEach(Array(staff.enumerated()), id: \.element.id) { i, s in
                    coachRow(s)
                    if i < staff.count - 1 { Divider().overlay(ROP.border).padding(.leading, 14) }
                }
            }
            .background(ROP.surface, in: RoundedRectangle(cornerRadius: ROP.radiusLarge))
            .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).stroke(ROP.border, lineWidth: 1))

            if !invites.isEmpty {
                SectionLabel("Pending invites").padding(.top, 8)
                VStack(spacing: 0) {
                    ForEach(Array(invites.enumerated()), id: \.element.id) { i, inv in
                        inviteRow(inv)
                        if i < invites.count - 1 { Divider().overlay(ROP.border).padding(.leading, 14) }
                    }
                }
                .background(ROP.surface, in: RoundedRectangle(cornerRadius: ROP.radiusLarge))
                .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).stroke(ROP.border, lineWidth: 1))
            }
        }
    }

    private func coachRow(_ s: StaffMember) -> some View {
        let isMe = s.userId?.lowercased() == store.userId
        let isHead = s.role == "head_coach"
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(s.name.isEmpty ? "Invited coach" : s.name).font(.barlow(17, .medium)).foregroundStyle(ROP.ink)
                Text(s.roleLabel + (s.canBuildPractices == true && !isHead ? " · Plans practices" : ""))
                    .font(.barlow(14)).foregroundStyle(ROP.textMuted)
            }
            Spacer()
            if isMe {
                Text("YOU").font(.condensed(12, .black)).tracking(1.2).foregroundStyle(ROP.field)
            }
            if canManage {
                Menu {
                    if !isHead { Button { permissionsFor = StaffKey(id: s.id) } label: { Label("Permissions", systemImage: "lock.shield") } }
                    Button { coachEditor = .edit(s) } label: { Label("Edit", systemImage: "pencil") }
                    // A head coach can't remove their own row (the team would
                    // have no manager); the server refuses it too.
                    if !(isMe && isHead) {
                        Button(role: .destructive) { removeCoach = s } label: { Label("Remove", systemImage: "person.badge.minus") }
                    }
                } label: {
                    Image(systemName: "ellipsis").font(.body.weight(.semibold)).foregroundStyle(ROP.textMuted)
                        .frame(width: 36, height: 36).contentShape(Rectangle())
                }
                .accessibilityLabel("Options for \(s.name)")
            } else if isMe && !isHead {
                Button("Permissions") { permissionsFor = StaffKey(id: s.id) }
                    .font(.barlow(14, .semibold)).tint(ROP.field)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private func inviteRow(_ inv: TeamInvite) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(inv.name.isEmpty ? inv.email : inv.name).font(.barlow(17, .medium)).foregroundStyle(ROP.ink)
                Text("\(inv.roleLabel) · \(inv.isPending ? "Invite pending" : "Declined")").font(.barlow(14)).foregroundStyle(inv.isPending ? ROP.textMuted : ROP.caution)
                Text(inv.email).font(.barlow(13)).foregroundStyle(ROP.textDim).lineLimit(1)
            }
            Spacer()
            Menu {
                // Resend reuses invite_team_staff's upsert by email, like the website.
                Button { run { try await store.inviteCoach(teamId: team.id, name: inv.name, role: inv.role ?? "assistant_coach", email: inv.email) } } label: {
                    Label(inv.isPending ? "Resend" : "Request again", systemImage: "paperplane")
                }
                Button { coachEditor = .editInvite(inv) } label: { Label("Edit", systemImage: "pencil") }
                Button(role: .destructive) { run { try await store.cancelInvite(inv.id) } } label: { Label("Clear", systemImage: "xmark") }
            } label: {
                Image(systemName: "ellipsis").font(.body.weight(.semibold)).foregroundStyle(ROP.textMuted)
                    .frame(width: 36, height: 36).contentShape(Rectangle())
            }
            .accessibilityLabel("Options for invite to \(inv.email)")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }
}

enum RosterSort: String, CaseIterable, Identifiable {
    case firstName, lastName, jersey, position
    var id: String { rawValue }
    var label: String {
        switch self {
        case .firstName: return "First name"
        case .lastName: return "Last name"
        case .jersey: return "Number"
        case .position: return "By position"
        }
    }
}

private struct PlayerSheet: Identifiable {
    let player: Player?
    var id: String { player?.id ?? "new" }
}

private struct StaffKey: Identifiable { let id: String }
