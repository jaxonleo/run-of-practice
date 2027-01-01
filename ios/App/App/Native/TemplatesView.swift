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
    @State private var reordering = false
    @State private var removing: PracticeTemplate.Activity?
    @State private var warmup = ""
    @FocusState private var warmupFocused: Bool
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
                settings(t)
                WarmupSection(text: $warmup, focused: $warmupFocused)
                ROPSection {
                    if activities.isEmpty { Text("No activities yet.").foregroundStyle(ROP.textDim) }
                    ForEach(activities) { a in
                        activityRow(a)
                            .contextMenu {
                                Button { edit(a) } label: { Label("Edit", systemImage: "pencil") }
                                Button { withAnimation { reordering = true } } label: { Label("Reorder", systemImage: "arrow.up.arrow.down") }
                                Button(role: .destructive) { removing = a } label: { Label("Delete", systemImage: "trash") }
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button { removing = a } label: { Label("Delete", systemImage: "trash") }.tint(.red)
                            }
                            .planRow(handle: reordering)
                    }
                    .onMove(perform: move)
                } header: {
                    HStack {
                        SectionLabel("Activities")
                        Spacer()
                        if activities.count > 1 {
                            Button(reordering ? "Done" : "Reorder") { withAnimation { reordering.toggle() } }.buttonStyle(.ropSmallGhost)
                        }
                    }
                } footer: {
                    if !activities.isEmpty { Text(reordering ? "Drag by the lines on the right." : "Tap to edit. Swipe left to delete.") }
                }
                addSection(t)
            } else if let error {
                Text(error).foregroundStyle(ROP.danger)
            } else {
                ProgressView()
            }
        }
        .ropForm()
        .environment(\.editMode, .constant(reordering ? .active : .inactive))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if template != nil {
                    if warmupChanged { Button("Save") { warmupFocused = false; saveWarmup() }.fontWeight(.bold) }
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
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: warmupFocused) { _, on in if !on { saveWarmup() } }
        .onDisappear { saveWarmup() }
        .alert("Rename template", isPresented: $renaming) {
            TextField("Template name", text: $newName)
            Button("Save") { rename() }
            Button("Cancel", role: .cancel) {}
        }
        .ropConfirm("Delete \(template?.name ?? "this template")?", isPresented: $confirmArchive) {
            Button("Delete template", role: .destructive) { archive() }
        }
        .ropConfirm("Delete \(removing?.label ?? "this activity")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { a in
            Button("Delete", role: .destructive) { remove(a.id) }
        } message: { _ in Text("It comes out of this template.") }
        .sheet(isPresented: $adding) {
            DrillChooser(store: store, sport: template?.sport) { drill in add(drill) }
        }
        .sheet(item: $editing) { a in
            ActivityEditor(store: store, model: editor, activity: a, sport: template?.sport,
                           onRemove: activities.contains { $0.id == a.id } ? { remove(a.id) } : nil) { save($0) }
        }
    }

    private var warmupChanged: Bool { template != nil && warmup.nilIfBlank != template?.prePracticeNotes?.nilIfBlank }

    private func saveWarmup() {
        guard warmupChanged else { return }
        let text = warmup.nilIfBlank
        run { try await store.updateTemplate(templateId, ["pre_practice_notes": orNull(text)]) }
    }

    /// The same settings as the website's template screen, saved as they change.
    private func settings(_ t: PracticeTemplate) -> some View {
        ROPSection("Settings") {
            Button { newName = t.name; renaming = true } label: { ValueRow(title: "Name", value: t.name) }
            picker("Sport", current: t.sport ?? "General", options: sports(keeping: t.sport).map { ($0, $0) }) { set(["sport": $0]) }
            picker("Default team", current: t.defaultTeamId ?? "", options: [("", "None")] + store.data.teams.map { ($0.id, $0.name) }) { id in
                var v: [String: Any] = ["default_team_id": orNull(id.nilIfBlank)]
                if let sport = store.team(id)?.sport?.nilIfBlank { v["sport"] = sport }
                set(v)
            }
            picker("Default location", current: t.locationId ?? "", options: [("", "None")] + places(t)) { id in
                editor.locationId = id.nilIfBlank
                set(["location_id": orNull(id.nilIfBlank)])
            }
        }
    }

    private func sports(keeping s: String?) -> [String] {
        let all = TeamRules.sports
        return s.map { all.contains($0) ? all : all + [$0] } ?? all
    }

    private func places(_ t: PracticeTemplate) -> [(String, String)] {
        var all = editor.locations.map { ($0.id, $0.name) }
        // One this coach can't see any more is still what's set.
        if let id = t.locationId, !all.contains(where: { $0.0 == id }) { all.append((id, "Current location")) }
        return all
    }

    private func picker(_ title: String, current: String, options: [(String, String)], _ set: @escaping (String) -> Void) -> some View {
        Picker(title, selection: Binding(get: { current }, set: { if $0 != current { set($0) } })) {
            ForEach(options, id: \.0) { Text($0.1).tag($0.0) }
        }
    }

    private func set(_ values: [String: Any]) { run { try await store.updateTemplate(templateId, values) } }

    private func addSection(_ t: PracticeTemplate) -> some View {
        AddToPlanSection(
            onLibrary: { adding = true },
            onStations: {
                editing = BuilderActivity(type: "station_block", name: "Stations",
                                          stations: [BuilderStation(name: "Station 1"), BuilderStation(name: "Station 2")])
            },
            onCustom: { editing = BuilderActivity() },
            onChecklist: { c in save(BuilderActivity(type: "checklist", name: c.name, minutes: c.minutes)) },
            onScrimmage: BuilderComponent.scrimmageSports.contains(t.sport?.lowercased() ?? "")
                ? { save(.scrimmage(sport: t.sport, lib: store.data.library)) } : nil)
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
                    Text("\(a.durationMinutes ?? 0) min").font(.mono(14, .medium)).foregroundStyle(ROP.field)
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
            if !warmupFocused { warmup = template?.prePracticeNotes ?? "" }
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

    private func move(_ from: IndexSet, _ to: Int) {
        activities.move(fromOffsets: from, toOffset: to)
        let ids = activities.map(\.id)
        run { try await store.reorderTemplateActivities(ids) }
    }

    private func remove(_ id: String) {
        withAnimation { activities.removeAll { $0.id == id } }
        run { try await store.removeTemplateActivity(id) }
    }

    private func rename() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        run { try await store.updateTemplate(templateId, ["name": name]) }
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
