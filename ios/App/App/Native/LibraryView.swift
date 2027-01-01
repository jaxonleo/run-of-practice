import SwiftUI

// Library, as on the website: My Drills, Explore, Templates, Benchmarks,
// Equipment, Locations.
// My Drills is grouped by sport; sorted by custom order, most used,
// alphabetical or suggested (against one team's goal gaps), or grouped by
// skill category; filtered by skill tag and by where a copied drill came
// from; searchable. In Custom order a drill is long-pressed and dragged to
// reorder within its sport.

enum LibraryTab: String, CaseIterable {
    case drills, explore, templates, benchmarks, equipment, locations
    var label: String {
        switch self {
        case .drills: return "My Drills"
        case .explore: return "Explore"
        case .templates: return "Templates"
        case .benchmarks: return "Benchmarks"
        case .equipment: return "Equipment"
        case .locations: return "Locations"
        }
    }
    var searchPrompt: String {
        switch self {
        case .drills: return "Search my drills"
        case .explore: return "Search drills"
        case .templates: return "Search templates"
        case .benchmarks: return "Search benchmarks"
        case .equipment: return "Search equipment"
        case .locations: return "Search locations"
        }
    }
}

enum LibrarySort: String, CaseIterable {
    case custom, frequency, alpha, suggested, byskill

    var label: String {
        switch self {
        case .custom: return "Custom order"
        case .frequency: return "Most used"
        case .alpha: return "Alphabetical"
        case .suggested: return "Suggested"
        case .byskill: return "By skill category"
        }
    }
}

struct LibraryView: View {
    @ObservedObject var store: AppStore
    @AppStorage("library.sort") private var sortRaw = LibrarySort.custom.rawValue
    @AppStorage("library.suggestedTeam") private var suggestedTeamId = ""
    @AppStorage("library.tab") private var tabRaw = LibraryTab.drills.rawValue
    @StateObject private var explore = ExploreModel()
    @StateObject private var templates = TemplatesModel()
    @StateObject private var benchmarks = BenchmarksModel()
    @StateObject private var equipment = EquipmentModel()
    @StateObject private var locations = LocationsModel()
    @State private var addingDrill = false
    @State private var reordering = false
    @State private var managingTags = false
    @State private var drillLimitReached = false
    /// Drag-to-reorder: the drill being dragged, and each sport's order
    /// while a drag is under way (until the saved positions come back).
    @State private var dragging: String?
    @State private var liveOrder: [String: [String]] = [:]
    @State private var query = ""
    @State private var tagFilter: Set<String> = []
    @State private var publisherFilter: Set<String> = []
    @State private var collapsed: Set<String> = []
    @State private var showFilter = false
    @State private var showSuggestedLocked = false
    @State private var report: GoalReport?
    @State private var reportTeamId: String?

    private var lib: LibraryData { store.data.library }
    private var sort: LibrarySort { LibrarySort(rawValue: sortRaw) ?? .custom }
    private var tab: LibraryTab { LibraryTab(rawValue: tabRaw) ?? .drills }
    private var canDrag: Bool { sort == .custom && filterCount == 0 && query.trimmingCharacters(in: .whitespaces).isEmpty }
    private var suggestedLocked: Bool { lib.lockedFeatures.contains("library.suggested_sort") }
    private var teams: [Team] { store.data.teams }
    private var suggestedTeam: Team? { teams.first { $0.id == suggestedTeamId } ?? teams.first }

    // MARK: Lookups

    private var tagsById: [String: SkillTag] { Dictionary(lib.tags.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }
    private var categoriesById: [String: SkillCategory] { Dictionary(lib.categories.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }

    private func publisherLabel(_ key: String) -> String {
        if key == "self" { return "My Own" }
        let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return "Unknown" }
        switch parts[0] {
        case "coach": return lib.coaches.first { $0.id == parts[1] }?.name ?? "A coach"
        case "org": return lib.orgs.first { $0.id == parts[1] }?.name.map { "\($0) Library" } ?? "An org library"
        case "catalog": return lib.catalogs.first { $0.id == parts[1] }?.publisherName ?? "Public Library"
        default: return "Unknown"
        }
    }

    // MARK: Filtering (same order as the website: tags, publisher, search)

    private var tagCounts: [String: Int] {
        var out: [String: Int] = [:]
        for d in lib.drills { for t in Set(d.skillTagIds) { out[t, default: 0] += 1 } }
        return out
    }
    private var availableTags: [SkillTag] {
        let tags = tagsById
        return tagCounts.keys.compactMap { tags[$0] }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
    private var availablePublishers: [(key: String, label: String, count: Int)] {
        var counts: [String: Int] = [:]
        for d in lib.drills { counts[d.publisherKey, default: 0] += 1 }
        return counts.map { ($0.key, publisherLabel($0.key), $0.value) }
            .sorted { $0.key == "self" ? true : $1.key == "self" ? false : $0.label < $1.label }
    }
    private var filterCount: Int { tagFilter.count + publisherFilter.count }

    private var visible: [Drill] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return lib.drills.filter { d in
            (tagFilter.isEmpty || d.skillTagIds.contains(where: tagFilter.contains)) &&
            (publisherFilter.isEmpty || publisherFilter.contains(d.publisherKey)) &&
            (q.isEmpty || d.name.localizedCaseInsensitiveContains(q))
        }
    }

    private var sports: [String] { Array(Set(visible.map(\.sport))).sorted() }

    // MARK: Sorting

    private func byName(_ a: Drill, _ b: Drill) -> Bool { a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending }

    /// The largest goal gap among the categories a drill's tags roll up to.
    private func priority(_ d: Drill, _ deficits: [String: Double]) -> Double {
        let tags = tagsById
        return d.skillTagIds.compactMap { tags[$0]?.categoryId }.map { deficits[$0] ?? 0 }.max() ?? 0
    }

    private func sorted(_ drills: [Drill]) -> [Drill] {
        switch sort {
        case .alpha, .byskill: return drills.sorted(by: byName)
        case .frequency:
            return drills.sorted { a, b in
                let na = lib.usage[a.id] ?? 0, nb = lib.usage[b.id] ?? 0
                return na != nb ? na > nb : byName(a, b)
            }
        case .suggested:
            let deficits = report?.deficits ?? [:]
            return drills.sorted { a, b in
                let pa = priority(a, deficits), pb = priority(b, deficits)
                return pa != pb ? pa > pb : byName(a, b)
            }
        case .custom:
            return drills.sorted { $0.position != $1.position ? $0.position < $1.position : byName($0, $1) }
        }
    }

    /// Skill-category groups for one sport: a drill appears once under
    /// every category its tags reach; drills with none go under Untagged.
    private func categoryGroups(_ drills: [Drill]) -> [(id: String, name: String, drills: [Drill])] {
        let tags = tagsById, cats = categoriesById
        var byCat: [String: [Drill]] = [:]
        var untagged: [Drill] = []
        for d in drills {
            let ids = Set(d.skillTagIds.compactMap { tags[$0]?.categoryId })
            if ids.isEmpty { untagged.append(d) } else { ids.forEach { byCat[$0, default: []].append(d) } }
        }
        var groups = byCat.map { (id: $0.key, name: cats[$0.key]?.name ?? "Category", drills: $0.value.sorted(by: byName)) }
            .sorted { a, b in
                let oa = cats[a.id]?.sortOrder ?? 0, ob = cats[b.id]?.sortOrder ?? 0
                return oa != ob ? oa < ob : a.name < b.name
            }
        if !untagged.isEmpty { groups.append((id: "untagged", name: "Untagged", drills: untagged.sorted(by: byName))) }
        return groups
    }

    // MARK: Body

    var body: some View {
        Group {
            switch tab {
            case .drills: drillsTab
            case .explore: ExploreView(store: store, model: explore, query: query)
            case .templates: TemplatesView(store: store, model: templates, query: query)
            case .benchmarks: BenchmarksView(store: store, model: benchmarks, query: query)
            case .equipment: EquipmentView(store: store, model: equipment, query: query)
            case .locations: LocationsView(store: store, model: locations, query: query)
            }
        }
        .background(ROP.canvas)
        .navigationTitle("Library")
        .screenHeader {
            ScreenHeader(title: "Library") {
                if tab == .drills { Button("+ Add drill") { startAdd() }.buttonStyle(.ropSmall) }
            }
            ROPTabStrip(items: LibraryTab.allCases.map { ($0.rawValue, $0.label) }, selection: $tabRaw, uppercase: true)
            ROPSearchField(prompt: tab.searchPrompt, text: $query)
                .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 6)
        }
        .navigationDestination(for: Drill.self) { DrillDetailView(drill: $0, store: store, benchmarks: benchmarks) }
        .navigationDestination(for: TemplateRoute.self) { r in
            TemplateDetailView(store: store, templateId: r.id) { Task { await templates.load(store) } }.openDetail(.template, r.id)
        }
        .navigationDestination(for: BenchmarkRoute.self) { BenchmarkDetailView(store: store, model: benchmarks, benchmarkId: $0.id).openDetail(.benchmark, $0.id) }
        .sheet(isPresented: $addingDrill) { DrillEditor(store: store, drill: nil, sport: sports.first) }
        .sheet(isPresented: $managingTags) { SkillTagsSheet(store: store) }
        .sheet(isPresented: $reordering) {
            ReorderDrillsSheet(store: store, groups: Dictionary(grouping: lib.drills, by: \.sport)
                .mapValues { sorted($0) }.sorted { $0.key < $1.key }.map { (sport: $0.key, drills: $0.value) })
        }
        .onChange(of: tabRaw) { _, _ in query = "" }
    }

    private func startAdd() {
        Task {
            drillLimitReached = !(await store.canCreatePersonalDrill())
            if !drillLimitReached { addingDrill = true }
        }
    }

    private var drillsTab: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8, pinnedViews: []) {
                OfflineBanner(store: store)
                controls
                if drillLimitReached {
                    Card {
                        Text("Your plan's drill limit is reached, so a new drill can't be added.")
                            .font(.barlow(15)).foregroundStyle(ROP.inkSoft)
                    }
                }
                if canDrag && !lib.drills.isEmpty {
                    HStack {
                        Text("Long-press a drill and drag to reorder.").font(.barlow(13)).foregroundStyle(ROP.textDim)
                        Spacer()
                        Button { reordering = true } label: {
                            Label("Reorder", systemImage: "arrow.up.arrow.down").font(.condensed(15, .bold))
                        }
                    }
                }
                if showSuggestedLocked && suggestedLocked {
                    Card {
                        SectionLabel("Suggested", color: ROP.fieldAccent)
                        Text("Suggested order isn't included in your current plan.")
                            .font(.barlow(15)).foregroundStyle(ROP.inkSoft)
                    }
                }
                if sort == .suggested && report == nil && suggestedTeam != nil {
                    Text("Loading goal priorities…").font(.barlow(14)).foregroundStyle(ROP.textDim)
                }
                if filterCount > 0 { activeFilters }
                if store.data.loadedAt != nil && visible.isEmpty {
                    Card {
                        EmptyState(icon: "books.vertical",
                                   title: lib.drills.isEmpty ? "No drills yet" : "No matches",
                                   message: lib.drills.isEmpty ? "Add a drill, or copy one from Explore."
                                       : !query.isEmpty ? "No drills match \"\(query)\"." : "No drills match the selected filters.")
                    }
                }
                ForEach(sports, id: \.self) { sport in sportSection(sport) }
            }
            .padding(16)
        }
        // A drop outside any row still saves the order dragged so far.
        .onDrop(of: [.text], isTargeted: nil) { _ in commitDrag(); return true }
        .refreshable { await store.refresh() }
        .sheet(isPresented: $showFilter) {
            LibraryFilterSheet(tags: availableTags, tagCounts: tagCounts, publishers: availablePublishers,
                               tagFilter: $tagFilter, publisherFilter: $publisherFilter)
        }
        .task(id: sort == .suggested ? suggestedTeam?.id : nil) { await loadReport() }
    }

    private func loadReport() async {
        guard sort == .suggested, let team = suggestedTeam else { return }
        if reportTeamId != team.id { report = nil }
        reportTeamId = team.id
        report = await store.goalReport(teamId: team.id) ?? GoalReport(skills: [], denominators: nil)
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Menu {
                Section("Sort") {
                    ForEach([LibrarySort.custom, .frequency, .alpha, .suggested], id: \.self) { s in
                        Button { pick(s) } label: {
                            if sort == s { Label(menuLabel(s), systemImage: "checkmark") } else { Text(menuLabel(s)) }
                        }
                    }
                }
                Section("Group") {
                    Button { pick(.byskill) } label: {
                        if sort == .byskill { Label(LibrarySort.byskill.label, systemImage: "checkmark") } else { Text(LibrarySort.byskill.label) }
                    }
                }
            } label: {
                pill(sort.label, icon: sort == .byskill ? "square.grid.2x2" : "arrow.up.arrow.down", on: false)
            }
            if sort == .suggested && teams.count > 1 {
                Menu {
                    ForEach(teams) { t in
                        Button { suggestedTeamId = t.id } label: {
                            if t.id == suggestedTeam?.id { Label(t.name, systemImage: "checkmark") } else { Text(t.name) }
                        }
                    }
                } label: {
                    pill(suggestedTeam?.name ?? "Team", icon: "person.3", on: false)
                }
            }
            Spacer(minLength: 0)
            Button { managingTags = true } label: { pill("Skill tags", icon: "tag", on: false) }.buttonStyle(.plain)
            if !availableTags.isEmpty || availablePublishers.count > 1 {
                Button { showFilter = true } label: {
                    pill(filterCount > 0 ? "Filter (\(filterCount))" : "Filter", icon: "line.3.horizontal.decrease", on: filterCount > 0)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func menuLabel(_ s: LibrarySort) -> String {
        s == .suggested && suggestedLocked ? "Suggested (Pro)" : s.label
    }

    private func pick(_ s: LibrarySort) {
        if s == .suggested && suggestedLocked { showSuggestedLocked = true; return }
        showSuggestedLocked = false
        sortRaw = s.rawValue
    }

    private var activeFilters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(publisherFilter.sorted(), id: \.self) { key in
                    removable(publisherLabel(key), color: ROP.publisher) { publisherFilter.remove(key) }
                }
                ForEach(tagFilter.sorted(), id: \.self) { id in
                    if let t = tagsById[id] { removable(t.name, color: ROP.buttonFill) { tagFilter.remove(id) } }
                }
                Button("Clear all") { tagFilter = []; publisherFilter = [] }
                    .font(.barlow(14)).foregroundStyle(ROP.textMuted).underline()
            }
        }
    }

    @ViewBuilder
    private func sportSection(_ sport: String) -> some View {
        let drills = visible.filter { $0.sport == sport }
        GroupHeaderRow(label: sport, count: drills.count, collapsed: collapsed.contains(sport), tint: false) { toggle(sport) }
        if !collapsed.contains(sport) {
            if sort == .byskill {
                ForEach(categoryGroups(drills), id: \.id) { g in
                    let key = "\(sport)|\(g.id)"
                    GroupHeaderRow(label: g.name, count: g.drills.count, collapsed: collapsed.contains(key), tint: true,
                                   muted: g.id == "untagged") { toggle(key) }
                    if !collapsed.contains(key) {
                        // A drill can sit under several categories: key rows by both.
                        ForEach(g.drills.map { (key: "\(key)|\($0.id)", drill: $0) }, id: \.key) { row($0.drill) }
                    }
                }
            } else if canDrag {
                let ordered = order(sport, drills)
                ForEach(ordered) { d in
                    row(d)
                        .opacity(dragging == d.id ? 0.4 : 1)
                        .onDrag {
                            dragging = d.id
                            liveOrder[sport] = ordered.map(\.id)
                            return NSItemProvider(object: d.id as NSString)
                        }
                        .onDrop(of: [.text], delegate: DrillDropDelegate(target: d.id, sport: sport, order: $liveOrder,
                                                                          dragging: $dragging, commit: commitDrag))
                }
            } else {
                ForEach(sorted(drills)) { d in row(d) }
            }
        }
    }

    /// Custom order, or the order mid-drag.
    private func order(_ sport: String, _ drills: [Drill]) -> [Drill] {
        let base = sorted(drills)
        guard let ids = liveOrder[sport] else { return base }
        let byId = Dictionary(base.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let known = ids.compactMap { byId[$0] }
        return known + base.filter { !ids.contains($0.id) }
    }

    private func commitDrag() {
        guard let id = dragging, let sport = lib.drills.first(where: { $0.id == id })?.sport else { dragging = nil; return }
        dragging = nil
        guard let ids = liveOrder[sport] else { return }
        let before = sorted(lib.drills.filter { $0.sport == sport }).map(\.id)
        guard ids != before else { liveOrder[sport] = nil; return }
        Task {
            await store.reorderDrills(ids)
            liveOrder[sport] = nil
        }
    }

    private func toggle(_ key: String) {
        if collapsed.contains(key) { collapsed.remove(key) } else { collapsed.insert(key) }
    }

    private func row(_ d: Drill) -> some View {
        NavigationLink(value: d) {
            LibraryDrillRow(drill: d, tags: d.skillTagIds.compactMap { tagsById[$0]?.name },
                            from: d.publisherKey == "self" ? nil : publisherLabel(d.publisherKey),
                            uses: sort == .frequency ? (lib.usage[d.id] ?? 0) : nil)
        }
        .buttonStyle(.plain)
        .openRow(.drill, d.id)
        // NavigationLink keeps its label while the value is unchanged, so a
        // row would keep another sort's details: a fresh row per sort.
        .id("\(sortRaw)|\(d.id)")
    }

    private func pill(_ title: String, icon: String, on: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 12, weight: .semibold))
            Text(title.uppercased()).font(.condensed(14, .bold)).tracking(0.7).lineLimit(1)
        }
        .padding(.horizontal, 12).frame(minHeight: 38)
        .foregroundStyle(on ? .white : ROP.inkSoft)
        .background(on ? ROP.buttonFill : ROP.surfaceSoft, in: RoundedRectangle(cornerRadius: ROP.radiusMedium))
        .overlay(RoundedRectangle(cornerRadius: ROP.radiusMedium).stroke(on ? .clear : ROP.border, lineWidth: 1))
    }

    private func removable(_ title: String, color: Color, remove: @escaping () -> Void) -> some View {
        Button(action: remove) {
            HStack(spacing: 4) {
                Text(title).font(.condensed(14, .bold))
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .foregroundStyle(.white)
            .background(color, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Remove filter \(title)")
    }
}

extension ROP {
    /// The website's publisher purple (#7c3aed), for "From …" labels.
    static let publisher = Color(hex: 0x7C3AED)
}

/// The website's GroupHeader: label, count, chevron; tint for a skill
/// category inside a sport, muted for Untagged.
struct GroupHeaderRow: View {
    let label: String
    let count: Int
    let collapsed: Bool
    let tint: Bool
    var muted = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(label.uppercased())
                    .font(.condensed(tint ? 14 : 16, .black))
                    .tracking(tint ? 1.2 : 0.8)
                    .foregroundStyle(muted ? ROP.textDim : ROP.field)
                Text("\(count) drill\(count == 1 ? "" : "s")").font(.barlow(13)).foregroundStyle(ROP.textDim)
                Spacer()
                Image(systemName: collapsed ? "chevron.down" : "chevron.up")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(ROP.textDim)
            }
            .padding(.horizontal, tint ? 10 : 14).padding(.vertical, tint ? 7 : 12)
            .background(tint ? (muted ? ROP.surfaceSoft : ROP.fieldTint) : ROP.surface,
                        in: RoundedRectangle(cornerRadius: tint ? ROP.radiusMedium : ROP.radiusLarge))
            .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).strokeBorder(tint ? .clear : ROP.border, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, tint ? 2 : 8)
        .accessibilityLabel("\(label), \(count) drills, \(collapsed ? "collapsed" : "expanded")")
    }
}

struct LibraryDrillRow: View {
    let drill: Drill
    let tags: [String]
    let from: String?
    let uses: Int?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(drill.name).font(.condensed(19, .bold)).foregroundStyle(ROP.ink)
                    if drill.isPrivate {
                        Image(systemName: "lock").font(.system(size: 11, weight: .semibold)).foregroundStyle(ROP.textDim)
                            .accessibilityLabel("Private")
                    }
                    if !drill.sharedOrgIds.isEmpty {
                        Text("SHARED").font(.condensed(11, .bold)).tracking(0.8)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .foregroundStyle(ROP.field).background(ROP.fieldTint, in: Capsule())
                    }
                }
                if let from { Text("From \(from)").font(.barlow(13)).foregroundStyle(ROP.publisher) }
                if let desc = drill.description, !desc.isEmpty {
                    Text(desc).font(.barlow(14)).foregroundStyle(ROP.textMuted).lineLimit(2)
                }
                if let uses {
                    Text(uses == 0 ? "Not run in the last 12 months" : "Run \(uses)× in the last 12 months")
                        .font(.barlow(13)).foregroundStyle(ROP.fieldAccent)
                }
                if !tags.isEmpty { TagChips(names: tags, limit: 4).padding(.top, 2) }
            }
            Spacer(minLength: 0)
            if let m = drill.durationMinutes { Text("\(m) min").font(.mono(13, .medium)).foregroundStyle(ROP.field) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ROP.surface, in: RoundedRectangle(cornerRadius: ROP.radiusLarge))
        .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).stroke(ROP.border, lineWidth: 1))
        .contentShape(Rectangle())
    }
}

/// Skill-tag chips, wrapping; "+n more" past the limit.
struct TagChips: View {
    let names: [String]
    var limit = Int.max

    var body: some View {
        let shown = Array(names.prefix(limit))
        FlowLayout(spacing: 4) {
            ForEach(shown, id: \.self) { chip($0) }
            if names.count > shown.count { chip("+\(names.count - shown.count) more") }
        }
    }

    private func chip(_ text: String) -> some View {
        Text(text).font(.barlow(12, .medium))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .foregroundStyle(ROP.field)
            .background(ROP.fieldTint, in: Capsule())
            .overlay(Capsule().stroke(ROP.fieldTintBorder, lineWidth: 0.5))
    }
}

/// Lays children out left to right, wrapping onto new lines.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        return CGSize(width: rows.map(\.width).max() ?? 0, height: rows.last.map { $0.y + $0.height } ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for i in row.items {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: bounds.minY + row.y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0; var y: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            if !rows[rows.count - 1].items.isEmpty && rows[rows.count - 1].width + spacing + size.width > width {
                let last = rows[rows.count - 1]
                rows.append(Row(y: last.y + last.height + spacing))
            }
            let gap = rows[rows.count - 1].items.isEmpty ? 0 : spacing
            rows[rows.count - 1].items.append(i)
            rows[rows.count - 1].width += gap + size.width
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
        }
        return rows
    }
}

/// The website's Filter Drills modal: publisher (when there's more than
/// one) and skill tags, each with counts; tag search past eight tags.
struct LibraryFilterSheet: View {
    let tags: [SkillTag]
    let tagCounts: [String: Int]
    let publishers: [(key: String, label: String, count: Int)]
    @Binding var tagFilter: Set<String>
    @Binding var publisherFilter: Set<String>
    @State private var tagSearch = ""
    @Environment(\.dismiss) private var dismiss

    private var shownTags: [SkillTag] {
        let q = tagSearch.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? tags : tags.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if publishers.count > 1 {
                        SectionLabel("Publisher")
                        FlowLayout(spacing: 6) {
                            ForEach(publishers, id: \.key) { p in
                                chip(p.label, count: p.count, on: publisherFilter.contains(p.key), color: ROP.publisher) {
                                    if publisherFilter.contains(p.key) { publisherFilter.remove(p.key) } else { publisherFilter.insert(p.key) }
                                }
                            }
                        }
                        .padding(.bottom, 6)
                    }
                    SectionLabel("Skill tags")
                    if tags.count > 8 {
                        TextField("Search skill tags", text: $tagSearch).textFieldStyle(ROPTextFieldStyle())
                    }
                    if tags.isEmpty {
                        Text("None of your drills have skill tags yet.").font(.barlow(15)).foregroundStyle(ROP.textDim)
                    } else if shownTags.isEmpty {
                        Text("No skill tags match \"\(tagSearch)\".").font(.barlow(15)).foregroundStyle(ROP.textDim)
                    }
                    FlowLayout(spacing: 6) {
                        ForEach(shownTags) { t in
                            chip(t.name, count: tagCounts[t.id] ?? 0, on: tagFilter.contains(t.id), color: ROP.buttonFill) {
                                if tagFilter.contains(t.id) { tagFilter.remove(t.id) } else { tagFilter.insert(t.id) }
                            }
                        }
                    }
                }
                .padding(16)
            }
            .background(ROP.canvas)
            .navigationTitle("Filter drills")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !tagFilter.isEmpty || !publisherFilter.isEmpty {
                        Button("Clear all") { tagFilter = []; publisherFilter = [] }
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func chip(_ title: String, count: Int, on: Bool, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title).font(.condensed(15, .bold))
                Text("\(count)").font(.mono(12)).opacity(0.7)
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .foregroundStyle(on ? .white : ROP.inkSoft)
            .background(on ? color : ROP.surface, in: Capsule())
            .overlay(Capsule().stroke(on ? .clear : ROP.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct DrillDropDelegate: DropDelegate {
    let target: String
    let sport: String
    @Binding var order: [String: [String]]
    @Binding var dragging: String?
    let commit: () -> Void

    func dropEntered(info: DropInfo) {
        guard let d = dragging, d != target, var list = order[sport],
              let from = list.firstIndex(of: d), let to = list.firstIndex(of: target) else { return }
        withAnimation(.easeInOut(duration: 0.15)) {
            list.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
            order[sport] = list
        }
    }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool { commit(); return true }
}

struct DrillDetailView: View {
    private let initial: Drill
    @ObservedObject var store: AppStore
    @ObservedObject var benchmarks: BenchmarksModel
    @State private var editing = false
    @State private var benchmarkFrom: BenchmarkEditorMode?
    @Environment(\.dismiss) private var dismiss

    init(drill: Drill, store: AppStore, benchmarks: BenchmarksModel) {
        self.initial = drill
        self.store = store
        self.benchmarks = benchmarks
    }

    /// The drill as it is now (after an edit), not as it was opened.
    private var drill: Drill { lib.drills.first { $0.id == initial.id } ?? initial }
    private var lib: LibraryData { store.data.library }

    private var grouping: String? {
        switch drill.grouping {
        case "partners": return "Partners"
        case "groups": return "\(drill.numGroups ?? 2) groups"
        case "whole": return "Whole team"
        default: return nil
        }
    }

    private var tagsByCategory: [(name: String, tags: [String])] {
        let tags = drill.skillTagIds.compactMap { id in lib.tags.first { $0.id == id } }
        let groups = Dictionary(grouping: tags) { $0.categoryId ?? "" }
        return groups.map { key, value in
            let cat = lib.categories.first { $0.id == key }
            return (name: cat?.name ?? "Skills", order: cat?.sortOrder ?? 0, tags: value.map(\.name).sorted())
        }
        .sorted { $0.order < $1.order }
        .map { (name: $0.name, tags: $0.tags) }
    }

    private func needs(gear: Bool) -> [String] {
        drill.equipmentIds.compactMap { id in lib.assets.first { $0.id == id && $0.isGear == gear }?.name }
    }

    private var from: String? {
        if let id = drill.copiedFromCatalogId { return lib.catalogs.first { $0.id == id }?.publisherName ?? "Public Library" }
        if let id = drill.copiedFromOrganizationId { return lib.orgs.first { $0.id == id }?.name.map { "\($0) Library" } ?? "An org library" }
        if let id = drill.copiedFromOwnerUserId { return lib.coaches.first { $0.id == id }?.name ?? "A coach" }
        return nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(drill.name).font(.condensed(30, .black)).foregroundStyle(ROP.ink)
                HStack(spacing: 8) {
                    SectionLabel(drill.sport, color: ROP.fieldAccent)
                    if let m = drill.durationMinutes { Text("· \(m) min").font(.mono(13)).foregroundStyle(ROP.textMuted) }
                    if let grouping { Text("· \(grouping)").font(.barlow(14)).foregroundStyle(ROP.textMuted) }
                }
                if let from { Text("From \(from)").font(.barlow(14)).foregroundStyle(ROP.publisher) }
                if drill.isPrivate || !drill.sharedOrgIds.isEmpty || lib.usage[drill.id] != nil {
                    VStack(alignment: .leading, spacing: 4) {
                        if drill.isPrivate {
                            Label("Private: hidden from coaches you share your library with", systemImage: "lock")
                        }
                        if !drill.sharedOrgIds.isEmpty {
                            let names = drill.sharedOrgIds.map { id in lib.orgs.first { $0.id == id }?.name ?? "an organization" }
                            Label("Shared with \(names.joined(separator: ", "))", systemImage: "person.2")
                        }
                        if let n = lib.usage[drill.id] {
                            Label(n == 0 ? "Not run in the last 12 months" : "Run \(n)× in the last 12 months", systemImage: "chart.bar")
                        }
                    }
                    .font(.barlow(14)).foregroundStyle(ROP.textMuted)
                }
                if let d = drill.description, !d.isEmpty {
                    Card {
                        SectionLabel("Description")
                        Text(d).font(.barlow(16)).foregroundStyle(ROP.inkSoft)
                    }
                }
                if let cp = drill.coachingPoints, !cp.isEmpty {
                    Card {
                        SectionLabel("Coaching focus")
                        Text(cp).font(.barlow(16)).foregroundStyle(ROP.inkSoft)
                    }
                }
                let team = needs(gear: false), gear = needs(gear: true)
                if !team.isEmpty || !gear.isEmpty {
                    Card {
                        SectionLabel("Needs")
                        ForEach([("Team equipment", team), ("Player gear", gear)].filter { !$0.1.isEmpty }, id: \.0) { title, names in
                            Text(title).font(.condensed(15, .bold)).foregroundStyle(ROP.ink)
                            TagChips(names: names)
                        }
                    }
                }
                if !tagsByCategory.isEmpty {
                    Card {
                        SectionLabel("Skill tags")
                        ForEach(tagsByCategory, id: \.name) { group in
                            Text(group.name).font(.condensed(15, .bold)).foregroundStyle(ROP.ink)
                            TagChips(names: group.tags)
                        }
                    }
                }
                DrillBenchmarksCard(store: store, benchmarks: benchmarks, drill: drill) { benchmarkFrom = .fromDrill(drill) }
            }
            .padding(16)
            .readableWidth()
        }
        .background(ROP.canvas)
        .openDetail(.drill, initial.id)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Edit") { editing = true }
            }
        }
        .sheet(isPresented: $editing) { DrillEditor(store: store, drill: drill, onDeleted: { dismiss() }) }
        .sheet(item: $benchmarkFrom) { mode in BenchmarkEditor(store: store, mode: mode) { Task { await benchmarks.load(store) } } }
    }
}

/// Custom order with drag handles, one sport at a time on the page.
struct ReorderDrillsSheet: View {
    @ObservedObject var store: AppStore
    @State var groups: [(sport: String, drills: [Drill])]
    @State private var changed: Set<String> = []
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss

    init(store: AppStore, groups: [(sport: String, drills: [Drill])]) {
        self.store = store
        _groups = State(initialValue: groups)
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(groups.indices, id: \.self) { i in
                    ROPSection(groups[i].sport) {
                        ForEach(groups[i].drills) { d in
                            Text(d.name).font(.condensed(18, .bold)).foregroundStyle(ROP.ink)
                        }
                        .onMove { from, to in
                            groups[i].drills.move(fromOffsets: from, toOffset: to)
                            changed.insert(groups[i].sport)
                        }
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .ropForm()
            .navigationTitle("Reorder drills")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView() } else { Button("Done") { save() }.fontWeight(.semibold) }
                }
            }
        }
        .interactiveDismissDisabled(saving)
    }

    private func save() {
        guard !changed.isEmpty else { dismiss(); return }
        saving = true
        Task {
            for g in groups where changed.contains(g.sport) { await store.reorderDrills(g.drills.map(\.id)) }
            dismiss()
        }
    }
}
