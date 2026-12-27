import SwiftUI

// Library > Templates: my practice templates, with their activities, total
// minutes and the skills they cover. A template's activities can be
// reordered, retimed, removed, and drills from My Library added.

@MainActor
final class TemplatesModel: ObservableObject {
    @Published var templates: [PracticeTemplate]?
    @Published var error: String?

    func load(_ store: AppStore) async {
        do { templates = try await store.loadTemplates(); error = nil } catch { self.error = libraryErrorMessage(error) }
    }
}

/// Skill categories a template's library drills cover, most-used first.
private func skillBreakdown(_ t: PracticeTemplate, _ lib: LibraryData) -> [(name: String, count: Int)] {
    var counts: [String: Int] = [:]
    let drillIds = t.activities.flatMap { a in [a.libraryActivityId].compactMap { $0 } + a.stations.compactMap(\.libraryActivityId) }
    for id in drillIds {
        guard let d = lib.drills.first(where: { $0.id == id }) else { continue }
        let cats = Set(d.skillTagIds.compactMap { tid in lib.tags.first { $0.id == tid }?.categoryId })
        for c in cats { counts[c, default: 0] += 1 }
    }
    return counts.map { key, n in (name: lib.categories.first { $0.id == key }?.name ?? "Skills", count: n) }
        .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
}

struct TemplatesView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var model: TemplatesModel
    let query: String
    @State private var creating = false
    @State private var newName = ""
    @State private var limitReached = false
    @State private var error: String?
    @State private var openId: String?

    private var shown: [PracticeTemplate] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return (model.templates ?? []).filter { q.isEmpty || $0.name.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                HStack {
                    Spacer()
                    Button("+ New template") { startCreate() }.buttonStyle(.ropSmall)
                }
                if limitReached {
                    Card { Text("Your plan's template limit is reached, so a new template can't be added.")
                        .font(.barlow(15)).foregroundStyle(ROP.inkSoft) }
                }
                if let e = model.error ?? error { Card { Text(e).font(.barlow(15)).foregroundStyle(ROP.danger) } }
                if model.templates == nil && model.error == nil {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                } else if shown.isEmpty {
                    Card {
                        EmptyState(icon: "doc.on.doc", title: query.isEmpty ? "No templates yet" : "No matches",
                                   message: query.isEmpty ? "Save a practice as a template from the Builder, or start one here."
                                       : "No templates match \"\(query)\".")
                    }
                }
                ForEach(shown) { t in
                    NavigationLink(value: TemplateRoute(id: t.id)) { TemplateRow(template: t, lib: store.data.library) }
                        .openRow(.template, t.id)
                        .buttonStyle(.plain)
                }
            }
            .padding(16)
        }
        .refreshable { await model.load(store) }
        .task { if model.templates == nil { await model.load(store) } }
        .alert("New template", isPresented: $creating) {
            TextField("Template name", text: $newName)
            Button("Create") { create() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func startCreate() {
        Task {
            limitReached = !(await store.canCreatePersonalTemplate())
            if !limitReached { newName = ""; creating = true }
        }
    }

    private func create() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        Task {
            do {
                _ = try await store.createTemplate(name: name, sport: store.data.teams.first?.sport ?? "General")
                await model.load(store)
            } catch { self.error = libraryErrorMessage(error) }
        }
    }
}

struct TemplateRoute: Hashable { let id: String }

struct TemplateRow: View {
    let template: PracticeTemplate
    let lib: LibraryData

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(template.name).font(.condensed(19, .bold)).foregroundStyle(ROP.ink)
                Spacer()
                Text("\(template.minutes) min").font(.mono(13, .medium)).foregroundStyle(ROP.field)
            }
            Text("\(template.sport ?? "General") · \(template.activities.count) activit\(template.activities.count == 1 ? "y" : "ies")")
                .font(.barlow(14)).foregroundStyle(ROP.textMuted)
            let skills = skillBreakdown(template, lib)
            if !skills.isEmpty { TagChips(names: skills.map { "\($0.name) \($0.count)" }, limit: 4) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ROP.surface, in: RoundedRectangle(cornerRadius: ROP.radiusLarge))
        .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).stroke(ROP.border, lineWidth: 1))
        .contentShape(Rectangle())
    }
}

struct TemplateDetailView: View {
    @ObservedObject var store: AppStore
    let templateId: String
    var onChange: () -> Void = {}
    @State private var template: PracticeTemplate?
    @State private var activities: [PracticeTemplate.Activity] = []
    @State private var error: String?
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmArchive = false
    @State private var adding = false
    @StateObject private var editor = BuilderModel(practiceId: nil, teamId: "")
    @State private var editing: BuilderActivity?
    @Environment(\.dismiss) private var dismiss

    private var minutes: Int { activities.reduce(0) { $0 + $1.minutes } }

    var body: some View {
        List {
            if let t = template {
                ROPSection {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(t.name).font(.condensed(26, .black)).foregroundStyle(ROP.ink)
                        Text("\(t.sport ?? "General") · \(activities.count) activit\(activities.count == 1 ? "y" : "ies") · \(minutes) min")
                            .font(.barlow(15)).foregroundStyle(ROP.textMuted)
                        let skills = skillBreakdown(t, store.data.library)
                        if !skills.isEmpty { TagChips(names: skills.map { "\($0.name) \($0.count)" }).padding(.top, 4) }
                    }
                    .listRowBackground(Color.clear)
                }
                if let error { Text(error).foregroundStyle(ROP.danger) }
                ROPSection {
                    if activities.isEmpty { Text("No activities yet.").foregroundStyle(ROP.textDim) }
                    ForEach(activities) { a in activityRow(a) }
                        .onMove(perform: move)
                        .onDelete(perform: remove)
                } header: { SectionLabel("Activities") } footer: {
                    if !activities.isEmpty { Text("Tap an activity to edit it.") }
                }
                addSection(t)
            } else if let error {
                Text(error).foregroundStyle(ROP.danger)
            } else {
                ProgressView()
            }
        }
        .ropForm()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if template != nil {
                    EditButton()
                    Menu {
                        Button { newName = template?.name ?? ""; renaming = true } label: { Label("Rename", systemImage: "pencil") }
                        Button(role: .destructive) { confirmArchive = true } label: { Label("Delete template", systemImage: "trash") }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
        }
        .task {
            await load()
            await editor.loadForTemplate(store, templateId: templateId, sport: template?.sport)
        }
        .alert("Rename template", isPresented: $renaming) {
            TextField("Template name", text: $newName)
            Button("Save") { rename() }
            Button("Cancel", role: .cancel) {}
        }
        .ropConfirm("Delete \(template?.name ?? "this template")?", isPresented: $confirmArchive) {
            Button("Delete template", role: .destructive) { archive() }
        }
        .sheet(isPresented: $adding) {
            DrillChooser(store: store, sport: template?.sport) { drill in add(drill) }
        }
        .sheet(item: $editing) { a in
            ActivityEditor(store: store, model: editor, activity: a, sport: template?.sport) { save($0) }
        }
    }

    private func addSection(_ t: PracticeTemplate) -> some View {
        ROPSection("Add") {
            Button { adding = true } label: { Label("Drill from My Drills", systemImage: "figure.run") }
            Button { editing = BuilderActivity() } label: { Label("Custom activity", systemImage: "square.and.pencil") }
            Button {
                editing = BuilderActivity(type: "station_block", name: "Stations",
                                          stations: [BuilderStation(name: "Station 1"), BuilderStation(name: "Station 2")])
            } label: { Label("Station block", systemImage: "square.grid.2x2") }
            Menu {
                ForEach(BuilderComponent.checklists, id: \.name) { c in
                    Button { save(BuilderActivity(type: "checklist", name: c.name, minutes: c.minutes)) } label: { Label(c.name, systemImage: c.icon) }
                }
                if BuilderComponent.scrimmageSports.contains(t.sport?.lowercased() ?? "") {
                    Button { save(.scrimmage(sport: t.sport, lib: store.data.library)) } label: { Label("Scrimmage", systemImage: "baseball.diamond.bases") }
                }
            } label: { Label("Intro, closer, checklist and more", systemImage: "checklist") }
        }
    }

    /// Opens the Builder's editor on the activity as it is on the server now.
    private func edit(_ a: PracticeTemplate.Activity) {
        Task {
            do {
                guard let row = try await store.templateActivities(templateId).first(where: { $0.id == a.id }) else { await load(); return }
                editing = row.builder()
            } catch { self.error = libraryErrorMessage(error) }
        }
    }

    private func save(_ a: BuilderActivity) {
        let position = (activities.map(\.position).max() ?? -1) + 1
        run { try await editor.saveTemplateActivity(a, templateId: templateId, position: position, store: store) }
    }

    private func activityRow(_ a: PracticeTemplate.Activity) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(a.label).font(.condensed(18, .bold)).foregroundStyle(ROP.ink)
                    .accessibilityAddTraits(.isButton).accessibilityHint("Edits this activity")
                if a.type != "activity" {
                    Text(a.label == typeLabel(a.type) ? "" : typeLabel(a.type)).font(.barlow(12)).foregroundStyle(ROP.textDim)
                }
                Spacer()
                if a.type == "station_block" {
                    Text("\(a.minutes) min").font(.mono(14, .medium)).foregroundStyle(ROP.field)
                } else {
                    Stepper(value: Binding(get: { a.durationMinutes ?? 0 }, set: { setMinutes(a, $0) }), in: 0...180) {
                        Text("\(a.durationMinutes ?? 0) min").font(.mono(14, .medium)).foregroundStyle(ROP.field)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .fixedSize()
                }
            }
            if !a.stations.isEmpty {
                Text(a.stations.compactMap(\.name).joined(separator: " · ")).font(.barlow(14)).foregroundStyle(ROP.textMuted)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { edit(a) }
        .accessibilityAction(named: "Edit") { edit(a) }
    }

    private func typeLabel(_ type: String) -> String {
        switch type {
        case "station_block": return "Stations"
        case "scrimmage": return "Scrimmage"
        case "benchmark": return "Benchmark"
        case "checklist": return "Checklist"
        default: return ""
        }
    }

    private func load() async {
        do {
            template = try await store.loadTemplate(templateId)
            activities = template?.activities ?? []
            error = nil
        } catch { self.error = libraryErrorMessage(error) }
    }

    private func run(_ op: @escaping () async throws -> Void) {
        Task {
            do { try await op(); error = nil } catch { self.error = libraryErrorMessage(error) }
            await load()
            onChange()
        }
    }

    private func setMinutes(_ a: PracticeTemplate.Activity, _ m: Int) {
        guard let i = activities.firstIndex(where: { $0.id == a.id }) else { return }
        let old = activities[i]
        activities[i] = PracticeTemplate.Activity(id: old.id, position: old.position, type: old.type, name: old.name,
                                                  durationMinutes: m, libraryActivityId: old.libraryActivityId,
                                                  archivedAt: old.archivedAt, templateStationBlocks: old.templateStationBlocks)
        let id = a.id
        Task { try? await store.setTemplateActivityMinutes(id, m); onChange() }
    }

    private func move(_ from: IndexSet, _ to: Int) {
        activities.move(fromOffsets: from, toOffset: to)
        let ids = activities.map(\.id)
        run { try await store.reorderTemplateActivities(ids) }
    }

    private func remove(_ offsets: IndexSet) {
        let ids = offsets.map { activities[$0].id }
        activities.remove(atOffsets: offsets)
        run { for id in ids { try await store.removeTemplateActivity(id) } }
    }

    private func rename() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        run { try await store.renameTemplate(templateId, name: name) }
    }

    private func archive() {
        Task {
            do { try await store.archiveTemplate(templateId); onChange(); dismiss() } catch { self.error = libraryErrorMessage(error) }
        }
    }

    private func add(_ drill: Drill) {
        let position = (activities.map(\.position).max() ?? -1) + 1
        run { try await store.addDrill(drill, toTemplate: templateId, position: position) }
    }
}

/// Pick one of my drills (search; the template's sport first).
struct DrillChooser: View {
    @ObservedObject var store: AppStore
    let sport: String?
    let onPick: (Drill) -> Void
    /// Beside the plan on iPad: stays open so several drills can go in.
    var inPanel = false
    @State private var added = 0
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    private var drills: [Drill] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return store.data.library.drills
            .filter { q.isEmpty || $0.name.localizedCaseInsensitiveContains(q) }
            .sorted { a, b in
                let sa = a.sport == sport, sb = b.sport == sport
                return sa != sb ? sa : a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
    }

    var body: some View {
        NavigationStack {
            List(drills) { d in
                Button { onPick(d); if inPanel { added += 1 } else { dismiss() } } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(d.name).font(.barlow(16, .semibold)).foregroundStyle(ROP.ink)
                            Text(d.sport).font(.barlow(13)).foregroundStyle(ROP.textDim)
                        }
                        Spacer()
                        if let m = d.durationMinutes { Text("\(m) min").font(.mono(13)).foregroundStyle(ROP.field) }
                        if inPanel { Image(systemName: "plus.circle.fill").font(.system(size: 20)).foregroundStyle(ROP.field) }
                    }
                    .contentShape(Rectangle())
                }
                .ropRow()
                .accessibilityHint("Adds this drill to the plan")
            }
            .ropForm()
            .sensoryFeedback(.success, trigger: added)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search my drills")
            .navigationTitle("Add a drill")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { if !inPanel { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } } }
        }
    }
}
