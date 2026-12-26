import SwiftUI

// Equipment: what a coach owns, in two kinds. Team equipment is what the
// coach brings (cones, a ball rack); player gear is what players bring
// (gloves, a helmet). Library > Equipment shows all of it; a team's Equipment
// tab shows what fits that team's sport. Same screen, same editor.

struct CoachAsset: Decodable, Identifiable, Hashable {
    struct Place: Decodable, Hashable { let locationId: String }
    let id: String
    var name: String
    let type: String          // team_equipment | player_gear
    var sport: String?
    var availableToTeamPlanners: Bool?
    var assetLocations: [Place]?

    static let select = "id,name,type,sport,available_to_team_planners,asset_locations(location_id)"

    var sportName: String { sport?.nilIfBlank ?? "General" }
    /// Where it's kept. Empty means it goes everywhere.
    var locationIds: [String] { (assetLocations ?? []).map(\.locationId) }
}

enum AssetKind: String, CaseIterable {
    case team = "team_equipment", gear = "player_gear"
    var label: String { self == .team ? "Team equipment" : "Player gear" }
}

extension AppStore {
    /// This coach's own equipment. `acquired = false` marks something a copied
    /// drill calls for that the coach said they don't have, so it isn't listed.
    func loadEquipment() async throws -> [CoachAsset] {
        try await api().select("assets", [
            "select": CoachAsset.select, "owner_user_id": "eq.\(userId)", "archived_at": "is.null", "acquired": "is.true"])
    }

    func changeAsset(_ id: String, _ values: [String: Any]) async throws {
        struct Row: Decodable { let id: String }
        // A refused change comes back as "no rows", not an error.
        let rows: [Row] = try await api().update("assets", filter: ["id": "eq.\(id)", "select": "id"], values: values)
        if rows.isEmpty { throw LiveAPI.Failure(message: "You can't change this item.") }
    }

    fileprivate func addAssetPlace(_ id: String, _ locationId: String) async throws {
        try await api().insertRows("asset_locations", [["asset_id": id, "location_id": locationId]])
    }

    fileprivate func removeAssetPlace(_ id: String, _ locationId: String) async throws {
        try await api().delete("asset_locations", filter: ["asset_id": "eq.\(id)", "location_id": "eq.\(locationId)"])
    }

    fileprivate func setAssetAvailable(_ id: String, _ on: Bool) async throws {
        try await api().call("set_asset_team_availability", ["p_asset_id": id, "p_available": on])
    }
}

// MARK: - List

@MainActor
final class EquipmentModel: ObservableObject {
    @Published var assets: [CoachAsset]?
    /// The coach's own locations. Nil when they couldn't be loaded, so nothing
    /// is shown or saved about where things are kept.
    @Published var locations: [CoachLocation]?
    @Published var error: String?

    func load(_ store: AppStore) async {
        async let places = store.loadLocations()
        do {
            assets = try await store.loadEquipment()
            error = nil
        } catch { self.error = libraryErrorMessage(error) }
        if let l = try? await places { locations = l.filter { $0.ownerUserId?.lowercased() == store.userId } }
    }

    func upsert(_ a: CoachAsset) {
        var all = assets ?? []
        if let i = all.firstIndex(where: { $0.id == a.id }) { all[i] = a } else { all.append(a) }
        assets = all
    }
}

struct EquipmentView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var model: EquipmentModel
    /// On a team's screen: only that sport and General.
    var teamSport: String?
    var query = ""
    @State private var kind: AssetKind = .team
    @State private var adding = false
    @State private var editing: CoachAsset?

    private var inScope: [CoachAsset] {
        (model.assets ?? []).filter { teamSport == nil || $0.sportName == teamSport || $0.sportName == "General" }
    }

    private func items(_ k: AssetKind) -> [CoachAsset] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return inScope.filter { $0.type == k.rawValue && (q.isEmpty || $0.name.localizedCaseInsensitiveContains(q)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func label(_ k: AssetKind) -> String {
        model.assets == nil ? k.label : "\(k.label) (\(items(k).count))"
    }

    var body: some View {
        let shown = items(kind)
        let bySport = Dictionary(grouping: shown, by: \.sportName)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                ROPSegmented(items: AssetKind.allCases.map { ($0, label($0)) }, selection: $kind)
                HStack {
                    Spacer()
                    Button(kind == .team ? "+ Add equipment" : "+ Add gear") { adding = true }.buttonStyle(.ropSmall)
                }
                .padding(.top, 4)
                if let e = model.error { Card { Text(e).font(.barlow(15)).foregroundStyle(ROP.danger) } }
                if model.assets == nil && model.error == nil {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                } else if model.assets != nil && shown.isEmpty {
                    Card { empty }
                }
                ForEach(bySport.keys.sorted(), id: \.self) { sport in
                    if bySport.count > 1 || teamSport == nil { SectionLabel(sport, color: ROP.fieldAccent).padding(.top, 4) }
                    ForEach(bySport[sport] ?? []) { a in
                        Button { editing = a } label: { AssetRow(asset: a, places: places(a)) }
                            .buttonStyle(.plain)
                            .accessibilityHint("Edits this item")
                            // An item that changes sport moves group, and the lazy
                            // stack would otherwise carry its old label along.
                            .id(a)
                    }
                }
            }
            .padding(16)
        }
        .refreshable { await model.load(store) }
        .task { await model.load(store) }
        .sheet(isPresented: $adding) {
            AssetEditor(store: store, asset: nil, kind: kind, teamSport: teamSport, existing: model.assets ?? [], locations: model.locations, onSaved: saved)
        }
        .sheet(item: $editing) { a in
            AssetEditor(store: store, asset: a, kind: kind, teamSport: nil, existing: model.assets ?? [], locations: model.locations, onSaved: saved) {
                model.assets?.removeAll { $0.id == a.id }
                Task { await store.refreshLibrary() }
            }
        }
    }

    private var empty: EmptyState {
        if !query.trimmingCharacters(in: .whitespaces).isEmpty {
            return EmptyState(icon: "magnifyingglass", title: "No matches", message: "Nothing here matches \"\(query)\".")
        }
        return kind == .team
            ? EmptyState(icon: "shippingbox", title: "You have no team equipment yet", message: "Add what you bring to practice, like cones or a ball rack, then pick it on your drills.")
            : EmptyState(icon: "shippingbox", title: "You have no player gear yet", message: "Add what players should bring, like gloves or a helmet, then pick it on your drills.")
    }

    private func places(_ a: CoachAsset) -> [String] {
        (model.locations ?? []).filter { a.locationIds.contains($0.id) }.map(\.name)
    }

    /// The drill editor's equipment pickers read the library's copy.
    private func saved(_ a: CoachAsset) {
        model.upsert(a)
        Task { await store.refreshLibrary() }
    }
}

private struct AssetRow: View {
    let asset: CoachAsset
    let places: [String]

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(asset.name).font(.barlow(17, .semibold)).foregroundStyle(ROP.ink)
                if !places.isEmpty {
                    Label(places.joined(separator: ", "), systemImage: "mappin.and.ellipse")
                        .font(.barlow(14)).foregroundStyle(ROP.textMuted)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(ROP.textDim).accessibilityHidden(true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .background(ROP.surface, in: RoundedRectangle(cornerRadius: ROP.radiusLarge))
        .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).stroke(ROP.border, lineWidth: 1))
        .contentShape(Rectangle())
    }
}

// MARK: - Editor

struct AssetEditor: View {
    @ObservedObject var store: AppStore
    let kind: AssetKind
    let existing: [CoachAsset]
    let locations: [CoachLocation]?
    var onSaved: (CoachAsset) -> Void
    var onDeleted: () -> Void
    @Environment(\.dismiss) private var dismiss

    private let isNew: Bool
    private let sports: [String]
    /// What the server has, kept current as each part saves, so trying again
    /// after a lost connection never adds anything twice.
    @State private var saved: CoachAsset?
    @State private var name: String
    @State private var sport: String
    @State private var places: Set<String>
    @State private var available: Bool
    @State private var saving = false
    @State private var confirmDelete = false
    @State private var error: String?

    init(store: AppStore, asset: CoachAsset?, kind: AssetKind, teamSport: String?, existing: [CoachAsset], locations: [CoachLocation]?,
         onSaved: @escaping (CoachAsset) -> Void, onDeleted: @escaping () -> Void = {}) {
        self.store = store
        self.kind = kind
        self.existing = existing
        self.locations = locations
        self.onSaved = onSaved
        self.onDeleted = onDeleted
        isNew = asset == nil
        let teamSports = Set(store.data.teams.compactMap { $0.sport?.nilIfBlank })
        let start = asset?.sportName ?? teamSport ?? (teamSports.count == 1 ? teamSports.first! : "General")
        // Added from a team: only what that team's list will show.
        var choices = teamSport.map { orderedUnique([$0, "General"]) } ?? Sports.ordered(teams: store.data.teams)
        if !choices.contains(start) { choices.insert(start, at: 0) }
        sports = choices
        _saved = State(initialValue: asset)
        _name = State(initialValue: asset?.name ?? "")
        _sport = State(initialValue: start)
        _places = State(initialValue: Set(asset?.locationIds ?? []))
        _available = State(initialValue: asset?.availableToTeamPlanners ?? false)
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var alreadyHave: Bool {
        existing.contains { $0.id != saved?.id && $0.type == kind.rawValue && $0.sportName == sport
            && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }
    }

    var body: some View {
        NavigationStack {
            List {
                ROPSection {
                    TextField(kind == .team ? "e.g. Ball rack" : "e.g. Batting helmet", text: $name)
                    Picker("Sport", selection: $sport) {
                        ForEach(sports, id: \.self) { Text($0).tag($0) }
                    }
                } header: { SectionLabel("Name and sport") } footer: {
                    if alreadyHave {
                        Text("You already have \"\(trimmed)\" for this sport.").foregroundStyle(ROP.caution)
                    } else {
                        Text("General shows for every sport.")
                    }
                }
                if let locations, !locations.isEmpty {
                    ROPSection {
                        ForEach(locations) { l in
                            let on = places.contains(l.id)
                            Button { if on { places.remove(l.id) } else { places.insert(l.id) } } label: {
                                HStack {
                                    Text(l.name).foregroundStyle(ROP.ink)
                                    Spacer()
                                    if on { Image(systemName: "checkmark").foregroundStyle(ROP.field) }
                                }
                            }
                            .accessibilityAddTraits(on ? .isSelected : [])
                        }
                    } header: { SectionLabel("Only at (optional)") } footer: {
                        Text("Pick where it stays. Leave them all off if it goes everywhere with you.")
                    }
                }
                if !isNew {
                    ROPSection {
                        Toggle("Available to your planners", isOn: $available)
                    } footer: {
                        Text("Lets a coach who builds practices for you use this when they plan, and add it to their own drills.")
                    }
                }
                if let error { ROPSection { Text(error).foregroundStyle(ROP.danger) } }
                if !isNew {
                    ROPSection { Button("Delete", role: .destructive) { confirmDelete = true } }
                }
            }
            .ropForm()
            .ropInlineTitle("\(isNew ? "Add" : "Edit") \(kind == .team ? "equipment" : "gear")")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // A half-saved new item still belongs in the list behind.
                    Button("Cancel") { if let saved, isNew { onSaved(saved) }; dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Saving…" : "Save") { save() }
                        .fontWeight(.bold)
                        .disabled(saving || trimmed.isEmpty)
                }
            }
            .confirmationDialog("Delete \(saved?.name ?? "this item")?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { delete() }
            } message: {
                Text("Removes it from your equipment. Drills and practices that already use it keep it. This can't be undone.")
            }
        }
        .tint(ROP.field)
        .interactiveDismissDisabled(saving || (isNew && saved != nil))
    }

    private func save() {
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
        if saved == nil {
            let made = try await store.createAsset(name: trimmed, type: kind.rawValue, sport: sport)
            saved = CoachAsset(id: made.id, name: made.name, type: made.type, sport: made.sport)
        }
        guard let id = saved?.id else { return }
        if saved?.name != trimmed || saved?.sportName != sport {
            try await store.changeAsset(id, ["name": trimmed, "sport": sport])
            saved?.name = trimmed
            saved?.sport = sport
        }
        // Without the list there was nothing to choose from, so nothing changes.
        // A place that has since been deleted is dropped with the rest.
        if let locations {
            let want = places.intersection(locations.map(\.id))
            let have = Set(saved?.locationIds ?? [])
            for l in want.subtracting(have) {
                try await store.addAssetPlace(id, l)
                saved?.assetLocations = (saved?.assetLocations ?? []) + [.init(locationId: l)]
            }
            for l in have.subtracting(want) {
                try await store.removeAssetPlace(id, l)
                saved?.assetLocations?.removeAll { $0.locationId == l }
            }
        }
        if !isNew, available != (saved?.availableToTeamPlanners ?? false) {
            try await store.setAssetAvailable(id, available)
            saved?.availableToTeamPlanners = available
        }
    }

    private func delete() {
        guard let id = saved?.id else { return }
        saving = true; error = nil
        Task {
            do {
                try await store.changeAsset(id, ["archived_at": ISO8601DateFormatter().string(from: Date())])
                onDeleted()
                dismiss()
            } catch { self.error = libraryErrorMessage(error) }
            saving = false
        }
    }
}
