import SwiftUI

/// Where a drill can come from: the coach's own library, other coaches (and
/// organizations) who share theirs, or the public library.
enum DrillSource: String, CaseIterable {
    case mine, others, publicLibrary

    var label: String {
        switch self {
        case .mine: return "My library"
        case .others: return "Other coaches"
        case .publicLibrary: return "Public"
        }
    }
    static func key(_ userId: String) -> String { "rop_drill_source_\(userId)" }
}

/// Add a drill to a plan. Opens on the library the last drill came from (the
/// coach's own to begin with). A row opens for the whole drill; + adds it.
struct DrillChooser: View {
    @ObservedObject var store: AppStore
    let sport: String?
    let onPick: (Drill) -> Void
    /// Stays open so several drills can go in.
    var stays = false
    /// Beside the plan on iPad.
    var inPanel = false
    /// The library part of AddDrillsView: no bar of its own.
    var drawer = false
    /// Only the drawer's top is showing, so its list stays put.
    var tucked = false
    /// Drills for one skill category (a goal the coach tapped).
    @Binding var category: String?
    var onWake: () -> Void = {}
    var onPullDown: () -> Void = {}

    @StateObject private var explore = ExploreModel()
    @AppStorage private var lastUsed: DrillSource
    @State private var source: DrillSource
    @State private var query = ""
    @State private var skill: String?
    @State private var open: Set<String> = []
    @State private var added: [String: Int] = [:]
    @State private var adding: String?
    @State private var asking: Drill?
    @State private var needed: [Asset] = []
    @State private var missing: [Asset] = []
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(store: AppStore, sport: String?, onPick: @escaping (Drill) -> Void, stays: Bool = false, inPanel: Bool = false,
         drawer: Bool = false, tucked: Bool = false, category: Binding<String?> = .constant(nil),
         onWake: @escaping () -> Void = {}, onPullDown: @escaping () -> Void = {}) {
        self.store = store; self.sport = sport; self.onPick = onPick; self.stays = stays; self.inPanel = inPanel
        self.drawer = drawer; self.tucked = tucked; _category = category; self.onWake = onWake; self.onPullDown = onPullDown
        let key = DrillSource.key(store.userId)
        _lastUsed = AppStorage(wrappedValue: .mine, key)
        _source = State(initialValue: UserDefaults.standard.string(forKey: key).flatMap(DrillSource.init) ?? .mine)
    }

    private var lib: LibraryData { store.data.library }

    // MARK: What to show

    private struct Shelf: Identifiable { let title: String?; let drills: [Drill]; var id: String { title ?? "" } }

    private var pool: [Drill] {
        switch source {
        case .mine: return lib.drills
        // As on the website: only this team's sport, and General.
        case .others: return (explore.data?.sharedDrills ?? []).filter(fits)
        case .publicLibrary: return (explore.data?.publicDrills ?? []).filter(fits)
        }
    }
    private func fits(_ d: Drill) -> Bool { sport == nil || d.sport == sport || d.sport == "General" }

    private func matches(_ d: Drill) -> Bool {
        if let skill, !tags(d).contains(skill) { return false }
        if let category, !d.skillTagIds.contains(where: { id in lib.tags.first { $0.id == id }?.categoryId == category }) { return false }
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty || d.name.localizedCaseInsensitiveContains(q) || tags(d).contains { $0.localizedCaseInsensitiveContains(q) }
    }

    private var shelves: [Shelf] {
        let found = pool.filter(matches)
        func byName(_ a: Drill, _ b: Drill) -> Bool { a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending }
        func grouped(_ title: (Drill) -> String) -> [Shelf] {
            Dictionary(grouping: found, by: title).map { Shelf(title: $0.key, drills: $0.value.sorted(by: byName)) }
                .sorted { ($0.title ?? "") < ($1.title ?? "") }
        }
        switch source {
        case .mine:
            let drills = found.sorted { a, b in
                let sa = a.sport == sport, sb = b.sport == sport
                return sa != sb ? sa : byName(a, b)
            }
            return drills.isEmpty ? [] : [Shelf(title: nil, drills: drills)]
        case .others: return grouped(owner)
        case .publicLibrary:
            return grouped { d in
                let categories = d.skillTagIds.compactMap { id in lib.tags.first { $0.id == id }?.categoryId }
                return lib.categories.first { categories.contains($0.id) }?.name ?? "More drills"
            }
        }
    }

    private func owner(_ d: Drill) -> String {
        if let org = d.organizationId { return explore.data?.orgNames[org] ?? "Organization" }
        return d.ownerUserId.flatMap { explore.data?.coachNames[$0.lowercased()] } ?? "Another coach"
    }

    private func tags(_ d: Drill) -> [String] { d.skillTagIds.compactMap { id in lib.tags.first { $0.id == id }?.name } }

    // MARK: Screen

    var body: some View {
        Group {
            if drawer {
                VStack(spacing: 8) {
                    VStack(spacing: 8) {
                        ROPSearchField(prompt: "Search drills or skills", text: $query)
                        ROPSegmented(items: DrillSource.allCases.map { ($0, $0.label) }, selection: $source)
                    }
                    .padding(.horizontal, 16)
                    list
                        .contentMargins(.top, 0, for: .scrollContent)
                        .scrollDisabled(tucked)
                        .scrollDismissesKeyboard(.immediately)
                        .modifier(PullPastTop(action: onPullDown))
                }
                .onChange(of: query) { onWake() }
                .onChange(of: source) { onWake() }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in onWake() }
            } else {
                NavigationStack {
                    list
                        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search drills or skills")
                        .navigationTitle("Add from library")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            if !inPanel {
                                let n = added.values.reduce(0, +)
                                ToolbarItem(placement: n > 0 ? .confirmationAction : .cancellationAction) {
                                    Button(n > 0 ? "Done (\(n))" : "Cancel") { dismiss() }
                                }
                            }
                        }
                }
            }
        }
        .sensoryFeedback(.success, trigger: added)
        .task(id: source) { if source != .mine { await explore.load(store) } }
        .onChange(of: source) { skill = nil }
        .onChange(of: category) { skill = nil }
        .ropConfirm("This drill needs equipment you don\u{2019}t have", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { drill in
            Button("Add with equipment") { finish(drill, haveIt: true) }
            Button("Add anyway") { finish(drill, haveIt: false) }
        } message: { _ in
            Text("Missing: \(missing.map(\.name).joined(separator: ", ")). Add \(missing.count == 1 ? "it" : "them") to your equipment, or add the drill and sort out equipment later.")
        }
        .alert("Couldn\u{2019}t add the drill", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private var list: some View {
            List {
                Section {
                    VStack(spacing: 10) {
                        if !drawer { ROPSegmented(items: DrillSource.allCases.map { ($0, $0.label) }, selection: $source) }
                        if let category { categoryChip(category) }
                        else if !skills.isEmpty { skillMenu }
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                }
                let shelves = shelves
                if source != .mine, explore.data == nil {
                    status(explore.error ?? "", loading: explore.error == nil)
                } else if shelves.isEmpty {
                    status(emptyMessage, loading: false)
                }
                ForEach(shelves) { shelf in
                    Section {
                        ForEach(shelf.drills) { d in row(d).ropRow() }
                    } header: { if let t = shelf.title { SectionLabel(t).textCase(nil) } }
                }
            }
            .ropForm()
    }

    private func categoryChip(_ id: String) -> some View {
        Button { withAnimation(.snappy) { category = nil } } label: {
            HStack(spacing: 7) {
                Image(systemName: "target").font(.system(size: 13, weight: .bold))
                Text("\(categoryName(id)) drills").font(.barlow(15, .semibold))
                Image(systemName: "xmark").font(.system(size: 11, weight: .bold))
            }
            .foregroundStyle(.white).padding(.horizontal, 13).frame(minHeight: 34).background(ROP.buttonFill, in: Capsule())
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows every drill again")
    }
    private func categoryName(_ id: String) -> String { lib.categories.first { $0.id == id }?.name ?? "Skill" }

    private var skills: [String] { Set(pool.flatMap(tags)).sorted() }

    private var skillMenu: some View {
        Menu {
            Picker("Skill", selection: $skill) {
                Text("All skills").tag(String?.none)
                ForEach(skills, id: \.self) { Text($0).tag(Optional($0)) }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease").font(.system(size: 13, weight: .bold))
                Text(skill ?? "All skills").font(.barlow(15, .semibold))
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                Spacer(minLength: 0)
            }
            .foregroundStyle(ROP.field).frame(minHeight: 32).contentShape(Rectangle())
        }
    }

    private var emptyMessage: String {
        if let category, query.isEmpty {
            return "No \(categoryName(category)) drills here. " + (source == .mine ? "Look in Public, or tag your own drills with it." : "Try another library.")
        }
        if !query.isEmpty || skill != nil { return "No drills match." }
        switch source {
        case .mine: return "No drills in your library yet. Look in Public for ready-made ones."
        case .others: return "No other coach is sharing drills for this sport with you yet."
        case .publicLibrary: return "No public drills for this sport yet."
        }
    }

    private func status(_ text: String, loading: Bool) -> some View {
        Group {
            if loading { ProgressView().frame(maxWidth: .infinity, minHeight: 80) }
            else { Text(text).font(.barlow(15)).foregroundStyle(ROP.textMuted).frame(maxWidth: .infinity, alignment: .leading) }
        }
        .listRowBackground(Color.clear).listRowSeparator(.hidden)
    }

    /// Closed: name, minutes and skills. Open: the rest of the drill.
    private func row(_ d: Drill) -> some View {
        let isOpen = open.contains(d.id), names = tags(d)
        return HStack(alignment: .top, spacing: 12) {
            Button { withAnimation(.snappy) { if isOpen { open.remove(d.id) } else { open.insert(d.id) } } } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(d.name).font(.condensed(18, .bold)).foregroundStyle(ROP.ink).multilineTextAlignment(.leading)
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(ROP.textDim)
                            .rotationEffect(.degrees(isOpen ? 180 : 0))
                        Spacer(minLength: 4)
                        if let m = d.durationMinutes { Text("\(m) min").font(.mono(13)).foregroundStyle(ROP.field) }
                    }
                    if !names.isEmpty { TagChips(names: names, limit: isOpen ? .max : 3) }
                    if isOpen { DrillDetails(store: store, drill: d) }
                }
                .contentShape(Rectangle())
            }
            .accessibilityHint(isOpen ? "Hides the details" : "Shows the details")
            Button { pick(d) } label: {
                Group {
                    if adding == d.id { ProgressView() }
                    else {
                        Image(systemName: added[d.id] == nil ? "plus.circle.fill" : "checkmark.circle.fill")
                            .font(.system(size: 28)).foregroundStyle(ROP.field)
                    }
                }
                .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .disabled(adding != nil)
            .accessibilityLabel("Add \(d.name)")
            .accessibilityValue(added[d.id].map { "Added \($0) time\($0 == 1 ? "" : "s")" } ?? "")
        }
        .buttonStyle(.borderless)
        .padding(.trailing, -10)
    }

    // MARK: Adding

    /// Someone else's drill lists their equipment, so it's matched to mine by
    /// name first (addActChecked on the website).
    private func pick(_ d: Drill) {
        guard source != .mine, !d.equipmentIds.isEmpty else { return add(d) }
        adding = d.id
        Task {
            needed = await store.sourceAssets(for: d)
            missing = store.missingEquipment(needed)
            if missing.isEmpty { finish(d, haveIt: true) } else { adding = nil; asking = d }
        }
    }

    private func finish(_ drill: Drill?, haveIt: Bool) {
        guard var d = drill else { return }
        adding = d.id
        Task {
            do {
                d.equipmentIds = try await store.myEquipment(matching: needed, sport: d.sport, acquired: haveIt)
                add(d)
            } catch { self.error = libraryErrorMessage(error) }
            adding = nil
        }
    }

    private func add(_ d: Drill) {
        onPick(d)
        lastUsed = source
        added[d.id, default: 0] += 1
        if !stays { dismiss() }
    }
}

/// The rest of a drill, in place.
private struct DrillDetails: View {
    @ObservedObject var store: AppStore
    let drill: Drill
    @State private var needs: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            part("Description", drill.description)
            part("Coaching focus", drill.coachingPoints)
            part("Needs", needs.joined(separator: ", "))
            if (drill.description ?? "").isEmpty, (drill.coachingPoints ?? "").isEmpty, drill.equipmentIds.isEmpty {
                Text("No details on this drill.").font(.barlow(14)).foregroundStyle(ROP.textDim)
            }
        }
        .padding(.top, 4)
        .task {
            let mine = drill.equipmentIds.compactMap { id in store.data.library.assets.first { $0.id == id }?.name }
            needs = mine.count == drill.equipmentIds.count ? mine : await store.sourceAssets(for: drill).map(\.name)
        }
    }

    @ViewBuilder private func part(_ title: String, _ text: String?) -> some View {
        if let text = text?.nilIfBlank {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.condensed(13, .bold)).foregroundStyle(ROP.textDim)
                Text(text).font(.barlow(15)).foregroundStyle(ROP.inkSoft).multilineTextAlignment(.leading)
            }
        }
    }
}

/// Pulling the list down past its first drill opens the plan, the way a
/// sheet closes.
private struct PullPastTop: ViewModifier {
    let action: () -> Void
    @State private var pulled = false
    @State private var touching = false

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top < -64 } action: { _, now in
                    pulled = now
                    if now, touching { action() }
                }
                .onScrollPhaseChange { _, phase in touching = phase == .interacting }
        } else { content }
    }
}
