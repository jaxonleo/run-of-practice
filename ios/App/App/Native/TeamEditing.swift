import SwiftUI

// Roster and staff editing: the same writes as the website's Teams screen
// (createPlayer / updatePlayer / archivePlayer, invite_team_staff,
// updateStaff / archiveStaff, edit_team_invite / cancel_team_invite and the
// Permissions RPCs). Only someone who can manage the team (the head coach or
// owner) edits; an assistant sees the roster and their own Permissions.
// Refusals at a plan limit read neutrally, with no pricing (App Store rules).

// MARK: - Sport rules (POSITIONS_BY_SPORT / HAND_FIELDS_BY_SPORT in constants.js)

enum RosterRules {
    static func positions(_ sport: String?) -> [String] {
        switch (sport ?? "").capitalized {
        case "Baseball", "Softball": return ["P", "C", "1B", "2B", "3B", "SS", "LF", "CF", "RF", "OF", "IF", "DH"]
        case "Basketball": return ["PG", "SG", "SF", "PF", "C"]
        case "Soccer": return ["GK", "CB", "LB", "RB", "CDM", "CM", "CAM", "LW", "RW", "ST"]
        case "Football": return ["QB", "RB", "WR", "TE", "OL", "DL", "LB", "CB", "S", "K", "P"]
        case "Lacrosse": return ["Attack", "Midfield", "Defense", "Goalie", "LSM", "FOGO"]
        case "Hockey": return ["G", "D", "LW", "RW", "C"]
        case "Volleyball": return ["Setter", "Outside Hitter", "Middle Blocker", "Opposite", "Libero", "DS"]
        default: return []
        }
    }

    struct HandField { let key: String; let label: String; let options: [String] }

    static func handFields(_ sport: String?) -> [HandField] {
        let bats = HandField(key: "bats", label: "Bats", options: ["L", "R", "S"])
        let throwsLR = HandField(key: "throws", label: "Throws", options: ["L", "R"])
        switch (sport ?? "").capitalized {
        case "Baseball", "Softball": return [bats, throwsLR]
        case "Football", "Lacrosse": return [throwsLR]
        case "Hockey": return [HandField(key: "throws", label: "Shoots", options: ["L", "R"])]
        case "Basketball": return [HandField(key: "throws", label: "Dominant Hand", options: ["L", "R"])]
        default: return []
        }
    }

    static func handLabel(_ v: String) -> String { ["L": "Left", "R": "Right", "S": "Switch"][v] ?? v }
}

// MARK: - Data

struct TeamInvite: Decodable, Identifiable, Hashable {
    let id: String
    let teamId: String
    let email: String
    let firstName: String?
    let lastName: String?
    let role: String?
    let status: String

    var name: String { [firstName, lastName].compactMap { $0 }.joined(separator: " ").trimmingCharacters(in: .whitespaces) }
    var roleLabel: String { role == "head_coach" ? "Head Coach" : "Assistant Coach" }
    var isPending: Bool { status == "pending" }
}

struct PlayerFields: Equatable {
    var firstName = ""
    var lastName = ""
    var jersey = ""
    var positions: [String] = []
    var bats = ""
    var throwHand = ""
    var notes = ""

    init() {}
    init(_ p: Player) {
        firstName = p.firstName ?? ""
        lastName = p.lastName ?? ""
        jersey = p.jerseyNumber ?? ""
        positions = p.positions ?? []
        bats = p.bats ?? ""
        throwHand = p.throwHand ?? ""
        notes = p.notes ?? ""
    }

    var row: [String: Any] {
        func orNull(_ s: String) -> Any { let t = s.trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty ? NSNull() : t }
        return [
            "first_name": firstName.trimmingCharacters(in: .whitespaces),
            "last_name": lastName.trimmingCharacters(in: .whitespaces),
            "jersey_number": orNull(jersey), "positions": positions,
            "bats": orNull(bats), "throws": orNull(throwHand), "notes": orNull(notes),
        ]
    }
}

/// splitName in supabase.js: first word is the first name, the rest the last.
private func splitName(_ name: String) -> (String, String) {
    let parts = name.trimmingCharacters(in: .whitespaces).split(whereSeparator: \.isWhitespace).map(String.init)
    return (parts.first ?? name, parts.dropFirst().joined(separator: " "))
}

extension AppStore {
    /// canManageTeamInMode in coach mode: the head coach (or owner).
    func canManage(teamId: String) -> Bool { isHeadCoach(teamId: teamId) }

    /// Invites this team sent that are still pending or were declined
    /// (the website's "Pending Invites" list).
    func loadInvites(teamId: String) async -> [TeamInvite] {
        guard let api = try? await api() else { return [] }
        return (try? await api.select("team_invites", [
            "select": "id,team_id,email,first_name,last_name,role,status", "team_id": "eq.\(teamId)",
            "status": "in.(pending,declined)", "order": "created_at",
        ])) ?? []
    }

    func savePlayer(teamId: String, id: String?, _ f: PlayerFields) async throws {
        let api = try await api()
        if let id {
            try await api.patch("players", filter: ["id": "eq.\(id)"], values: f.row)
        } else {
            var row = f.row
            row["team_id"] = teamId
            try await api.insertRows("players", [row])
        }
        await refresh()
    }

    func archivePlayer(_ id: String) async throws {
        try await api().patch("players", filter: ["id": "eq.\(id)"], values: ["archived_at": ISO8601DateFormatter().string(from: Date())])
        await refresh()
    }

    /// Sends (or refreshes, or revives a declined) invite; nothing is
    /// granted until the coach accepts.
    func inviteCoach(teamId: String, name: String, role: String, email: String) async throws {
        let (first, last) = splitName(name)
        try await api().call("invite_team_staff", ["p_team_id": teamId, "p_email": email.trimmingCharacters(in: .whitespaces),
                                                   "p_first_name": first, "p_last_name": last, "p_role": role])
    }

    func updateStaff(_ id: String, name: String, role: String, email: String?) async throws {
        let (first, last) = splitName(name)
        let trimmed = email?.trimmingCharacters(in: .whitespaces) ?? ""
        try await api().patch("team_staff", filter: ["id": "eq.\(id)"], values: [
            "first_name": first, "last_name": last, "role": role, "invite_email": trimmed.isEmpty ? NSNull() : trimmed])
        await refresh()
    }

    func archiveStaff(_ id: String) async throws {
        try await api().patch("team_staff", filter: ["id": "eq.\(id)"], values: ["archived_at": ISO8601DateFormatter().string(from: Date())])
        await refresh()
    }

    func editInvite(_ id: String, name: String, role: String, email: String) async throws {
        let (first, last) = splitName(name)
        try await api().call("edit_team_invite", ["p_invite_id": id, "p_email": email.trimmingCharacters(in: .whitespaces),
                                                  "p_first_name": first, "p_last_name": last, "p_role": role])
    }

    func cancelInvite(_ id: String) async throws {
        try await api().call("cancel_team_invite", ["p_invite_id": id])
    }

    func setManagerLibraryShare(_ staffId: String, _ on: Bool) async throws {
        try await api().call("set_manager_library_share", ["p_team_staff_id": staffId, "p_shared": on])
        await refresh()
    }

    func setOwnLibraryShare(_ staffId: String, _ on: Bool) async throws {
        try await api().call("set_own_library_share", ["p_team_staff_id": staffId, "p_shared": on])
        await refresh()
    }

    func setPracticeDelegate(_ staffId: String, _ on: Bool) async throws {
        try await api().call("set_practice_delegate", ["p_team_staff_id": staffId, "p_can_build": on])
        await refresh()
    }
}

/// Plan-limit refusals in neutral words (no pricing or upgrade path).
func rosterErrorMessage(_ error: Error) -> String {
    let text = error.localizedDescription
    if text.contains("teams.assistants") {
        return "This team is at its limit for coaches right now, so the invite wasn't sent. Parent helpers never need an account, so a helper link always works."
    }
    if text.contains("delegation.practice_planning") {
        return "Shared practice planning isn't available for another coach on this team right now."
    }
    return text.isEmpty ? "Something went wrong. Try again." : text
}

// MARK: - Player editor

struct PlayerEditor: View {
    @ObservedObject var store: AppStore
    let team: Team
    let player: Player?
    @Environment(\.dismiss) private var dismiss
    @State private var f = PlayerFields()
    @State private var saving = false
    @State private var error: String?
    @State private var confirmRemove = false

    var body: some View {
        NavigationStack {
            List {
                ROPSection {
                    TextField("First name", text: $f.firstName).textContentType(.givenName)
                    TextField("Last name", text: $f.lastName).textContentType(.familyName)
                    TextField("Jersey #", text: $f.jersey).keyboardType(.numberPad)
                }
                positionsSection
                let hands = RosterRules.handFields(team.sport)
                if !hands.isEmpty {
                    ROPSection("Handedness") {
                        ForEach(hands, id: \.key) { field in
                            Picker(field.label, selection: field.key == "bats" ? $f.bats : $f.throwHand) {
                                Text("Not set").tag("")
                                ForEach(field.options, id: \.self) { Text(RosterRules.handLabel($0)).tag($0) }
                            }
                        }
                    }
                }
                ROPSection("Notes") {
                    TextField("Anything coaches should know", text: $f.notes, axis: .vertical).lineLimit(2...6)
                }
                if let error { ROPSection { Text(error).foregroundStyle(ROP.caution) } }
                if player != nil {
                    ROPSection {
                        Button("Remove from roster", role: .destructive) { confirmRemove = true }
                    }
                }
            }
            .ropForm()
            .navigationTitle(player == nil ? "Add player" : "Edit player")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Saving…" : "Save") { save() }
                        .disabled(saving || f.firstName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .confirmationDialog("Remove \(f.firstName)?", isPresented: $confirmRemove, titleVisibility: .visible) {
                Button("Remove", role: .destructive) { remove() }
            } message: {
                Text("This removes \(player?.name ?? "this player") from the roster.")
            }
        }
        .tint(ROP.field)
        .onAppear { if let player { f = PlayerFields(player) } }
        .interactiveDismissDisabled(saving)
    }

    @ViewBuilder private var positionsSection: some View {
        let options = RosterRules.positions(team.sport)
        ROPSection("Positions") {
            if options.isEmpty {
                TextField("e.g. Forward, Midfielder", text: Binding(
                    get: { f.positions.joined(separator: ", ") },
                    set: { f.positions = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }))
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: options.count > 6 && options.contains(where: { $0.count > 4 }) ? 120 : 58), spacing: 8)], spacing: 8) {
                    ForEach(options, id: \.self) { pos in
                        let on = f.positions.contains(pos)
                        Button {
                            if on { f.positions.removeAll { $0 == pos } } else { f.positions.append(pos) }
                        } label: {
                            Text(pos).font(.barlow(15, .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity).padding(.vertical, 8)
                                .foregroundStyle(on ? .white : ROP.inkSoft)
                                .background(on ? ROP.buttonFill : ROP.surface, in: Capsule())
                                .overlay(Capsule().stroke(on ? .clear : ROP.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func save() {
        saving = true; error = nil
        Task {
            do { try await store.savePlayer(teamId: team.id, id: player?.id, f); dismiss() }
            catch { self.error = rosterErrorMessage(error) }
            saving = false
        }
    }

    private func remove() {
        guard let player else { return }
        saving = true
        Task {
            do { try await store.archivePlayer(player.id); dismiss() }
            catch { self.error = rosterErrorMessage(error) }
            saving = false
        }
    }
}

// MARK: - Coach editor (add = invite, edit a coach, edit a sent invite)

enum CoachEditorMode: Identifiable {
    case add(teamId: String)
    case edit(StaffMember)
    case editInvite(TeamInvite)

    var id: String {
        switch self {
        case .add(let t): return "add:\(t)"
        case .edit(let s): return "edit:\(s.id)"
        case .editInvite(let i): return "invite:\(i.id)"
        }
    }
}

struct CoachEditor: View {
    @ObservedObject var store: AppStore
    let mode: CoachEditorMode
    var onDone: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var role = "assistant_coach"
    @State private var email = ""
    @State private var saving = false
    @State private var error: String?
    @State private var sent = false

    /// A coach who already has an account is linked by it; their email isn't edited here.
    private var showsEmail: Bool {
        if case .edit(let s) = mode { return s.userId == nil }
        return true
    }
    private var emailRequired: Bool {
        if case .edit = mode { return showsEmail }
        return true
    }
    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && (!emailRequired || email.contains("@"))
    }
    private var title: String {
        switch mode {
        case .add: return "Invite a coach"
        case .edit: return "Edit coach"
        case .editInvite: return "Edit invite"
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if sent {
                    ROPSection {
                        Label("Invite sent", systemImage: "paperplane.fill").font(.barlow(17, .semibold)).foregroundStyle(ROP.field)
                        Text("\(name) gets an email to join. They're added to the team once they accept, and you'll see them under Pending Invites until then.")
                            .font(.barlow(15)).foregroundStyle(ROP.inkSoft)
                    }
                } else {
                    ROPSection {
                        TextField("Name", text: $name).textContentType(.name)
                        Picker("Role", selection: $role) {
                            Text("Assistant Coach").tag("assistant_coach")
                            Text("Head Coach").tag("head_coach")
                        }
                        if showsEmail {
                            TextField("Email", text: $email)
                                .keyboardType(.emailAddress).textContentType(.emailAddress)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                        }
                    } footer: {
                        if showsEmail { Text("Needed to send the invite and link their account.") }
                    }
                    if let error { ROPSection { Text(error).foregroundStyle(ROP.caution) } }
                }
            }
            .ropForm()
            .navigationTitle(sent ? "Invite sent" : title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if sent {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { onDone(); dismiss() } }
                } else {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(saving ? "Saving…" : (isAdd ? "Send invite" : "Save")) { save() }.disabled(saving || !canSave)
                    }
                }
            }
        }
        .tint(ROP.field)
        .onAppear(perform: fill)
        .interactiveDismissDisabled(saving)
    }

    private var isAdd: Bool { if case .add = mode { return true }; return false }

    private func fill() {
        switch mode {
        case .add: break
        case .edit(let s):
            name = s.name; role = s.role == "head_coach" ? "head_coach" : "assistant_coach"; email = s.inviteEmail ?? ""
        case .editInvite(let i):
            name = i.name; role = i.role == "head_coach" ? "head_coach" : "assistant_coach"; email = i.email
        }
    }

    private func save() {
        saving = true; error = nil
        Task {
            do {
                switch mode {
                case .add(let teamId):
                    try await store.inviteCoach(teamId: teamId, name: name, role: role, email: email)
                    sent = true
                case .edit(let s):
                    try await store.updateStaff(s.id, name: name, role: role, email: showsEmail ? email : s.inviteEmail)
                    onDone(); dismiss()
                case .editInvite(let i):
                    try await store.editInvite(i.id, name: name, role: role, email: email)
                    onDone(); dismiss()
                }
            } catch { self.error = rosterErrorMessage(error) }
            saving = false
        }
    }
}

// MARK: - Permissions (PermissionsModal.jsx)

struct PermissionsSheet: View {
    @ObservedObject var store: AppStore
    let team: Team
    let staffId: String
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var error: String?

    private var coach: StaffMember? { store.staff(of: team.id).first { $0.id == staffId } }

    var body: some View {
        NavigationStack {
            List {
                if let coach {
                    let isOwnRow = coach.userId?.lowercased() == store.userId
                    let managerView = store.canManage(teamId: team.id) && !isOwnRow
                    if managerView { managerRows(coach) } else if isOwnRow { ownRows(coach) }
                    if let error { ROPSection { Text(error).foregroundStyle(ROP.caution) } }
                } else {
                    Text("This coach is no longer on the team.").foregroundStyle(ROP.textMuted)
                }
            }
            .ropForm()
            .navigationTitle("Permissions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .disabled(busy)
        }
        .tint(ROP.field)
    }

    @ViewBuilder private func managerRows(_ c: StaffMember) -> some View {
        let name = c.name.isEmpty ? "this coach" : c.name
        ROPSection {
            toggle("Share Drill Library", on: c.headCoachSharesLibrary != false) { try await store.setManagerLibraryShare(c.id, $0) }
        } header: { SectionLabel(name) } footer: {
            Text("Let \(name) see your non-private drills in Explore and use them when building practices, including for their own teams. This doesn't give them your equipment or templates. Applies everywhere you and \(name) share a team.")
        }
        ROPSection {
            toggle("Share Practice Planning", on: c.canBuildPractices == true) { try await store.setPracticeDelegate(c.id, $0) }
        } footer: {
            Text("Let \(name) build and edit this team's scheduled practices, the same as you can, and be assignable to individual stations.")
        }
        ROPSection {
            LabeledContent("\(name)'s Library", value: c.assistantSharesLibrary != false ? "Shared with you" : "Not shared")
        } footer: { Text("\(name) controls this from their own Permissions screen.") }
    }

    @ViewBuilder private func ownRows(_ c: StaffMember) -> some View {
        ROPSection {
            toggle("Share Drill Library", on: c.assistantSharesLibrary != false) { try await store.setOwnLibraryShare(c.id, $0) }
        } header: { SectionLabel(team.name) } footer: {
            Text("Let your head coach on this team see your non-private drills in Explore and use them when building practices. Applies everywhere you and this head coach share a team.")
        }
        ROPSection {
            LabeledContent("Head Coach's Library", value: c.headCoachSharesLibrary != false ? "Shared with you" : "Not shared")
            LabeledContent("Practice Planning", value: c.canBuildPractices == true ? "You can build practices" : "Not shared")
        } footer: { Text("Your head coach controls these.") }
    }

    private func toggle(_ label: String, on: Bool, _ action: @escaping (Bool) async throws -> Void) -> some View {
        Toggle(label, isOn: Binding(get: { on }, set: { newValue in
            busy = true; error = nil
            Task {
                do { try await action(newValue) } catch { self.error = rosterErrorMessage(error) }
                busy = false
            }
        }))
    }
}
