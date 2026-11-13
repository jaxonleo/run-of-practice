import SwiftUI

// Add / edit a drill: the website's drill form (DrillForm in
// NewLibraryScreen.jsx). Saving is one atomic RPC for the row, its
// equipment and its skill tags; privacy and org sharing follow.

enum Sports {
    static let all = ["Basketball", "Soccer", "Baseball", "Lacrosse", "Football", "Softball",
                      "Volleyball", "Hockey", "Tennis", "Swimming", "General", "Other"]

    /// My teams' sports first, then the rest.
    static func ordered(teams: [Team]) -> [String] {
        let mine = teams.compactMap(\.sport).filter { !$0.isEmpty }
        var seen = Set<String>(), out: [String] = []
        for s in mine + all where !seen.contains(s) { seen.insert(s); out.append(s) }
        return out
    }
}

struct DrillEditor: View {
    @ObservedObject var store: AppStore
    /// nil to add a new drill.
    let drill: Drill?
    var onDeleted: () -> Void = {}

    @State private var form: DrillForm
    @State private var saving = false
    @State private var error: String?
    @State private var confirmDelete = false
    @Environment(\.dismiss) private var dismiss

    init(store: AppStore, drill: Drill?, sport: String? = nil, onDeleted: @escaping () -> Void = {}) {
        self.store = store
        self.drill = drill
        self.onDeleted = onDeleted
        let defaultSport = sport ?? store.data.teams.first?.sport ?? "Basketball"
        _form = State(initialValue: drill.map(DrillForm.init) ?? DrillForm(sport: defaultSport))
    }

    private var lib: LibraryData { store.data.library }
    private var canSave: Bool { !form.name.trimmingCharacters(in: .whitespaces).isEmpty && !saving }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Drill name", text: $form.name)
                        .font(.condensed(20, .bold))
                    Picker("Sport", selection: $form.sport) {
                        ForEach(Sports.ordered(teams: store.data.teams), id: \.self) { Text($0).tag($0) }
                    }
                    Stepper(value: $form.duration, in: 1...120) {
                        HStack { Text("Duration"); Spacer(); Text("\(form.duration) min").font(.mono(15)).foregroundStyle(ROP.field) }
                    }
                }
                Section("Description") {
                    TextField("What players do", text: $form.description, axis: .vertical).lineLimit(3...8)
                }
                Section("Coaching focus") {
                    TextField("What you're watching for", text: $form.coachingPoints, axis: .vertical).lineLimit(2...8)
                }
                Section("Grouping") {
                    Picker("Grouping", selection: $form.grouping) {
                        Text("Whole team").tag("whole")
                        Text("Partners").tag("partners")
                        Text("Groups").tag("groups")
                    }
                    .pickerStyle(.segmented)
                    if form.grouping == "groups" {
                        Stepper("\(form.numGroups) groups", value: $form.numGroups, in: 2...6)
                    }
                }
                Section("Needs") {
                    NavigationLink {
                        AssetPicker(store: store, type: "team_equipment", sport: form.sport, selected: $form.equipmentIds)
                    } label: {
                        pickerRow("Team equipment", names(form.equipmentIds, gear: false))
                    }
                    NavigationLink {
                        AssetPicker(store: store, type: "player_gear", sport: form.sport, selected: $form.equipmentIds)
                    } label: {
                        pickerRow("Player gear", names(form.equipmentIds, gear: true))
                    }
                }
                Section("Skill tags") {
                    NavigationLink {
                        SkillTagPicker(store: store, sport: form.sport, selected: $form.skillTagIds)
                    } label: {
                        pickerRow("Skill tags", form.skillTagIds.compactMap { id in lib.tags.first { $0.id == id }?.name })
                    }
                }
                Section {
                    Toggle("Private", isOn: $form.isPrivate)
                } footer: {
                    Text("Private drills are hidden from coaches you share your library with.")
                }
                if !lib.myOrgs.isEmpty {
                    Section("Share with") {
                        ForEach(lib.myOrgs, id: \.id) { org in
                            Toggle(org.name ?? "Organization", isOn: Binding(
                                get: { form.sharedOrgIds.contains(org.id) },
                                set: { on in
                                    form.sharedOrgIds.removeAll { $0 == org.id }
                                    if on { form.sharedOrgIds.append(org.id) }
                                }))
                        }
                    }
                }
                if drill != nil {
                    Section {
                        Button("Delete drill", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(ROP.canvas)
            .navigationTitle(drill == nil ? "Add drill" : "Edit drill")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView() } else { Button("Save") { save() }.fontWeight(.semibold).disabled(!canSave) }
                }
            }
            .alert("Couldn't save", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(error ?? "") }
            .confirmationDialog("Delete \(form.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete drill", role: .destructive) { delete() }
            } message: {
                Text("It leaves your library. Practices that already used it keep their copy.")
            }
        }
        .interactiveDismissDisabled(saving)
    }

    private func names(_ ids: [String], gear: Bool) -> [String] {
        ids.compactMap { id in lib.assets.first { $0.id == id && $0.isGear == gear }?.name }
    }

    private func pickerRow(_ title: String, _ values: [String]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(values.isEmpty ? "None" : values.joined(separator: ", "))
                .font(.barlow(14)).foregroundStyle(values.isEmpty ? ROP.textDim : ROP.field).lineLimit(2)
        }
    }

    private func save() {
        saving = true
        Task {
            do {
                try await store.saveDrill(id: drill?.id, form: form, original: drill)
                dismiss()
            } catch {
                self.error = libraryErrorMessage(error)
            }
            saving = false
        }
    }

    private func delete() {
        guard let id = drill?.id else { return }
        saving = true
        Task {
            do {
                try await store.archiveDrill(id)
                dismiss()
                onDeleted()
            } catch {
                self.error = libraryErrorMessage(error)
            }
            saving = false
        }
    }
}

/// Pick my equipment (or gear) for a drill: mine of that type, for the
/// drill's sport or General, with a new item added inline.
struct AssetPicker: View {
    @ObservedObject var store: AppStore
    let type: String
    let sport: String
    @Binding var selected: [String]
    @State private var newName = ""
    @State private var adding = false
    @State private var error: String?

    private var options: [Asset] {
        let me = store.userId
        return store.data.library.assets
            .filter { $0.type == type && $0.ownerUserId?.lowercased() == me && ($0.sport == nil || $0.sport == sport || $0.sport == "General") }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        List {
            Section {
                HStack {
                    TextField(type == "player_gear" ? "New gear (e.g. Gloves)" : "New equipment (e.g. Cones)", text: $newName)
                        .onSubmit(add)
                    if adding { ProgressView() } else {
                        Button("Add", action: add).disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                if let error { Text(error).font(.barlow(14)).foregroundStyle(ROP.danger) }
            }
            Section {
                if options.isEmpty {
                    Text("Nothing here yet. Add one above.").foregroundStyle(ROP.textDim)
                }
                ForEach(options) { a in
                    Button { toggle(a.id) } label: {
                        HStack {
                            Text(a.name).foregroundStyle(ROP.ink)
                            Spacer()
                            if selected.contains(a.id) { Image(systemName: "checkmark").foregroundStyle(ROP.field) }
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(ROP.canvas)
        .navigationTitle(type == "player_gear" ? "Player gear" : "Team equipment")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func toggle(_ id: String) {
        if let i = selected.firstIndex(of: id) { selected.remove(at: i) } else { selected.append(id) }
    }

    private func add() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !adding else { return }
        if let existing = options.first(where: { $0.name.lowercased() == name.lowercased() }) {
            if !selected.contains(existing.id) { selected.append(existing.id) }
            newName = ""; return
        }
        adding = true; error = nil
        Task {
            do {
                let a = try await store.createAsset(name: name, type: type, sport: sport)
                await store.refreshLibrary()
                selected.append(a.id)
                newName = ""
            } catch {
                self.error = libraryErrorMessage(error)
            }
            adding = false
        }
    }
}

/// Skill tags for a sport, by category: global tags and my own, with search
/// and a new tag added into any category.
struct SkillTagPicker: View {
    @ObservedObject var store: AppStore
    let sport: String
    @Binding var selected: [String]
    @State private var query = ""
    @State private var addingTo: SkillCategory?
    @State private var newTag = ""
    @State private var error: String?

    private var lib: LibraryData { store.data.library }
    private var categories: [SkillCategory] {
        lib.categories.filter { ($0.sport ?? "").lowercased() == sport.lowercased() }
            .sorted { ($0.sortOrder ?? 0, $0.name) < ($1.sortOrder ?? 0, $1.name) }
    }
    private func tags(_ cat: SkillCategory) -> [SkillTag] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return lib.tags.filter { t in
            t.categoryId == cat.id && (t.scope == "global" || t.ownerUserId?.lowercased() == store.userId)
                && (q.isEmpty || t.name.localizedCaseInsensitiveContains(q))
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        List {
            if categories.isEmpty {
                Text("There are no skill categories for \(sport) yet.").foregroundStyle(ROP.textDim)
            }
            if let error { Text(error).font(.barlow(14)).foregroundStyle(ROP.danger) }
            ForEach(categories) { cat in
                let list = tags(cat)
                if !list.isEmpty || query.isEmpty {
                    Section {
                        ForEach(list) { t in
                            Button { toggle(t.id) } label: {
                                HStack {
                                    Text(t.name).foregroundStyle(ROP.ink)
                                    if t.scope != "global" { Text("Mine").font(.barlow(12)).foregroundStyle(ROP.textDim) }
                                    Spacer()
                                    if selected.contains(t.id) { Image(systemName: "checkmark").foregroundStyle(ROP.field) }
                                }
                            }
                        }
                        Button { newTag = ""; addingTo = cat } label: {
                            Label("New tag in \(cat.name)", systemImage: "plus").font(.barlow(15))
                        }
                    } header: { Text(cat.name) }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(ROP.canvas)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search skill tags")
        .navigationTitle("Skill tags (\(selected.count))")
        .navigationBarTitleDisplayMode(.inline)
        .alert("New tag in \(addingTo?.name ?? "")", isPresented: Binding(get: { addingTo != nil }, set: { if !$0 { addingTo = nil } })) {
            TextField("Tag name", text: $newTag)
            Button("Add") { if let c = addingTo { add(c) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func toggle(_ id: String) {
        if let i = selected.firstIndex(of: id) { selected.remove(at: i) } else { selected.append(id) }
    }

    private func add(_ cat: SkillCategory) {
        let name = newTag.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        if let existing = lib.tags.first(where: { $0.categoryId == cat.id && $0.name.lowercased() == name.lowercased() }) {
            if !selected.contains(existing.id) { selected.append(existing.id) }
            return
        }
        Task {
            do {
                let t = try await store.createSkillTag(categoryId: cat.id, name: name)
                await store.refreshLibrary()
                selected.append(t.id)
            } catch {
                self.error = libraryErrorMessage(error)
            }
        }
    }
}
