import SwiftUI

// Skill tags: one list, folded by category, that shows how many of the
// coach's drills carry each tag. It opens from a drill (to tick tags), from
// the Library (to manage them) and from Goals & Insights (one category). A
// tag opens to its drills, where a coach can add one already tagged, and
// rename or delete a tag of their own.

extension LibraryData {
    func drills(tagged id: String) -> [Drill] {
        drills.filter { $0.skillTagIds.contains(id) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Drills with any tag in a category, each once.
    func drills(inCategory id: String) -> [Drill] {
        let ids = Set(tags.filter { $0.categoryId == id }.map(\.id))
        return drills.filter { !ids.isDisjoint(with: $0.skillTagIds) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

extension AppStore {
    /// Row-level security answers a refused change with no rows, so this asks
    /// for the row back and checks.
    fileprivate func changeTag(_ id: String, _ values: [String: Any]) async throws {
        struct Row: Decodable { let id: String }
        let rows: [Row] = try await api().update("skill_tags", filter: ["id": "eq.\(id)", "select": "id"], values: values)
        if rows.isEmpty { throw LiveAPI.Failure(message: "You can't change this tag.") }
        await refreshLibrary()
    }

    func renameSkillTag(_ id: String, to name: String) async throws { try await changeTag(id, ["name": name]) }
    func archiveSkillTag(_ id: String) async throws {
        try await changeTag(id, ["archived_at": ISO8601DateFormatter().string(from: Date())])
    }
}

/// "3 drills", or a clear mark that there are none.
struct DrillCount: View {
    let count: Int

    var body: some View {
        Text(count == 0 ? "No drills" : "\(count) drill\(count == 1 ? "" : "s")")
            .font(.barlow(13, .semibold)).lineLimit(1).fixedSize()
            .foregroundStyle(count == 0 ? ROP.caution : ROP.field)
            .padding(.horizontal, 9).padding(.vertical, 3)
            .background(count == 0 ? ROP.cautionTint : ROP.fieldTint, in: Capsule())
    }
}

/// Every skill category for a sport, or just one of them. Ticks tags when
/// given a selection; otherwise a tag opens.
struct SkillTagPicker: View {
    @ObservedObject var store: AppStore
    let sport: String
    var selected: Binding<[String]>?
    /// Only this category, opened.
    var category: String?
    @State private var query = ""
    @State private var open: Set<String>
    @State private var addingTo: SkillCategory?
    @State private var viewing: SkillTag?
    @State private var newTag = ""
    @State private var error: String?

    init(store: AppStore, sport: String, selected: Binding<[String]>? = nil, category: String? = nil) {
        self.store = store; self.sport = sport; self.selected = selected; self.category = category
        // Categories already in use start open, so what's ticked is in sight.
        let lib = store.data.library
        let used = (selected?.wrappedValue ?? []).compactMap { id in lib.tags.first { $0.id == id }?.categoryId }
        _open = State(initialValue: Set(used + [category].compactMap { $0 }))
    }

    private var lib: LibraryData { store.data.library }
    private var chosen: [String] { selected?.wrappedValue ?? [] }
    private var categories: [SkillCategory] {
        lib.categories.filter { ($0.sport ?? "").lowercased() == sport.lowercased() && (category == nil || $0.id == category) }
            .sorted { ($0.sortOrder ?? 0, $0.name) < ($1.sortOrder ?? 0, $1.name) }
    }
    private var searching: Bool { query.nilIfBlank != nil }

    private func tags(_ cat: SkillCategory) -> [SkillTag] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return lib.tags.filter { t in
            t.categoryId == cat.id && (t.scope == "global" || t.ownerUserId?.lowercased() == store.userId || chosen.contains(t.id))
                && (q.isEmpty || t.name.localizedCaseInsensitiveContains(q))
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        List {
            if categories.isEmpty {
                ROPSection { Text("There are no skill categories for \(sport) yet.").foregroundStyle(ROP.textDim) }
            }
            if let error { ROPSection { Text(error).font(.barlow(14)).foregroundStyle(ROP.danger) } }
            ForEach(categories) { cat in
                let list = tags(cat)
                if !list.isEmpty || !searching { section(cat, list) }
            }
        }
        .ropForm()
        .scrollDismissesKeyboard(.immediately)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search skill tags")
        .ropInlineTitle(selected == nil ? (category == nil ? "Skill tags" : categories.first?.name ?? "Skill tags") : "Skill tags (\(chosen.count))")
        .navigationDestination(item: $viewing) { SkillTagDetail(store: store, tag: $0, sport: sport) }
        .alert("New tag in \(addingTo?.name ?? "")", isPresented: Binding(get: { addingTo != nil }, set: { if !$0 { addingTo = nil } }), presenting: addingTo) { c in
            TextField("Tag name", text: $newTag)
            Button("Add") { add(c) }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder private func section(_ cat: SkillCategory, _ list: [SkillTag]) -> some View {
        let isOpen = searching || open.contains(cat.id)
        let on = list.filter { chosen.contains($0.id) }.count
        Section {
            Button {
                Keyboard.dismiss()
                withAnimation(.snappy) { if open.contains(cat.id) { open.remove(cat.id) } else { open.insert(cat.id) } }
            } label: {
                HStack(spacing: 8) {
                    Text(cat.name.uppercased()).font(.condensed(16, .black)).tracking(0.8).foregroundStyle(ROP.field)
                    if on > 0 {
                        Text("\(on)").font(.barlow(12, .bold)).foregroundStyle(.white)
                            .frame(minWidth: 20, minHeight: 20).background(ROP.field, in: Circle())
                            .accessibilityLabel("\(on) chosen")
                    }
                    Spacer()
                    DrillCount(count: lib.drills(inCategory: cat.id).count)
                    Image(systemName: "chevron.down").font(.system(size: 12, weight: .bold)).foregroundStyle(ROP.textDim)
                        .rotationEffect(.degrees(isOpen ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isOpen ? "Open" : "Closed")
            .ropRow()
            if isOpen {
                ForEach(list) { row($0) }
                Button { Keyboard.dismiss(); newTag = ""; addingTo = cat } label: {
                    Label("New tag in \(cat.name)", systemImage: "plus").font(.barlow(15, .semibold))
                }
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 0, leading: 44, bottom: 0, trailing: 30))
            }
        }
    }

    private func row(_ t: SkillTag) -> some View {
        let on = chosen.contains(t.id)
        let count = lib.drills(tagged: t.id).count
        return HStack(spacing: 10) {
            if selected != nil {
                Button { toggle(t.id) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 20))
                            .foregroundStyle(on ? ROP.field : ROP.textDim)
                        name(t)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            Button { Keyboard.dismiss(); viewing = t } label: {
                HStack(spacing: 8) {
                    if selected == nil { name(t); Spacer(minLength: 0) }
                    DrillCount(count: count)
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(ROP.textDim)
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("\(t.name), \(count) drills")
            .accessibilityHint("Shows its drills")
        }
        .buttonStyle(.borderless)
        .listRowBackground(Color.clear).listRowSeparator(.visible).listRowSeparatorTint(ROP.border)
        .listRowInsets(EdgeInsets(top: 0, leading: 44, bottom: 0, trailing: 30))
    }

    private func name(_ t: SkillTag) -> some View {
        HStack(spacing: 6) {
            Text(t.name).foregroundStyle(ROP.ink).multilineTextAlignment(.leading)
            if t.scope != "global" { Text("Mine").font(.barlow(12)).foregroundStyle(ROP.textMuted) }
        }
    }

    private func toggle(_ id: String) {
        guard let selected else { return }
        if let i = selected.wrappedValue.firstIndex(of: id) { selected.wrappedValue.remove(at: i) } else { selected.wrappedValue.append(id) }
    }

    private func add(_ cat: SkillCategory) {
        let name = newTag.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        func tick(_ id: String) { if selected != nil, !chosen.contains(id) { toggle(id) } }
        if let existing = lib.tags.first(where: { $0.categoryId == cat.id && $0.name.lowercased() == name.lowercased() }) {
            tick(existing.id)
            return
        }
        error = nil
        Task {
            do {
                let t = try await store.createSkillTag(categoryId: cat.id, name: name)
                // Shown at once; the full reload catches up behind it.
                withAnimation(.snappy) { store.show(t) }
                tick(t.id)
                await store.refreshLibrary()
            } catch { self.error = libraryErrorMessage(error) }
        }
    }
}

/// One tag: the coach's drills that carry it, and what can be done with it.
struct SkillTagDetail: View {
    @ObservedObject var store: AppStore
    let tag: SkillTag
    let sport: String
    @StateObject private var benchmarks = BenchmarksModel()
    @State private var adding = false
    @State private var limitReached = false
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmDelete = false
    @State private var viewing: Drill?
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    private var lib: LibraryData { store.data.library }
    private var current: SkillTag { lib.tags.first { $0.id == tag.id } ?? tag }
    private var mine: Bool { tag.scope != "global" && tag.ownerUserId?.lowercased() == store.userId }

    var body: some View {
        let drills = lib.drills(tagged: tag.id)
        List {
            ROPSection {
                VStack(alignment: .leading, spacing: 3) {
                    Text(current.name).font(.condensed(24, .black)).foregroundStyle(ROP.ink)
                    Text([lib.categories.first { $0.id == tag.categoryId }?.name, mine ? "Your tag" : "Built-in tag"].compactMap { $0 }.joined(separator: " · "))
                        .font(.barlow(14)).foregroundStyle(ROP.textMuted)
                }
                .listRowBackground(Color.clear)
            }
            ROPSection {
                if drills.isEmpty {
                    Text("None of your drills work on this yet.").font(.barlow(15)).foregroundStyle(ROP.textMuted)
                }
                ForEach(drills) { d in
                    Button { viewing = d } label: {
                        HStack {
                            Text(d.name).font(.condensed(18, .bold)).foregroundStyle(ROP.ink).multilineTextAlignment(.leading)
                            Spacer()
                            if let m = d.durationMinutes { Text("\(m) min").font(.mono(13)).foregroundStyle(ROP.field) }
                            Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(ROP.textDim)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } header: { SectionLabel("Your drills (\(drills.count))") }
            Section {
                Button { add() } label: { Label("Add a drill for this skill", systemImage: "plus") }.buttonStyle(.ropPrimary)
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                if limitReached {
                    Text("Your plan's drill limit is reached, so a new drill can't be added.").font(.barlow(14)).foregroundStyle(ROP.caution)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
                if let error { Text(error).font(.barlow(14)).foregroundStyle(ROP.danger).listRowBackground(Color.clear).listRowSeparator(.hidden) }
            }
            if mine {
                ROPSection {
                    Button { newName = current.name; renaming = true } label: { Label("Rename tag", systemImage: "pencil") }
                    Button(role: .destructive) { confirmDelete = true } label: { Label("Delete tag", systemImage: "trash").foregroundStyle(ROP.danger) }
                }
            } else {
                ROPSection { Text("Built-in tags are shared by every coach, so they can't be renamed or deleted.").font(.barlow(14)).foregroundStyle(ROP.textMuted) }
            }
        }
        .ropForm()
        .ropInlineTitle("Skill tag")
        .navigationDestination(item: $viewing) { DrillDetailView(drill: $0, store: store, benchmarks: benchmarks) }
        .sheet(isPresented: $adding) { DrillEditor(store: store, drill: nil, sport: sport, tagIds: [tag.id]) }
        .alert("Rename tag", isPresented: $renaming) {
            TextField("Tag name", text: $newName)
            Button("Save") { rename() }
            Button("Cancel", role: .cancel) {}
        }
        .ropConfirm("Delete \(current.name)?", isPresented: $confirmDelete) {
            Button("Delete tag", role: .destructive) { delete() }
        } message: {
            Text(drills.isEmpty ? "No drills use it." : "\(drills.count) drill\(drills.count == 1 ? "" : "s") will lose this tag. The drills stay in your library.")
        }
    }

    private func add() {
        Task {
            limitReached = !(await store.canCreatePersonalDrill())
            if !limitReached { adding = true }
        }
    }

    private func rename() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != current.name else { return }
        error = nil
        Task { do { try await store.renameSkillTag(tag.id, to: name) } catch { self.error = libraryErrorMessage(error) } }
    }

    private func delete() {
        error = nil
        Task { do { try await store.archiveSkillTag(tag.id); dismiss() } catch { self.error = libraryErrorMessage(error) } }
    }
}

/// Library: the coach's tags on their own, with a sport to pick.
struct SkillTagsSheet: View {
    @ObservedObject var store: AppStore
    @State private var sport: String
    @Environment(\.dismiss) private var dismiss

    init(store: AppStore) {
        self.store = store
        _sport = State(initialValue: Self.sports(store).first ?? "General")
    }

    private static func sports(_ store: AppStore) -> [String] {
        let have = Set(store.data.library.categories.compactMap(\.sport))
        return Sports.ordered(teams: store.data.teams).filter(have.contains)
    }

    var body: some View {
        NavigationStack {
            SkillTagPicker(store: store, sport: sport).id(sport)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                    ToolbarItem(placement: .primaryAction) {
                        Picker("Sport", selection: $sport) { ForEach(Self.sports(store), id: \.self) { Text($0).tag($0) } }.pickerStyle(.menu)
                    }
                }
        }
        .tint(ROP.field)
    }
}

// MARK: - A drill's benchmarks

/// Everywhere one benchmark has been measured, team by team.
struct BenchmarkRunsView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var benchmarks: BenchmarksModel
    let benchmark: BenchmarkDef
    @State private var runs: [BenchmarkRun]?
    @State private var failed = false
    @State private var opening: StandaloneRecording?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(benchmark.title).font(.condensed(28, .black)).foregroundStyle(ROP.ink)
                Text(BenchmarkMeta.summary(benchmark.latest)).font(.barlow(15)).foregroundStyle(ROP.textMuted)
                if let runs {
                    let byTeam = Dictionary(grouping: runs, by: \.teamId)
                    let teams = store.data.teams.filter { byTeam[$0.id] != nil }
                    if teams.isEmpty {
                        Card { EmptyState(icon: "stopwatch", title: "Not run yet", message: "Add it to a practice, or open it to measure a team now.") }
                    }
                    ForEach(teams) { t in
                        let mine = byTeam[t.id] ?? []
                        Card {
                            HStack {
                                TeamBadge(team: t, size: 26)
                                Text(t.name).font(.condensed(19, .bold)).foregroundStyle(ROP.ink)
                                Spacer()
                                Text("\(mine.count) run\(mine.count == 1 ? "" : "s")").font(.barlow(14)).foregroundStyle(ROP.textMuted)
                            }
                            ForEach(mine) { run($0) }
                        }
                    }
                } else if failed {
                    Card { EmptyState(icon: "wifi.exclamationmark", title: "Couldn't load its runs", message: "Pull to try again.") }
                } else { ProgressView().frame(maxWidth: .infinity).padding(30) }
                NavigationLink { BenchmarkDetailView(store: store, model: benchmarks, benchmarkId: benchmark.id) } label: { Text("Open benchmark") }
                    .buttonStyle(.ropOutline)
            }
            .padding(16)
            .readableWidth()
        }
        .background(ROP.canvas)
        .ropInlineTitle("Run history")
        .task { await load() }
        .refreshable { await load() }
        .sheet(item: $opening, onDismiss: { Task { await load() } }) { StandaloneRecorderSheet(store: store, recording: $0) }
    }

    private func run(_ r: BenchmarkRun) -> some View {
        Button {
            opening = StandaloneRecording(assessmentId: r.id, benchmarkId: benchmark.id, versionId: r.protocolVersionId, title: benchmark.title, teamId: r.teamId)
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(r.day).font(.barlow(16, .semibold)).foregroundStyle(ROP.ink)
                    if let l = r.label?.nilIfBlank { Text(l).font(.barlow(13)).foregroundStyle(ROP.textMuted) }
                }
                Spacer()
                Text(r.underCorrection == true ? "Being corrected" : r.state == "finalized" ? "Results" : "In progress")
                    .font(.barlow(13, .semibold)).foregroundStyle(r.state == "finalized" ? ROP.field : ROP.caution)
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(ROP.textDim)
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func load() async {
        do { runs = try await store.benchmarkRuns([benchmark.id]); failed = false } catch { failed = runs == nil }
    }
}

struct BenchmarkRun: Decodable, Identifiable, Hashable {
    let id: String
    let teamId: String
    let benchmarkId: String
    let protocolVersionId: String
    let label: String?
    let measuredLocalDate: String?
    let state: String
    let underCorrection: Bool?

    var day: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        guard let s = measuredLocalDate, let d = f.date(from: s) else { return "No date" }
        return d.formatted(.dateTime.month(.abbreviated).day().year())
    }
}

extension AppStore {
    /// Newest first, across every team this coach can see.
    func benchmarkRuns(_ ids: [String]) async throws -> [BenchmarkRun] {
        guard !ids.isEmpty else { return [] }
        return try await api().select("benchmark_assessments", [
            "select": "id,team_id,benchmark_id,protocol_version_id,label,measured_local_date,state,under_correction",
            "benchmark_id": "in.(\(ids.joined(separator: ",")))", "state": "neq.archived", "order": "measured_at.desc", "limit": "200"])
    }
}

/// On a drill's page: what it's measured by, and a button to measure it.
struct DrillBenchmarksCard: View {
    @ObservedObject var store: AppStore
    @ObservedObject var benchmarks: BenchmarksModel
    let drill: Drill
    let onCreate: () -> Void
    @State private var runs: [BenchmarkRun] = []

    private var mine: [BenchmarkDef] { (benchmarks.list ?? []).filter { $0.sourceDrillId == drill.id && $0.archivedAt == nil } }
    private var locked: Bool { store.data.library.lockedFeatures.contains("benchmarks.access") }

    var body: some View {
        let list = mine
        Group {
            if !list.isEmpty {
                Card {
                    SectionLabel("Benchmarks")
                    ForEach(list) { b in
                        NavigationLink { BenchmarkRunsView(store: store, benchmarks: benchmarks, benchmark: b) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(b.title).font(.barlow(16, .semibold)).foregroundStyle(ROP.ink).multilineTextAlignment(.leading)
                                    Text(history(b)).font(.barlow(14)).foregroundStyle(ROP.textMuted).multilineTextAlignment(.leading)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(ROP.textDim)
                            }
                            .frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Shows its run history by team")
                    }
                }
            }
            if !locked {
                Button(action: onCreate) { Label(list.isEmpty ? "Create a benchmark" : "Create another benchmark", systemImage: "stopwatch") }
                    .buttonStyle(.ropOutline)
            }
        }
        .task { if benchmarks.list == nil { await benchmarks.load(store) } }
        .task(id: list.map(\.id)) { runs = (try? await store.benchmarkRuns(list.map(\.id))) ?? [] }
    }

    private func history(_ b: BenchmarkDef) -> String {
        let all = runs.filter { $0.benchmarkId == b.id }
        guard let last = all.first else { return "Not run yet" }
        let teams = Set(all.map(\.teamId)).compactMap { store.team($0)?.name }.sorted()
        return (["Run \(all.count) time\(all.count == 1 ? "" : "s"), last \(last.day)"] + teams).joined(separator: " · ")
    }
}
