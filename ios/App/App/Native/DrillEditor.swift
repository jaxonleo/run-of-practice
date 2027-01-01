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
    @State private var taggingSkills = false
    @State private var asking = false
    private let original: DrillForm
    @Environment(\.dismiss) private var dismiss

    /// tagIds: skills a new drill starts with (they can be taken off).
    init(store: AppStore, drill: Drill?, sport: String? = nil, tagIds: [String] = [], onDeleted: @escaping () -> Void = {}) {
        self.store = store
        self.drill = drill
        self.onDeleted = onDeleted
        let defaultSport = sport ?? store.data.teams.first?.sport ?? "Basketball"
        var start = drill.map(DrillForm.init) ?? DrillForm(sport: defaultSport)
        if drill == nil { start.skillTagIds = tagIds }
        original = start
        _form = State(initialValue: start)
    }

    private var lib: LibraryData { store.data.library }
    private var canSave: Bool { !form.name.trimmingCharacters(in: .whitespaces).isEmpty && !saving }

    var body: some View {
        NavigationStack {
            List {
                ROPSection {
                    TextField("Drill name", text: $form.name)
                        .font(.condensed(20, .bold))
                }
                ROPSection("Description") {
                    TextField("What players do", text: $form.description, axis: .vertical).lineLimit(3...8)
                }
                ROPSection("Coaching focus") {
                    TextField("What you're watching for", text: $form.coachingPoints, axis: .vertical).lineLimit(2...8)
                }
                ROPSection {
                    MinutesField(title: "Duration", minutes: $form.duration, range: 1...120, hint: true)
                    Picker("Sport", selection: $form.sport) {
                        ForEach(Sports.ordered(teams: store.data.teams), id: \.self) { Text($0).tag($0) }
                    }
                }
                ROPSection("Skill tags") {
                    Button { Keyboard.dismiss(); taggingSkills = true } label: {
                        HStack {
                            let names = form.skillTagIds.compactMap { id in lib.tags.first { $0.id == id }?.name }
                            if names.isEmpty { Text("Pick the skills it works on").foregroundStyle(ROP.textMuted) } else { TagChips(names: names) }
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(ROP.textDim)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                MoreOptions(about: "Groups, equipment, sharing", set: optionsSet) {
                    ROPSection("Grouping") { GroupingPicker(whole: "Whole team", grouping: $form.grouping, numGroups: Binding(get: { form.numGroups }, set: { form.numGroups = $0 ?? 2 })) }
                    ROPSection("Needs") {
                        NavigationLink {
                            AssetPicker(store: store, type: "team_equipment", sport: form.sport, selected: $form.equipmentIds)
                        } label: { pickerRow("Team equipment", names(form.equipmentIds, gear: false)) }
                        NavigationLink {
                            AssetPicker(store: store, type: "player_gear", sport: form.sport, selected: $form.equipmentIds)
                        } label: { pickerRow("Player gear", names(form.equipmentIds, gear: true)) }
                    }
                    ROPSection {
                        Toggle("Private", isOn: $form.isPrivate)
                    } footer: {
                        Text("Private drills are hidden from coaches you share your library with.")
                    }
                    if !lib.myOrgs.isEmpty {
                        ROPSection("Share with") {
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
                }
                if drill != nil {
                    ROPSection {
                        Button("Delete drill", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .ropForm()
            .scrollDismissesKeyboard(.interactively)
            .navigationDestination(isPresented: $taggingSkills) { SkillTagPicker(store: store, sport: form.sport, selected: $form.skillTagIds) }
            .ropConfirm("Save this drill?", isPresented: $asking, ownCancel: true) {
                if canSave { Button("Save") { save() } }
                Button("Discard changes", role: .destructive) { dismiss() }
                Button("Keep editing", role: .cancel) {}
            } message: { Text("You have changes that aren't saved.") }
            .navigationTitle(drill == nil ? "Add drill" : "Edit drill")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { if form != original { asking = true } else { dismiss() } } }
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
        .interactiveDismissDisabled(saving || form != original)
    }

    private var optionsSet: [String] {
        let gear = names(form.equipmentIds, gear: false) + names(form.equipmentIds, gear: true)
        return [form.grouping == "partners" ? "Partners" : form.grouping == "groups" ? "\(form.numGroups) groups" : nil,
                gear.isEmpty ? nil : gear.joined(separator: ", "), form.isPrivate ? "Private" : nil,
                form.sharedOrgIds.isEmpty ? nil : "Shared"].compactMap { $0 }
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
            .filter { ($0.archivedAt == nil || selected.contains($0.id)) && $0.type == type && $0.ownerUserId?.lowercased() == me
                && ($0.sport == nil || $0.sport == sport || $0.sport == "General") }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        List {
            ROPSection {
                HStack {
                    TextField(type == "player_gear" ? "New gear (e.g. Gloves)" : "New equipment (e.g. Cones)", text: $newName)
                        .onSubmit(add)
                    if adding { ProgressView() } else {
                        Button("Add", action: add).disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                if let error { Text(error).font(.barlow(14)).foregroundStyle(ROP.danger) }
            }
            ROPSection {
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
        .ropForm()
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
