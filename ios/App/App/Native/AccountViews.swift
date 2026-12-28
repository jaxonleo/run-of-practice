import SwiftUI

// Account basics: name, team assignments, deactivating, and the full-screen
// questions asked before Home (reactivate, pick the active team).

// MARK: - Writes

extension AppStore {
    func setShowOnHome(staffId: String, _ show: Bool) async throws {
        try await api().call("set_team_staff_show_on_home", ["p_team_staff_id": staffId, "p_show": show])
        await refresh()
    }

    func leaveTeam(_ teamId: String) async throws {
        try await api().call("leave_team", ["p_team_id": teamId])
        await refresh()
    }

    func setActivePersonalTeam(_ teamId: String) async throws {
        try await api().call("set_active_personal_team", ["p_team_id": teamId])
        await refresh()
    }

    func setDeactivated(_ on: Bool) async throws {
        try await api().patch("profiles", filter: ["id": "eq.\(userId)"],
                              values: ["deactivated_at": on ? ISO8601DateFormatter().string(from: .now) : NSNull()])
    }

    /// A coach whose plan covers one team, who owns more and hasn't said
    /// which one is active (App.jsx's ActiveTeamChooser condition).
    var teamsToChooseFrom: [Team] {
        guard let s = data.planChoice, s.limit == 1, (s.ownedActive ?? 0) > 1, s.chosenTeamId == nil else { return [] }
        let mine = data.teams.filter { $0.ownerUserId?.lowercased() == userId && $0.organizationId == nil }
        return mine.count > 1 ? mine : []
    }
}

// MARK: - Account

struct AccountView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var auth: AuthModel
    @State private var first = ""
    @State private var last = ""
    @State private var saving = false
    @State private var message: String?
    @State private var failed = false
    @State private var confirmDeactivate = false

    private var trimmedFirst: String { first.trimmingCharacters(in: .whitespaces) }
    private var trimmedLast: String { last.trimmingCharacters(in: .whitespaces) }
    private var dirty: Bool {
        guard let p = store.data.profile else { return false }
        return trimmedFirst != (p.firstName ?? "") || trimmedLast != (p.lastName ?? "")
    }

    var body: some View {
        List {
            ROPSection("Your name") {
                TextField("First name", text: $first).textContentType(.givenName)
                TextField("Last name (optional)", text: $last).textContentType(.familyName)
            }
            if let email = store.data.profile?.email {
                ROPSection("Email") { Text(email).foregroundStyle(ROP.textMuted) }
            }
            if let message { ROPSection { Text(message).foregroundStyle(failed ? ROP.danger : ROP.field) } }
            ROPSection {
                Button("Deactivate account") { confirmDeactivate = true }.foregroundStyle(ROP.danger)
                    .confirmationDialog("Deactivate your account?", isPresented: $confirmDeactivate, titleVisibility: .visible) {
                        Button("Deactivate", role: .destructive) { deactivate() }
                    } message: {
                        Text("You'll be signed out and hidden from rosters. To pick up where you left off, sign in and reactivate your account.")
                    }
            } footer: {
                Text("Signs you out and hides you from rosters. Your teams, practices and data stay as they are.")
            }
            ROPSection {
                NavigationLink { DeleteAccountView(store: store, auth: auth) } label: {
                    Text("Delete account").foregroundStyle(ROP.danger)
                }
            } footer: {
                Text("Permanently deletes your account and what's in it.")
            }
        }
        .ropForm()
        .ropInlineTitle("Account")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(saving ? "Saving…" : "Save") { save() }.fontWeight(.bold)
                    .disabled(saving || !dirty || trimmedFirst.isEmpty)
            }
        }
        .onAppear {
            first = store.data.profile?.firstName ?? ""
            last = store.data.profile?.lastName ?? ""
        }
    }

    private func save() {
        saving = true
        message = nil
        Task {
            do {
                try await store.saveName(first: trimmedFirst, last: trimmedLast)
                message = "Saved."; failed = false
            } catch { message = "Couldn't save. Try again."; failed = true }
            saving = false
        }
    }

    private func deactivate() {
        Task {
            do { try await store.setDeactivated(true) }
            catch { message = "Couldn't deactivate your account. Try again."; failed = true; return }
            AppStore.clearCache(userId: store.userId)
            await store.unregisterDevice()
            await auth.signOut()
        }
    }
}

// MARK: - My Team Assignments

struct TeamAssignmentsView: View {
    @ObservedObject var store: AppStore
    @State private var busy: String?
    @State private var leaving: Team?
    @State private var error: String?

    private var mine: [(team: Team, role: String, staff: StaffMember?)] {
        store.data.teams.compactMap { t in
            guard let role = store.myRoleLabel(teamId: t.id) else { return nil }
            return (t, role, store.staff(of: t.id).first { $0.userId?.lowercased() == store.userId })
        }
    }

    var body: some View {
        List {
            if let error { ROPSection { Text(error).foregroundStyle(ROP.danger) } }
            if mine.isEmpty { ROPSection { Text("You're not on any teams yet.").foregroundStyle(ROP.textMuted) } }
            ForEach(mine, id: \.team.id) { item in
                ROPSection {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.team.name).font(.condensed(19, .bold)).foregroundStyle(ROP.ink)
                                Text(item.role + (item.team.organizationId == nil ? "" : " · org team"))
                                    .font(.barlow(13)).foregroundStyle(ROP.textMuted)
                            }
                            Spacer()
                            // An owner can't leave their own team; they delete it instead.
                            if item.team.ownerUserId?.lowercased() != store.userId {
                                Button("Leave") { leaving = item.team }
                                    .buttonStyle(ROPButtonStyle(kind: .danger, fullWidth: false, size: .small))
                                    .disabled(busy != nil)
                            }
                        }
                        if let staff = item.staff {
                            Toggle("Show on Home", isOn: Binding(get: { staff.showOnHome != false }, set: { setShow(staff.id, $0) }))
                                .disabled(busy != nil)
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
            ROPSection {} footer: {
                Text("Turning off Show on Home keeps a team's practices off your Home screen. You stay on the team and still see everything under Teams and Schedule.")
            }
        }
        .ropForm()
        .ropInlineTitle("My teams")
        .ropConfirm("Leave \(leaving?.name ?? "this team")?", isPresented: Binding(get: { leaving != nil }, set: { if !$0 { leaving = nil } }),
                            presenting: leaving) { team in
            Button("Leave team", role: .destructive) { leave(team) }
        } message: { _ in
            Text("You'll lose access to its roster and practices. The head coach can invite you back.")
        }
    }

    private func setShow(_ staffId: String, _ show: Bool) {
        run(staffId) { try await store.setShowOnHome(staffId: staffId, show) }
    }
    private func leave(_ team: Team) { run(team.id) { try await store.leaveTeam(team.id) } }

    private func run(_ id: String, _ work: @escaping () async throws -> Void) {
        busy = id
        error = nil
        Task {
            do { try await work() } catch { self.error = "Couldn't save that. Try again." }
            busy = nil
        }
    }
}

// MARK: - Before Home

private struct GateScreen<Content: View>: View {
    let title: String
    let message: String
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Text(title).font(.condensed(30, .black, relativeTo: .title)).foregroundStyle(.white)
                    .accessibilityAddTraits(.isHeader)
                Text(message).font(.barlow(16)).foregroundStyle(.white.opacity(0.75)).padding(.bottom, 8)
                content
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 380).frame(maxWidth: .infinity)
            .padding(24)
        }
        .defaultScrollAnchor(.center)
        .background(Color(hex: 0x0A1D15).ignoresSafeArea())
        .preferredColorScheme(.dark)
    }
}

/// Signed in to an account its coach deactivated: ask, never silently undo it.
struct ReactivateView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var auth: AuthModel
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        GateScreen(title: "Reactivate your account?",
                   message: "Your account is deactivated. Reactivating puts you back on your teams' rosters, right where you left off.") {
            if let error { Text(error).font(.barlow(14)).foregroundStyle(ROP.danger) }
            Button(busy ? "Reactivating…" : "Reactivate my account") {
                busy = true
                Task {
                    do { try await store.setDeactivated(false); await store.refresh() }
                    catch { self.error = "Couldn't reactivate. Try again." }
                    busy = false
                }
            }
            .buttonStyle(.ropPrimary)
            Button("Sign out") {
                Task { AppStore.clearCache(userId: store.userId); await store.unregisterDevice(); await auth.signOut() }
            }
            .buttonStyle(.ropGhost)
        }
        .disabled(busy)
    }
}

/// One active team on this account, several owned, none picked yet.
struct ActiveTeamChooserView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var auth: AuthModel
    @State private var selected: String?
    @State private var busy = false
    @State private var error: String?

    /// The team with the next practice, else the first.
    private var suggested: String? {
        let ids = Set(store.teamsToChooseFrom.map(\.id))
        return store.upcoming.first { ids.contains($0.teamId) && !$0.isCancelled && ($0.date ?? .distantPast) >= .now }?.teamId
            ?? store.teamsToChooseFrom.first?.id
    }

    var body: some View {
        let pick = selected ?? suggested
        GateScreen(title: "Pick your active team",
                   message: "Your account covers one active team. Pick the team you're coaching now. Everything on your other teams is saved. If you pick the wrong one, you can change it once; after that, once every 30 days.") {
            ForEach(store.teamsToChooseFrom) { t in
                Button { selected = t.id } label: {
                    HStack(spacing: 10) {
                        Circle().fill(Color(hexString: t.colorPrimary) ?? ROP.textDim).frame(width: 12, height: 12)
                        Text(t.name).font(.barlow(16, .semibold))
                        Spacer()
                        Text(t.sport ?? "").font(.barlow(13)).opacity(0.8)
                    }
                    .foregroundStyle(.white)
                    .padding(14)
                    .background(pick == t.id ? ROP.buttonFill : .white.opacity(0.06), in: RoundedRectangle(cornerRadius: ROP.radiusLarge))
                    .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).stroke(.white.opacity(0.18), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(pick == t.id ? .isSelected : [])
            }
            if let error { Text(error).font(.barlow(14)).foregroundStyle(ROP.danger) }
            Button(busy ? "Saving…" : "Choose team") {
                guard let pick else { return }
                busy = true
                Task {
                    do { try await store.setActivePersonalTeam(pick) } catch { self.error = "Couldn't save your choice. Try again." }
                    busy = false
                }
            }
            .buttonStyle(.ropPrimary)
            Button("Sign out") {
                Task { AppStore.clearCache(userId: store.userId); await store.unregisterDevice(); await auth.signOut() }
            }
            .buttonStyle(.ropGhost)
        }
        .disabled(busy)
    }
}

// MARK: - Paused team

/// Above a paused team's tabs. States the fact and the free way out; plans
/// and prices are never mentioned in the app.
struct PausedTeamBanner: View {
    @ObservedObject var store: AppStore
    let team: Team
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        let mine = team.ownerUserId?.lowercased() == store.userId
        let next = Timestamp.parse(store.data.planChoice?.nextSwitchAt).flatMap { $0 > .now ? $0 : nil }
        VStack(alignment: .leading, spacing: 6) {
            Label("This team is paused", systemImage: "pause.circle.fill").font(.condensed(17, .bold)).foregroundStyle(ROP.ink)
            Text("You can still view everything here, but not plan or start practices."
                 + (mine ? next.map { " You can make it your active team on \($0.formatted(.dateTime.month(.wide).day()))." } ?? "" : ""))
                .font(.barlow(14)).foregroundStyle(ROP.textMuted)
            if mine && next == nil {
                Button(busy ? "Switching…" : "Make this my active team") {
                    busy = true
                    error = nil
                    Task {
                        do { try await store.setActivePersonalTeam(team.id) }
                        catch {
                            self.error = error.localizedDescription.contains("ENTITLEMENT_LIMIT")
                                ? "You can switch your active team once every 30 days, and you've switched recently." : "Couldn't switch teams. Try again."
                        }
                        busy = false
                    }
                }
                .buttonStyle(.ropSmallOutline).disabled(busy)
            }
            if let error { Text(error).font(.barlow(13)).foregroundStyle(ROP.danger) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(ROP.surfaceSoft, in: RoundedRectangle(cornerRadius: ROP.radiusLarge))
        .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).strokeBorder(ROP.border, lineWidth: 1))
        .padding(.horizontal, 16).padding(.top, 10)
    }
}

// MARK: - Getting Started

enum GettingStarted {
    static func key(_ userId: String) -> String { "rop.gettingStartedHidden.\(userId)" }
}

/// The website's Getting Started checklist. Every step's state comes from
/// real data, so it can't drift, and it goes away once they're all done.
struct GettingStartedCard: View {
    enum Step { case sample, team, players, library, schedule, plan }

    @ObservedObject var store: AppStore
    var onStep: (Step) -> Void
    @AppStorage private var hidden: Bool
    @AppStorage(StarterPractice.sampleDoneKey) private var sampleSeen = false

    init(store: AppStore, onStep: @escaping (Step) -> Void) {
        self.store = store
        self.onStep = onStep
        _hidden = AppStorage(wrappedValue: false, GettingStarted.key(store.userId))
    }

    private var rows: [(label: String, done: Bool, step: Step?)] {
        let d = store.data
        let canManage = d.teams.contains { store.canManage(teamId: $0.id) }
        let canPlan = d.teams.contains { store.canPlan(teamId: $0.id) }
        return [
            ("Try a sample practice", sampleSeen || d.hasCompleted == true, .sample),
            ("Create a team", !d.teams.isEmpty, .team),
            ("Add players", !d.players.isEmpty, canManage ? .players : nil),
            ("Build out your library", !d.library.drills.isEmpty, .library),
            ("Set your practice schedule", !d.practices.isEmpty, canPlan ? .schedule : nil),
            ("Plan your first practice", d.hasPlanned ?? false, canPlan ? .plan : nil),
            // The outcome of Start practice, not a screen of its own.
            ("Run it live", d.hasCompleted ?? false, nil),
        ]
    }

    var body: some View {
        let rows = rows
        // hasCompleted is nil until it's known, so the card never flashes.
        if !hidden, store.data.hasCompleted != nil, rows.contains(where: { !$0.done && $0.step != .sample }) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    SectionLabel("Getting started")
                    Spacer()
                    Button("Hide") { withAnimation { hidden = true } }.buttonStyle(.ropSmallGhost)
                        .accessibilityLabel("Hide Getting started")
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                    Button { if let s = row.step { onStep(s) } } label: {
                        HStack(spacing: 12) {
                            Group {
                                if row.done { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)) }
                                else { Text("\(i + 1)").font(.barlow(13, .semibold)) }
                            }
                            .foregroundStyle(row.done ? .white : ROP.textMuted)
                            .frame(width: 24, height: 24)
                            .background(row.done ? ROP.buttonFill : ROP.surfaceSoft, in: Circle())
                            Text(row.label).font(.barlow(16, .medium)).strikethrough(row.done)
                                .foregroundStyle(row.done ? ROP.textDim : ROP.ink)
                            Spacer()
                            if row.step != nil && !row.done {
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(ROP.textDim)
                            }
                        }
                        .frame(minHeight: 46)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(row.step == nil || row.done)
                    .accessibilityLabel("\(row.label), \(row.done ? "done" : "not done")")
                    if i < rows.count - 1 { Rectangle().fill(ROP.border.opacity(0.6)).frame(height: 1) }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(ROP.surface, in: RoundedRectangle(cornerRadius: ROP.radiusLarge))
            .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).strokeBorder(ROP.border, lineWidth: 1))
        }
    }
}
