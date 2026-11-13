import SwiftUI

// Explore: the website's Library > Drills > Explore. Shelves for the Public
// Library (by sport, then skill category), each org library I can see, and
// drills other coaches share; any drill can be copied into My Library.

enum ExploreShelf: Hashable {
    case publicLibrary
    case org(String)
    case coaches
}

@MainActor
final class ExploreModel: ObservableObject {
    @Published var data: ExploreData?
    @Published var error: String?
    private var loading = false

    func load(_ store: AppStore, force: Bool = false) async {
        guard !loading, force || data == nil else { return }
        loading = true; error = nil
        do { data = try await store.loadExplore() } catch { self.error = libraryErrorMessage(error) }
        loading = false
    }
}

struct ExploreView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var model: ExploreModel
    let query: String
    @State private var shelf: ExploreShelf = .publicLibrary

    private var orgShelves: [(id: String, name: String)] {
        guard let d = model.data else { return [] }
        let ids = Set(d.sharedDrills.compactMap(\.organizationId))
        return ids.map { (id: $0, name: d.orgNames[$0] ?? "Organization") }.sorted { $0.name < $1.name }
    }
    private var coachDrills: [Drill] { model.data?.sharedDrills.filter { $0.organizationId == nil } ?? [] }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                shelves
                if let e = model.error {
                    Card { Text(e).font(.barlow(15)).foregroundStyle(ROP.danger) }
                } else if let d = model.data {
                    switch shelf {
                    case .publicLibrary: publicSports(d)
                    case .org(let id): drillList(d.sharedDrills.filter { $0.organizationId == id }, data: d)
                    case .coaches: coachList(d)
                    }
                } else {
                    ProgressView("Loading Explore…").frame(maxWidth: .infinity).padding(.top, 40)
                }
            }
            .padding(16)
        }
        .refreshable { await model.load(store, force: true) }
        .task { await model.load(store) }
    }

    private var shelves: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                chip("Public Library", .publicLibrary)
                ForEach(orgShelves, id: \.id) { chip("\($0.name) Library", .org($0.id)) }
                if !coachDrills.isEmpty { chip("Shared by coaches", .coaches) }
            }
        }
    }

    private func chip(_ title: String, _ s: ExploreShelf) -> some View {
        Button { shelf = s } label: {
            Text(title).font(.condensed(15, .bold)).lineLimit(1)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .foregroundStyle(shelf == s ? .white : ROP.inkSoft)
                .background(shelf == s ? ROP.publisher : ROP.surface, in: Capsule())
                .overlay(Capsule().stroke(shelf == s ? .clear : ROP.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(shelf == s ? .isSelected : [])
    }

    private func matches(_ d: Drill) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty || d.name.localizedCaseInsensitiveContains(q)
    }

    @ViewBuilder
    private func publicSports(_ d: ExploreData) -> some View {
        let q = query.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty {
            // Searching: matching drills across every sport.
            drillList(d.publicDrills, data: d)
        } else {
            let counts = Dictionary(grouping: d.publicDrills, by: \.sport).mapValues(\.count)
            let order = Sports.ordered(teams: store.data.teams).filter { counts[$0] != nil }
                + counts.keys.filter { !Sports.all.contains($0) }.sorted()
            if order.isEmpty {
                Card { EmptyState(icon: "books.vertical", title: "Nothing here yet", message: "The Public Library has no drills yet.") }
            }
            ForEach(order, id: \.self) { sport in
                NavigationLink {
                    ExploreSportView(store: store, sport: sport, drills: d.publicDrills.filter { $0.sport == sport }, data: d)
                } label: {
                    HStack {
                        Text(sport).font(.condensed(20, .bold)).foregroundStyle(ROP.ink)
                        Spacer()
                        Text("\(counts[sport] ?? 0) drills").font(.barlow(14)).foregroundStyle(ROP.textDim)
                        Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(ROP.textDim)
                    }
                    .padding(14)
                    .background(ROP.surface, in: RoundedRectangle(cornerRadius: ROP.radiusLarge))
                    .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).stroke(ROP.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private func coachList(_ d: ExploreData) -> some View {
        let byCoach = Dictionary(grouping: coachDrills.filter(matches)) { $0.ownerUserId?.lowercased() ?? "" }
        let keys = byCoach.keys.sorted { (d.coachNames[$0] ?? "~") < (d.coachNames[$1] ?? "~") }
        if keys.isEmpty { noMatches }
        ForEach(keys, id: \.self) { key in
            let drills = byCoach[key] ?? []
            GroupHeaderRow(label: d.coachNames[key] ?? "A coach", count: drills.count, collapsed: false, tint: false) {}
            ForEach(drills) { ExploreRow(store: store, drill: $0, data: d) }
        }
    }

    @ViewBuilder
    private func drillList(_ drills: [Drill], data: ExploreData) -> some View {
        let shown = drills.filter(matches)
        if shown.isEmpty { noMatches }
        ForEach(shown) { ExploreRow(store: store, drill: $0, data: data) }
    }

    private var noMatches: some View {
        Card {
            EmptyState(icon: "magnifyingglass", title: "No drills",
                       message: query.isEmpty ? "Nothing on this shelf yet." : "No drills match \"\(query)\".")
        }
    }
}

/// One sport of the Public Library, grouped by skill category, with a tag filter.
struct ExploreSportView: View {
    @ObservedObject var store: AppStore
    let sport: String
    let drills: [Drill]
    let data: ExploreData
    @State private var query = ""
    @State private var tagFilter: Set<String> = []
    @State private var collapsed: Set<String> = []
    @State private var showFilter = false

    private var lib: LibraryData { store.data.library }

    private var visible: [Drill] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return drills.filter { d in
            (tagFilter.isEmpty || d.skillTagIds.contains(where: tagFilter.contains)) &&
            (q.isEmpty || d.name.localizedCaseInsensitiveContains(q))
        }
    }

    private var groups: [(id: String, name: String, drills: [Drill])] {
        let tags = Dictionary(lib.tags.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let cats = Dictionary(lib.categories.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var byCat: [String: [Drill]] = [:], untagged: [Drill] = []
        for d in visible {
            let ids = Set(d.skillTagIds.compactMap { tags[$0]?.categoryId })
            if ids.isEmpty { untagged.append(d) } else { ids.forEach { byCat[$0, default: []].append(d) } }
        }
        var out = byCat.map { (id: $0.key, name: cats[$0.key]?.name ?? "Category", drills: $0.value) }
            .sorted { (cats[$0.id]?.sortOrder ?? 0, $0.name) < (cats[$1.id]?.sortOrder ?? 0, $1.name) }
        if !untagged.isEmpty { out.append((id: "untagged", name: "Untagged", drills: untagged)) }
        return out
    }

    private var tagCounts: [String: Int] {
        var out: [String: Int] = [:]
        for d in drills { for t in Set(d.skillTagIds) { out[t, default: 0] += 1 } }
        return out
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("\(visible.count) of \(drills.count) drills").font(.barlow(14)).foregroundStyle(ROP.textDim)
                    Spacer()
                    Button { showFilter = true } label: {
                        Label(tagFilter.isEmpty ? "Filter" : "Filter (\(tagFilter.count))", systemImage: "line.3.horizontal.decrease")
                            .font(.condensed(15, .bold))
                    }
                }
                if visible.isEmpty {
                    Card { EmptyState(icon: "magnifyingglass", title: "No matches", message: "No drills match.") }
                }
                ForEach(groups, id: \.id) { g in
                    GroupHeaderRow(label: g.name, count: g.drills.count, collapsed: collapsed.contains(g.id), tint: true,
                                   muted: g.id == "untagged") {
                        if collapsed.contains(g.id) { collapsed.remove(g.id) } else { collapsed.insert(g.id) }
                    }
                    if !collapsed.contains(g.id) {
                        ForEach(g.drills.map { (key: "\(g.id)|\($0.id)", drill: $0) }, id: \.key) {
                            ExploreRow(store: store, drill: $0.drill, data: data)
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(ROP.canvas)
        .navigationTitle(sport)
        .searchable(text: $query, prompt: "Search \(sport) drills")
        .sheet(isPresented: $showFilter) {
            let available = tagCounts.keys.compactMap { id in lib.tags.first { $0.id == id } }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            LibraryFilterSheet(tags: available, tagCounts: tagCounts, publishers: [],
                               tagFilter: $tagFilter, publisherFilter: .constant([]))
        }
    }
}

/// An Explore drill row, opening the drill with Copy to My Library.
struct ExploreRow: View {
    @ObservedObject var store: AppStore
    let drill: Drill
    let data: ExploreData

    var body: some View {
        NavigationLink {
            ExploreDrillDetail(store: store, drill: drill, data: data)
        } label: {
            LibraryDrillRow(drill: drill,
                            tags: drill.skillTagIds.compactMap { id in store.data.library.tags.first { $0.id == id }?.name },
                            from: nil, uses: nil)
                .overlay(alignment: .bottomTrailing) {
                    if store.alreadyCopied(drill) {
                        Label("In My Library", systemImage: "checkmark").font(.barlow(12, .medium))
                            .foregroundStyle(ROP.field).padding(10)
                    }
                }
        }
        .buttonStyle(.plain)
    }
}

extension AppStore {
    /// A copy of this drill is already in My Library (same name and source).
    func alreadyCopied(_ d: Drill) -> Bool {
        data.library.drills.contains { mine in
            mine.name == d.name && (
                (d.sourceCatalogId != nil && mine.copiedFromCatalogId == d.sourceCatalogId) ||
                (d.ownerUserId != nil && mine.copiedFromOwnerUserId == d.ownerUserId) ||
                (d.organizationId != nil && mine.copiedFromOrganizationId == d.organizationId))
        }
    }
}

struct ExploreDrillDetail: View {
    @ObservedObject var store: AppStore
    let drill: Drill
    let data: ExploreData
    @State private var source: [Asset]?
    @State private var missing: [Asset] = []
    @State private var askEquipment = false
    @State private var copying = false
    @State private var copied = false
    @State private var error: String?

    private var lib: LibraryData { store.data.library }

    private var publisher: String {
        if let c = drill.sourceCatalogId { return data.catalogs.first { $0.id == c }?.publisherName ?? "Public Library" }
        if let o = drill.organizationId { return "\(data.orgNames[o] ?? "Organization") Library" }
        return data.coachNames[drill.ownerUserId?.lowercased() ?? ""] ?? "A coach"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(drill.name).font(.condensed(30, .black)).foregroundStyle(ROP.ink)
                HStack(spacing: 8) {
                    SectionLabel(drill.sport, color: ROP.fieldAccent)
                    if let m = drill.durationMinutes { Text("· \(m) min").font(.mono(13)).foregroundStyle(ROP.textMuted) }
                }
                Text("From \(publisher)").font(.barlow(14)).foregroundStyle(ROP.publisher)
                copyButton
                if let e = error { Text(e).font(.barlow(14)).foregroundStyle(ROP.danger) }
                if let d = drill.description, !d.isEmpty {
                    Card { SectionLabel("Description"); Text(d).font(.barlow(16)).foregroundStyle(ROP.inkSoft) }
                }
                if let cp = drill.coachingPoints, !cp.isEmpty {
                    Card { SectionLabel("Coaching focus"); Text(cp).font(.barlow(16)).foregroundStyle(ROP.inkSoft) }
                }
                if let source, !source.isEmpty {
                    Card {
                        SectionLabel("Needs")
                        Text(source.map(\.name).joined(separator: ", ")).font(.barlow(16)).foregroundStyle(ROP.inkSoft)
                    }
                }
                let tags = drill.skillTagIds.compactMap { id in lib.tags.first { $0.id == id }?.name }
                if !tags.isEmpty {
                    Card { SectionLabel("Skill tags"); TagChips(names: tags) }
                }
            }
            .padding(16)
        }
        .background(ROP.canvas)
        .navigationBarTitleDisplayMode(.inline)
        .task { if source == nil { source = await store.sourceAssets(for: drill) } }
        .confirmationDialog("This drill needs equipment you don't have", isPresented: $askEquipment, titleVisibility: .visible) {
            Button("Add with equipment") { copy(addEquipment: true) }
            Button("Add anyway") { copy(addEquipment: false) }
        } message: {
            Text("Missing: \(missing.map(\.name).joined(separator: ", ")). Add \(missing.count == 1 ? "it" : "them") to your equipment, or add the drill and sort out equipment later.")
        }
    }

    @ViewBuilder private var copyButton: some View {
        if copied || store.alreadyCopied(drill) {
            Label("In My Library", systemImage: "checkmark.circle.fill")
                .font(.condensed(17, .bold)).foregroundStyle(ROP.field)
        } else {
            Button { start() } label: {
                HStack {
                    if copying { ProgressView().tint(.white) }
                    Text(copying ? "Copying…" : "Copy to My Library").font(.condensed(18, .bold))
                }
                .frame(maxWidth: .infinity).frame(height: 46)
                .foregroundStyle(.white)
                .background(ROP.buttonFill, in: RoundedRectangle(cornerRadius: ROP.radiusMedium))
            }
            .buttonStyle(.plain)
            .disabled(copying)
        }
    }

    private func start() {
        copying = true; error = nil
        Task {
            var src = source ?? []
            if source == nil { src = await store.sourceAssets(for: drill) }
            source = src
            missing = store.missingEquipment(src)
            if missing.isEmpty { await doCopy(src, addEquipment: false) } else { copying = false; askEquipment = true }
        }
    }

    private func copy(addEquipment: Bool) {
        copying = true
        Task { await doCopy(source ?? [], addEquipment: addEquipment) }
    }

    private func doCopy(_ src: [Asset], addEquipment: Bool) async {
        do {
            if !(await store.canCreatePersonalDrill()) {
                error = "Your plan's drill limit is reached, so this can't be copied."
            } else {
                try await store.copyDrill(drill, source: src, addEquipment: addEquipment)
                copied = true
            }
        } catch {
            self.error = libraryErrorMessage(error)
        }
        copying = false
    }
}
