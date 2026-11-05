import SwiftUI

// Teams: my teams, then a team's roster, coaches and schedule (read-only
// until the team phase, 5).
struct TeamsView: View {
    @ObservedObject var store: AppStore

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                OfflineBanner(store: store)
                if store.data.loadedAt != nil && store.data.teams.isEmpty {
                    Card { EmptyState(icon: "person.3", title: "No teams yet",
                                      message: "When a head coach adds you to their team, it shows up here.") }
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
    let team: Team
    @State private var section = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    TeamBadge(team: team, size: 52)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(team.name).font(.condensed(28, .black)).foregroundStyle(ROP.ink)
                        if let sport = team.sport { Text(sport.capitalized).font(.barlow(15)).foregroundStyle(ROP.textMuted) }
                    }
                }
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
        .refreshable { await store.refresh() }
    }

    private var roster: some View {
        let players = store.players(of: team.id)
        return VStack(spacing: 0) {
            if players.isEmpty { EmptyState(icon: "person", title: "No players yet") }
            ForEach(Array(players.enumerated()), id: \.element.id) { i, p in
                HStack(spacing: 12) {
                    Text(p.jerseyNumber.flatMap { $0.isEmpty ? nil : "#\($0)" } ?? "–")
                        .font(.mono(15, .medium)).foregroundStyle(ROP.field)
                        .frame(width: 40, alignment: .leading)
                    Text(p.name).font(.barlow(17, .medium)).foregroundStyle(ROP.ink)
                    Spacer()
                    if let pos = p.positions, !pos.isEmpty {
                        Text(pos.joined(separator: ", ")).font(.barlow(14)).foregroundStyle(ROP.textMuted).lineLimit(1)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                if i < players.count - 1 { Divider().overlay(ROP.border).padding(.leading, 14) }
            }
        }
        .background(ROP.surface, in: RoundedRectangle(cornerRadius: ROP.radiusLarge))
        .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).stroke(ROP.border, lineWidth: 1))
    }

    private var coaches: some View {
        let staff = store.staff(of: team.id)
        return VStack(spacing: 0) {
            if staff.isEmpty { EmptyState(icon: "person.2", title: "No coaches listed") }
            ForEach(Array(staff.enumerated()), id: \.element.id) { i, s in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.name.isEmpty ? "Invited coach" : s.name).font(.barlow(17, .medium)).foregroundStyle(ROP.ink)
                        Text(s.roleLabel).font(.barlow(14)).foregroundStyle(ROP.textMuted)
                    }
                    Spacer()
                    if s.userId?.lowercased() == store.userId {
                        Text("YOU").font(.condensed(12, .black)).tracking(1.2).foregroundStyle(ROP.field)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                if i < staff.count - 1 { Divider().overlay(ROP.border).padding(.leading, 14) }
            }
        }
        .background(ROP.surface, in: RoundedRectangle(cornerRadius: ROP.radiusLarge))
        .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).stroke(ROP.border, lineWidth: 1))
    }
}
