import SwiftUI

// Locations: the places a coach practices, each with its own areas ("Field
// 2", "East court"). Library > Locations lists, adds, edits and deletes
// them; the same editor opens from the Builder, Set up a schedule and Edit
// team, so a missing place never sends a coach out of what they were doing.

struct CoachLocation: Decodable, Identifiable, Hashable {
    struct Area: Decodable, Identifiable, Hashable {
        let id: String
        var name: String
        var archivedAt: String?
    }
    let id: String
    var name: String
    var address: String?
    var ownerUserId: String?
    var organizationId: String?
    var availableToTeamPlanners: Bool?
    var sublocations: [Area]?

    static let select = "id,name,address,owner_user_id,organization_id,available_to_team_planners,sublocations(id,name,archived_at)"

    /// Areas still in use, by name.
    var areas: [Area] {
        (sublocations ?? []).filter { $0.archivedAt == nil }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

struct TeamLocationLink: Decodable, Hashable {
    let teamId: String
    let locationId: String
}

extension Array where Element == CoachLocation {
    /// A team's own picks, or every location when it has none. The one already
    /// chosen always stays listed, so a picker never hides its own value.
    func forTeam(_ teamId: String, links: [TeamLocationLink], keeping current: String?) -> [CoachLocation] {
        let allowed = Set(links.filter { $0.teamId == teamId }.map(\.locationId))
        return allowed.isEmpty ? self : filter { allowed.contains($0.id) || $0.id == current }
    }

    mutating func upsert(_ l: CoachLocation) {
        if let i = firstIndex(where: { $0.id == l.id }) { self[i] = l } else { append(l) }
        sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

extension AppStore {
    /// Every location this coach can see: their own, their organizations', and
    /// ones on practices of their teams.
    func loadLocations() async throws -> [CoachLocation] {
        let rows: [CoachLocation] = try await api().select("locations", ["select": CoachLocation.select, "archived_at": "is.null"])
        return rows.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func loadTeamLocationLinks() async throws -> [TeamLocationLink] {
        try await api().select("team_locations", ["select": "team_id,location_id"])
    }

    /// An organization's team gets an organization location when this coach may
    /// add one; otherwise it's the coach's own.
    func createLocation(name: String, teamId: String?, orgOnly: Bool) async throws -> CoachLocation {
        let api = try await api()
        func insert(_ owner: [String: Any]) async throws -> CoachLocation {
            let made: [CoachLocation] = try await api.insert("locations", owner.merging(["name": name]) { a, _ in a }, select: CoachLocation.select)
            guard let l = made.first else { throw LiveAPI.Failure(message: "The location wasn't saved.") }
            return l
        }
        guard let org = teamId.flatMap({ team($0) })?.organizationId else { return try await insert(["owner_user_id": userId]) }
        do {
            return try await insert(["organization_id": org])
        } catch where error.localizedDescription.contains("row-level security") {
            if orgOnly { throw LiveAPI.Failure(message: "Only an organization's director can add locations for its teams.") }
            return try await insert(["owner_user_id": userId])
        }
    }

    func createArea(locationId: String, name: String) async throws -> CoachLocation.Area {
        let made: [CoachLocation.Area] = try await api().insert("sublocations", ["location_id": locationId, "name": name], select: "id,name,archived_at")
        guard let a = made.first else { throw LiveAPI.Failure(message: "The area wasn't saved.") }
        return a
    }

    /// Row-level security answers a refused change with "no rows", not an
    /// error, so the change asks for the row back and checks.
    fileprivate func change(_ table: String, _ id: String, _ values: [String: Any]) async throws {
        struct Row: Decodable { let id: String }
        let rows: [Row] = try await api().update(table, filter: ["id": "eq.\(id)", "select": "id"], values: values)
        if rows.isEmpty { throw LiveAPI.Failure(message: "You can't change this location.") }
    }

    func archiveLocation(_ id: String) async throws {
        try await archive("locations", id)
    }

    fileprivate func archive(_ table: String, _ id: String) async throws {
        try await change(table, id, ["archived_at": ISO8601DateFormatter().string(from: Date())])
    }

    fileprivate func setAvailable(_ id: String, _ on: Bool) async throws {
        try await api().call("set_location_team_availability", ["p_location_id": id, "p_available": on])
    }
}

// MARK: - Library > Locations

@MainActor
final class LocationsModel: ObservableObject {
    /// This coach's own, as on the website's Library.
    @Published var locations: [CoachLocation]?
    @Published var error: String?

    func load(_ store: AppStore) async {
        do {
            locations = try await store.loadLocations().filter { $0.ownerUserId?.lowercased() == store.userId }
            error = nil
        } catch { self.error = libraryErrorMessage(error) }
    }
}

struct LocationsView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var model: LocationsModel
    let query: String
    @State private var adding = false
    @State private var editing: CoachLocation?

    private var shown: [CoachLocation] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return (model.locations ?? []).filter { l in
            q.isEmpty || l.name.localizedCaseInsensitiveContains(q) || l.areas.contains { $0.name.localizedCaseInsensitiveContains(q) }
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                HStack {
                    Spacer()
                    Button("+ Add location") { adding = true }.buttonStyle(.ropSmall)
                }
                if let e = model.error { Card { Text(e).font(.barlow(15)).foregroundStyle(ROP.danger) } }
                if model.locations == nil && model.error == nil {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                } else if model.locations != nil && shown.isEmpty {
                    Card {
                        EmptyState(icon: "mappin.and.ellipse", title: query.isEmpty ? "No locations yet" : "No matches",
                                   message: query.isEmpty ? "Add the fields and gyms you practice at, then pick one when you plan a practice."
                                       : "No locations match \"\(query)\".")
                    }
                }
                ForEach(shown) { l in
                    Button { editing = l } label: { LocationRow(location: l) }
                        .buttonStyle(.plain)
                        .accessibilityHint("Edits this location")
                }
            }
            .padding(16)
        }
        .refreshable { await model.load(store) }
        .task { await model.load(store) }
        .sheet(isPresented: $adding) {
            LocationEditor(store: store, location: nil) { saved in model.locations = (model.locations ?? []).with(saved) }
        }
        .sheet(item: $editing) { l in
            LocationEditor(store: store, location: l) { saved in
                model.locations = (model.locations ?? []).with(saved)
            } onDeleted: {
                model.locations?.removeAll { $0.id == l.id }
            }
        }
    }
}

private extension Array where Element == CoachLocation {
    func with(_ l: CoachLocation) -> [CoachLocation] { var out = self; out.upsert(l); return out }
}

private struct LocationRow: View {
    let location: CoachLocation

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                Text(location.name).font(.condensed(19, .bold)).foregroundStyle(ROP.ink)
                if location.areas.isEmpty {
                    Text("No areas yet").font(.barlow(14)).foregroundStyle(ROP.textMuted)
                } else {
                    TagChips(names: location.areas.map(\.name))
                }
                let shared = location.availableToTeamPlanners == true
                Label(shared ? "Available to your planners" : "Only you can pick it", systemImage: shared ? "person.2.fill" : "lock.fill")
                    .font(.barlow(13, .semibold)).foregroundStyle(shared ? ROP.field : ROP.textMuted)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(ROP.textDim).accessibilityHidden(true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ROP.surface, in: RoundedRectangle(cornerRadius: ROP.radiusLarge))
        .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).stroke(ROP.border, lineWidth: 1))
        .contentShape(Rectangle())
    }
}

// MARK: - Editor

struct LocationEditor: View {
    @ObservedObject var store: AppStore
    /// Set when adding from a team's screen: decides who owns the new location.
    var teamId: String?
    /// Only an organization location will do for an organization's team.
    var orgOnly = false
    var onSaved: (CoachLocation) -> Void
    var onDeleted: () -> Void
    @Environment(\.dismiss) private var dismiss

    private struct AreaDraft: Identifiable {
        let id = UUID()
        var savedId: String?
        var savedName = ""
        var name = ""
    }

    /// What the server has. Kept current as each part saves, so trying again
    /// after a lost connection never adds anything twice.
    @State private var saved: CoachLocation?
    @State private var name: String
    @State private var areas: [AreaDraft]
    @State private var available: Bool
    @State private var saving = false
    @State private var confirmDelete = false
    @State private var error: String?
    /// The area being typed.
    @State private var line: Int?
    @State private var carry = StepField.Carry()

    init(store: AppStore, location: CoachLocation?, teamId: String? = nil, orgOnly: Bool = false,
         onSaved: @escaping (CoachLocation) -> Void, onDeleted: @escaping () -> Void = {}) {
        self.store = store
        self.teamId = teamId
        self.orgOnly = orgOnly
        self.onSaved = onSaved
        self.onDeleted = onDeleted
        isNew = location == nil
        _saved = State(initialValue: location)
        _name = State(initialValue: location?.name ?? "")
        _areas = State(initialValue: (location?.areas ?? []).map { AreaDraft(savedId: $0.id, savedName: $0.name, name: $0.name) })
        _available = State(initialValue: location?.availableToTeamPlanners ?? false)
    }
    private let isNew: Bool

    /// The coach's own: an organization's locations are already for everyone in it.
    private var personal: Bool {
        if let saved { return saved.organizationId == nil }
        return !orgOnly && teamId.flatMap { store.team($0) }?.organizationId == nil
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Two areas with the same name can't be told apart in a practice.
    private var duplicate: String? {
        var seen = Set<String>()
        for a in areas {
            let n = a.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !n.isEmpty, !seen.insert(n.lowercased()).inserted { return n }
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            List {
                ROPSection("Name") {
                    TextField("e.g. Eastside Park", text: $name)
                }
                ROPSection {
                    ForEach(Array(areas.enumerated()), id: \.element.id) { i, a in
                        HStack {
                            StepField(prompt: "e.g. Field 2",
                                      text: Binding(get: { areas.first { $0.id == a.id }?.name ?? "" },
                                                    set: { n in if let j = areas.firstIndex(where: { $0.id == a.id }) { areas[j].name = n } }),
                                      index: i, cursor: $line, carry: carry) { next(after: i) }
                                .frame(minHeight: 44)
                            Button { Keyboard.dismiss(); line = nil; areas.removeAll { $0.id == a.id } } label: {
                                Image(systemName: "xmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(ROP.textDim)
                                    .frame(width: 44, height: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove \(a.name.nilIfBlank ?? "area")")
                        }
                    }
                    Button {
                        areas.append(AreaDraft())
                        line = areas.count - 1
                    } label: { Label("Add an area", systemImage: "plus") }
                } header: { SectionLabel("Areas (optional)") } footer: {
                    if let duplicate {
                        Text("\"\(duplicate)\" is listed twice. Give each area its own name.").foregroundStyle(ROP.caution)
                    } else {
                        Text("Fields, courts or cages here. Pick one for each activity or station when you plan.")
                    }
                }
                if personal {
                    ROPSection {
                        Toggle("Available to your planners", isOn: $available)
                    } footer: {
                        Text(available ? "Coaches who build practices for you can pick this location." : "Only you can pick this location. Turn this on so coaches who build practices for you can too.")
                    }
                }
                if let error { ROPSection { Text(error).foregroundStyle(ROP.danger) } }
                if !isNew {
                    ROPSection { Button("Delete location", role: .destructive) { confirmDelete = true } }
                }
            }
            .ropForm()
            .ropInlineTitle(isNew ? "Add location" : "Edit location")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // A half-saved new location still belongs in the list behind.
                    Button("Cancel") { if let saved, isNew { onSaved(saved) }; dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Saving…" : "Save") { save() }
                        .fontWeight(.bold)
                        .disabled(saving || trimmed.isEmpty || duplicate != nil)
                }
            }
            .confirmationDialog("Delete \(saved?.name ?? "this location")?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete location", role: .destructive) { delete() }
            } message: {
                Text("Removes it and its areas from your lists. Practices already planned there keep the name. This can't be undone.")
            }
        }
        .tint(ROP.field)
        .interactiveDismissDisabled(saving || (isNew && saved != nil))
    }

    /// Return opens the next line; on an empty one it finishes.
    private func next(after i: Int) {
        guard areas.indices.contains(i), areas[i].name.nilIfBlank != nil else { Keyboard.dismiss(); return }
        if !(areas.indices.contains(i + 1) && areas[i + 1].name.nilIfBlank == nil) { areas.insert(AreaDraft(), at: i + 1) }
        line = i + 1
    }

    private func save() {
        Keyboard.dismiss()
        saving = true; error = nil
        Task {
            do {
                try await write()
                if let saved { onSaved(saved) }
                dismiss()
            } catch { self.error = libraryErrorMessage(error) }
            saving = false
        }
    }

    private func write() async throws {
        if saved == nil { saved = try await store.createLocation(name: trimmed, teamId: teamId, orgOnly: orgOnly) }
        guard let id = saved?.id else { return }
        if saved?.name != trimmed {
            try await store.change("locations", id, ["name": trimmed])
            saved?.name = trimmed
        }
        // Removed ones first, then renames and additions. A cleared name removes the area.
        let kept = Set(areas.filter { $0.name.nilIfBlank != nil }.compactMap(\.savedId))
        for a in saved?.areas ?? [] where !kept.contains(a.id) {
            try await store.archive("sublocations", a.id)
            saved?.sublocations?.removeAll { $0.id == a.id }
        }
        areas.removeAll { $0.name.nilIfBlank == nil }
        for i in areas.indices {
            let n = areas[i].name.trimmingCharacters(in: .whitespacesAndNewlines)
            if let areaId = areas[i].savedId {
                guard n != areas[i].savedName else { continue }
                try await store.change("sublocations", areaId, ["name": n])
                if let j = saved?.sublocations?.firstIndex(where: { $0.id == areaId }) { saved?.sublocations?[j].name = n }
            } else {
                let made = try await store.createArea(locationId: id, name: n)
                areas[i].savedId = made.id
                saved?.sublocations = (saved?.sublocations ?? []) + [made]
            }
            areas[i].savedName = n
        }
        if personal, available != (saved?.availableToTeamPlanners ?? false) {
            try await store.setAvailable(id, available)
            saved?.availableToTeamPlanners = available
        }
    }

    private func delete() {
        guard let id = saved?.id else { return }
        saving = true; error = nil
        Task {
            do {
                try await store.archiveLocation(id)
                onDeleted()
                dismiss()
            } catch { self.error = libraryErrorMessage(error) }
            saving = false
        }
    }
}

// MARK: - Pickers in the Builder

/// Which part of the practice's location an activity or station uses.
struct AreaPicker: View {
    let location: CoachLocation
    @Binding var areaId: String?
    @Binding var areaName: String?
    /// Nil when this coach can't add areas here.
    var onAdd: ((String) async throws -> CoachLocation.Area)?
    var compact = false
    @State private var naming = false
    @State private var newName = ""
    @State private var error: String?

    private var current: String {
        location.areas.first { $0.id == areaId }?.name ?? areaName?.nilIfBlank ?? "Any"
    }

    var body: some View {
        if !location.areas.isEmpty || onAdd != nil || areaName?.nilIfBlank != nil {
            HStack {
                Text("Area").foregroundStyle(ROP.ink)
                Spacer()
                Menu {
                    Button { areaId = nil; areaName = nil } label: { item("Any", on: areaId == nil && areaName == nil) }
                    ForEach(location.areas) { a in
                        Button { areaId = a.id; areaName = a.name } label: { item(a.name, on: a.id == areaId) }
                    }
                    if onAdd != nil {
                        Divider()
                        Button { newName = ""; naming = true } label: { Label("Add an area…", systemImage: "plus") }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(current).lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(ROP.field)
                    .font(.body)   // as the system picker beside it draws its value
                    .frame(minHeight: compact ? 32 : 28)
                }
                .accessibilityLabel("Area, \(current)")
            }
            .font(compact ? .barlow(14) : .body)
            .alert("Add an area to \(location.name)", isPresented: $naming) {
                TextField("e.g. Field 2", text: $newName)
                Button("Cancel", role: .cancel) {}
                Button("Add") { add() }
            } message: {
                if !location.areas.isEmpty { Text("Already here: \(location.areas.map(\.name).joined(separator: ", "))") }
            }
            if let error { Text(error).font(.barlow(13)).foregroundStyle(ROP.danger) }
        }
    }

    @ViewBuilder private func item(_ title: String, on: Bool) -> some View {
        if on { Label(title, systemImage: "checkmark") } else { Text(title) }
    }

    private func add() {
        let n = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, let onAdd else { return }
        // Typing one that's already here just picks it.
        if let same = location.areas.first(where: { $0.name.caseInsensitiveCompare(n) == .orderedSame }) {
            areaId = same.id; areaName = same.name
            return
        }
        error = nil
        Task {
            do {
                let a = try await onAdd(n)
                areaId = a.id; areaName = a.name
            } catch { self.error = "Couldn't add the area. \(libraryErrorMessage(error))" }
        }
    }
}
