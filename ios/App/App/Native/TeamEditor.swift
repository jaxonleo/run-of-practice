import SwiftUI

// Create and edit a team: the website's addTeam/editTeam modal. Name, sport,
// color, and (edit) which of my locations the team uses, plus Delete Team.
// Creating is personal-team only here; org teams are made by a director on
// the website. A plan's team limit is shown as a plain fact, never as an
// upgrade (App Store anti-steering).

enum TeamRules {
    static let sports = ["Basketball", "Soccer", "Baseball", "Lacrosse", "Football", "Softball", "Volleyball", "Hockey", "Tennis", "Swimming", "General", "Other"]
    static let colors = ["#2563EB", "#DC2626", "#16A34A", "#D97706", "#7C3AED", "#0891B2", "#DB2777", "#65A30D", "#EA580C", "#4338CA", "#0D9488", "#9333EA", "#B91C1C", "#0369A1", "#A16207", "#BE185D", "#111827", "#4B5563"]

    /// nextTeamColor: the first color none of my teams uses yet.
    static func nextColor(_ teams: [Team]) -> String {
        let used = Set(teams.compactMap { $0.colorPrimary?.uppercased() })
        return colors.first { !used.contains($0) } ?? colors.randomElement()!
    }

    static func limitMessage(_ limit: Int?) -> String {
        if let limit {
            return "Your account includes \(limit) team\(limit == 1 ? "" : "s") of your own, and you're at that number. To add another, delete a team you no longer use."
        }
        return "You can't add another team of your own right now."
    }
}

extension AppStore {
    func createTeam(name: String, sport: String, color: String) async throws {
        let api = try await api()
        try await api.insertRows("teams", [[
            "name": name, "sport": sport, "owner_user_id": userId,
            "timezone": TimeZone.current.identifier, "color_primary": color,
        ]])
        await refresh()
    }

    func updateTeam(_ id: String, name: String, sport: String, color: String, locationIds: [String]?) async throws {
        let api = try await api()
        try await api.patch("teams", filter: ["id": "eq.\(id)"], values: ["name": name, "sport": sport, "color_primary": color])
        if let locationIds {
            // Full replace, like the website's setTeamLocations: no rows means no restriction.
            try await api.delete("team_locations", filter: ["team_id": "eq.\(id)"])
            if !locationIds.isEmpty {
                try await api.insertRows("team_locations", locationIds.map { ["team_id": id, "location_id": $0] })
            }
        }
        await refresh()
    }

    func archiveTeam(_ id: String) async throws {
        let api = try await api()
        try await api.patch("teams", filter: ["id": "eq.\(id)"], values: ["archived_at": ISO8601DateFormatter().string(from: .now)])
        await refresh()
    }
}

struct TeamEditor: View {
    @ObservedObject var store: AppStore
    /// nil creates a new team.
    let team: Team?
    let onDeleted: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var sport = "Basketball"
    @State private var color: String
    @State private var locations: [CoachLocation] = []
    @State private var addingLocation = false
    @State private var selectedLocations: Set<String> = []
    @State private var locationsLoaded = false
    @State private var atLimit: Int?? = nil
    @State private var saving = false
    @State private var error: String?
    @State private var confirmDelete = false

    init(store: AppStore, team: Team?, onDeleted: @escaping () -> Void = {}) {
        self.store = store
        self.team = team
        self.onDeleted = onDeleted
        // Set before the first draw, so the starting color shows as picked.
        _color = State(initialValue: (team?.colorPrimary ?? TeamRules.nextColor(store.data.teams)).uppercased())
    }

    var body: some View {
        NavigationStack {
            List {
                if team == nil, let limit = atLimit {
                    ROPSection { Text(TeamRules.limitMessage(limit)).foregroundStyle(ROP.inkSoft) }
                } else {
                    fields
                }
            }
            .ropForm()
            .navigationTitle(team == nil ? "New team" : "Edit team")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(team == nil && atLimit != nil ? "Close" : "Cancel") { dismiss() } }
                if !(team == nil && atLimit != nil) {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(saving ? "Saving…" : (team == nil ? "Create" : "Save")) { save() }
                            .disabled(saving || name.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .confirmationDialog("Delete \(team?.name ?? "team")?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { delete() }
            } message: {
                Text("Permanently removes \(team?.name ?? "this team"), its roster and its practices. This can't be undone.")
            }
        }
        .tint(ROP.field)
        .interactiveDismissDisabled(saving)
        .sheet(isPresented: $addingLocation) {
            LocationEditor(store: store, location: nil, teamId: team?.id, orgOnly: true) { l in
                locations.upsert(l)
                // Picked only when the team already narrows its list: a first
                // pick would hide every other location from this team.
                if !selectedLocations.isEmpty { selectedLocations.insert(l.id) }
            }
        }
        .task { await setUp() }
    }

    @ViewBuilder private var fields: some View {
        ROPSection {
            TextField("Team name, e.g. Peoria Eagles 10U", text: $name)
            Picker("Sport", selection: $sport) {
                ForEach(sportOptions, id: \.self) { Text($0).tag($0) }
            }
        } footer: {
            if !StarterPractice.hasDrills(sport) {
                Text("\(["General", "Other"].contains(sport) ? "There are" : "\(sport) has") no ready-made drills yet. Everything else works, and you can add your own.")
            }
        }
        ROPSection("Team color") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 38), spacing: 10)], spacing: 10) {
                ForEach(TeamRules.colors, id: \.self) { c in
                    Button { color = c } label: {
                        Circle().fill(Color(hexString: c) ?? .gray)
                            .frame(width: 36, height: 36)
                            .overlay(Circle().stroke(ROP.ink, lineWidth: color.uppercased() == c ? 3 : 0).padding(-3))
                            .overlay(Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(.white).opacity(color.uppercased() == c ? 1 : 0))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Color \(c)")
                    .accessibilityAddTraits(color.uppercased() == c ? .isSelected : [])
                }
            }
            .padding(.vertical, 4)
        }
        if let team, locationsLoaded {
            ROPSection {
                if locations.isEmpty {
                    Text("No locations yet.").foregroundStyle(ROP.textMuted)
                }
                ForEach(locations) { l in
                    Button {
                        if selectedLocations.contains(l.id) { selectedLocations.remove(l.id) } else { selectedLocations.insert(l.id) }
                    } label: {
                        HStack {
                            Text(l.name).foregroundStyle(ROP.ink)
                            Spacer()
                            if selectedLocations.contains(l.id) { Image(systemName: "checkmark").foregroundStyle(ROP.field) }
                        }
                    }
                }
                Button { addingLocation = true } label: { Label("Add a location", systemImage: "plus") }
            } header: { SectionLabel("Locations this team uses") } footer: {
                Text(selectedLocations.isEmpty
                     ? "No restriction set. Every location shows when building a practice for \(team.name)."
                     : "Only the selected locations show when building a practice for \(team.name).")
            }
        }
        if let error { ROPSection { Text(error).foregroundStyle(ROP.caution) } }
        if team != nil {
            ROPSection { Button("Delete team", role: .destructive) { confirmDelete = true } }
        }
    }

    private var sportOptions: [String] {
        TeamRules.sports.contains(sport) ? TeamRules.sports : [sport] + TeamRules.sports
    }

    private func setUp() async {
        if let team {
            name = team.name
            sport = team.sport ?? "Basketball"
            // Without both lists, saving could wipe the team's picks: leave the section out.
            guard let all = try? await store.loadLocations() else { return }
            let shown = all.filter { l in
                if let org = team.organizationId { return l.organizationId == org }
                return l.ownerUserId?.lowercased() == store.userId
            }
            guard let links = try? await store.loadTeamLocationLinks() else { return }
            locations = shown
            selectedLocations = Set(links.filter { $0.teamId == team.id }.map(\.locationId))
            locationsLoaded = true
        } else {
            // UX pre-check only (the server's cap trigger is the real gate), failing open.
            guard let api = try? await store.api(),
                  let ents: [String: Entitlement] = try? await api.rpc("get_my_entitlements", [:]),
                  let e = ents["teams.personal_count"] else { return }
            let owned = store.data.teams.filter { $0.ownerUserId?.lowercased() == store.userId && $0.organizationId == nil }.count
            if e.state == "locked" || e.state == "hidden" { atLimit = .some(nil) }
            else if let limit = e.limitValue, owned >= limit { atLimit = .some(limit) }
        }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        saving = true; error = nil
        Task {
            do {
                if let team {
                    try await store.updateTeam(team.id, name: trimmed, sport: sport, color: color,
                                               locationIds: locationsLoaded ? Array(selectedLocations) : nil)
                } else {
                    try await store.createTeam(name: trimmed, sport: sport, color: color)
                }
                dismiss()
            } catch {
                let text = error.localizedDescription
                self.error = text.contains("teams.personal_count") ? TeamRules.limitMessage(nil)
                    : (team == nil ? "Couldn't create the team. Try again." : "Couldn't save the team. \(text)")
            }
            saving = false
        }
    }

    private func delete() {
        guard let team else { return }
        saving = true
        Task {
            do {
                try await store.archiveTeam(team.id)
                dismiss()
                onDeleted()
            } catch { self.error = "Couldn't delete the team. \(error.localizedDescription)" }
            saving = false
        }
    }
}
