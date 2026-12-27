import SwiftUI

// Settings > Account > Delete account. The coach says what happens to every
// team they share before anything can be deleted; teams with no other coach
// go with the account. The delete-account function does the work.

struct DeletionSummary: Decodable {
    struct Coach: Decodable, Identifiable {
        let userId: String
        let name: String
        let role: String
        var id: String { userId }
    }
    struct OwnedTeam: Decodable, Identifiable {
        let id: String
        let name: String
        let players: Int
        let practices: Int
        let coaches: [Coach]

        var contents: String {
            "\(players) \(players == 1 ? "player" : "players"), \(practices) \(practices == 1 ? "practice" : "practices")"
        }
    }
    let teams: [OwnedTeam]
    let hasSubscription: Bool
}

struct DeleteAccountView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var auth: AuthModel
    @State private var summary: DeletionSummary?
    @State private var choices: [String: String] = [:]
    @State private var loadFailed = false
    @State private var message: String?
    @State private var confirming = false
    @State private var deleting = false

    private static let delete = "delete"
    private var shared: [DeletionSummary.OwnedTeam] { summary?.teams.filter { !$0.coaches.isEmpty } ?? [] }
    private var solo: [DeletionSummary.OwnedTeam] { summary?.teams.filter { $0.coaches.isEmpty } ?? [] }
    private var ready: Bool { summary != nil && shared.allSatisfy { choices[$0.id] != nil } }

    var body: some View {
        List {
            if let summary {
                ROPSection("What gets deleted") {
                    Text("Your sign-in, name and email, and your drills, templates, places, equipment and archived teams. This can't be undone.")
                    if summary.hasSubscription {
                        Text("Your subscription ends right away and you won't be charged again.")
                    }
                }
                ForEach(shared) { team in teamChoice(team) }
                if !solo.isEmpty {
                    ROPSection {
                        ForEach(solo) { team in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(team.name).fontWeight(.semibold)
                                Text(team.contents).font(.barlow(14)).foregroundStyle(ROP.textMuted)
                            }
                        }
                    } header: {
                        SectionLabel("Deleted with your account")
                    } footer: {
                        Text("These teams have no other coach to take over. To keep one, add a coach to it first.")
                    }
                }
                if let message { ROPSection { Text(message).foregroundStyle(ROP.danger) } }
                ROPSection {
                    Button(deleting ? "Deleting…" : "Delete my account", role: .destructive) { confirming = true }
                        .foregroundStyle(ready && !deleting ? ROP.danger : ROP.textMuted)
                        .disabled(!ready || deleting)
                        .confirmationDialog("Delete your account for good?", isPresented: $confirming, titleVisibility: .visible) {
                            Button("Delete account", role: .destructive) { deleteAccount() }
                        } message: {
                            Text(finalWords)
                        }
                } footer: {
                    if !ready { Text("First choose what happens to each team you share.") }
                }
            } else if loadFailed {
                ROPSection {
                    Text("Couldn't load your teams.")
                    Button("Try again") { Task { await load() } }
                }
            } else {
                ROPSection { ProgressView().frame(maxWidth: .infinity) }
            }
        }
        .ropForm()
        .ropInlineTitle("Delete account")
        .navigationBarBackButtonHidden(deleting)
        .interactiveDismissDisabled(deleting)
        .task { await load() }
    }

    private func teamChoice(_ team: DeletionSummary.OwnedTeam) -> some View {
        ROPSection {
            ForEach(team.coaches) { coach in
                option(team, value: coach.userId, title: "Give it to \(coach.name)",
                       detail: "They become head coach and keep the roster, practices and history.")
            }
            option(team, value: Self.delete, title: "Delete the team",
                   detail: "\(team.contents). Its other coaches lose it too.", danger: true)
        } header: {
            SectionLabel(team.name)
        }
    }

    private func option(_ team: DeletionSummary.OwnedTeam, value: String, title: String, detail: String, danger: Bool = false) -> some View {
        let on = choices[team.id] == value
        return Button { choices[team.id] = value } label: {
            HStack(spacing: 12) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22)).foregroundStyle(on ? ROP.field : ROP.textMuted)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).fontWeight(.semibold).foregroundStyle(danger ? ROP.danger : ROP.ink)
                    Text(detail).font(.barlow(14)).foregroundStyle(ROP.textMuted)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(deleting)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// The last question repeats the choices, by name.
    private var finalWords: String {
        var lines: [String] = []
        for team in shared {
            if let coach = team.coaches.first(where: { $0.userId == choices[team.id] }) {
                lines.append("\(team.name) goes to \(coach.name).")
            }
        }
        let gone = (solo + shared.filter { choices[$0.id] == Self.delete }).map(\.name)
        if !gone.isEmpty { lines.append("Deleted: \(gone.formatted(.list(type: .and))).") }
        lines.append("This can't be undone.")
        return lines.joined(separator: " ")
    }

    private func load() async {
        loadFailed = false
        do {
            let fresh: DeletionSummary = try await store.api().rpc("get_account_deletion_summary", [:])
            // Keep only choices that still make sense.
            choices = choices.filter { id, value in
                fresh.teams.contains { $0.id == id && (value == Self.delete || $0.coaches.contains { $0.userId == value }) }
            }
            summary = fresh
        } catch is CancellationError {
        } catch { if summary == nil { loadFailed = true } }
    }

    private func deleteAccount() {
        deleting = true
        message = nil
        Task {
            do {
                let picked = choices.filter { id, _ in shared.contains { $0.id == id } }
                try await store.api().function("delete-account", ["choices": picked])
            } catch {
                message = (error as? LiveAPI.Failure)?.message ?? "Your account could not be deleted. Check your connection and try again."
                deleting = false
                await load()
                return
            }
            AppStore.clearCache(userId: store.userId)
            await auth.signOut()
        }
    }
}
