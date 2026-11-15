import SwiftUI

// Practice Builder: create a practice or edit one, the website's Builder in
// a phone-sized shape. Details (team, when, how long, where, notes), then
// the run of practice: drills from My Drills, a template's activities,
// custom activities, water breaks and station blocks; reorder, edit, remove.
//
// Saves the way the website's savePracticeTree does (practices, then
// practice_activities / station_blocks / stations / equipment, same
// columns and tag snapshots), but only writes the columns it edits on rows
// that already exist, so a scrimmage, benchmark, checklist, station coach
// or group setup made on the website survives an edit here untouched.

// MARK: - Model

struct BuilderStation: Identifiable, Equatable {
    var id = "new:" + UUID().uuidString
    var name = ""
    var libraryId: String?
    var description: String?
    var coachingPoints: String?
    var equipment: [String] = []
    var isNew: Bool { id.hasPrefix("new:") }
}

struct BuilderActivity: Identifiable, Equatable {
    var id = "new:" + UUID().uuidString
    var type = "activity"
    var name = ""
    var minutes = 10
    var description: String?
    var coachingPoints: String?
    var libraryId: String?
    var equipment: [String] = []
    // Station blocks.
    var blockId: String?
    var stationMinutes = 10
    var transitionMinutes = 2
    var rotate = true
    var stations: [BuilderStation] = []

    var isNew: Bool { id.hasPrefix("new:") }
    var isBlock: Bool { type == "station_block" }
    /// Only activities and breaks are fully editable here; the rest keep
    /// their website setup and only take a new name and length.
    var isSimple: Bool { type == "activity" || type == "break" }

    var totalMinutes: Int {
        guard isBlock else { return minutes }
        let n = stations.count
        return n * stationMinutes + (rotate ? max(0, n - 1) * transitionMinutes : 0)
    }

    var label: String {
        if !name.trimmingCharacters(in: .whitespaces).isEmpty { return name }
        switch type {
        case "station_block": return "Stations"
        case "scrimmage": return "Scrimmage"
        case "benchmark": return "Benchmark"
        case "checklist": return "Checklist"
        case "break": return "Water Break"
        default: return "Activity"
        }
    }

    static func from(_ d: Drill) -> BuilderActivity {
        BuilderActivity(name: d.name, minutes: d.durationMinutes ?? 10, description: d.description,
                        coachingPoints: d.coachingPoints, libraryId: d.id, equipment: d.equipmentIds)
    }
}

struct BuilderLocation: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let address: String?
}

/// The practice row plus its tree, as the Builder loads it.
private struct LoadedPractice: Decodable {
    let id: String
    let teamId: String
    let scheduledAt: String?
    let scheduledDurationMinutes: Int?
    let locationId: String?
    let prePracticeNotes: String?
}

private struct LoadedActivity: Decodable {
    struct Station: Decodable {
        let id: String
        let position: Int?
        let name: String?
        let description: String?
        let coachingPoints: String?
        let libraryActivityId: String?
        let archivedAt: String?
    }
    struct Block: Decodable {
        let id: String
        let rotate: Bool?
        let stationDurationSeconds: Int?
        let transitionDurationSeconds: Int?
        let stations: [Station]?
    }
    let id: String
    let position: Int
    let type: String
    let name: String?
    let durationMinutes: Int?
    let description: String?
    let coachingPoints: String?
    let libraryActivityId: String?
    let stationBlocks: Block?

    static let select = "id,position,type,name,duration_minutes,description,coaching_points,library_activity_id,"
        + "station_blocks(id,rotate,station_duration_seconds,transition_duration_seconds,"
        + "stations(id,position,name,description,coaching_points,library_activity_id,archived_at))"

    var builder: BuilderActivity {
        func mins(_ s: Int?, _ fallback: Int) -> Int { (s ?? 0) == 0 ? fallback : max(1, Int((Double(s!) / 60).rounded())) }
        var a = BuilderActivity(id: id, type: type, name: name ?? "", minutes: durationMinutes ?? 0, description: description,
                                coachingPoints: coachingPoints, libraryId: libraryActivityId)
        if let b = stationBlocks {
            a.blockId = b.id
            a.rotate = b.rotate ?? true
            a.stationMinutes = mins(b.stationDurationSeconds, 10)
            a.transitionMinutes = mins(b.transitionDurationSeconds, 2)
            a.stations = (b.stations ?? []).filter { $0.archivedAt == nil }.sorted { ($0.position ?? 0) < ($1.position ?? 0) }
                .map { BuilderStation(id: $0.id, name: $0.name ?? "", libraryId: $0.libraryActivityId,
                                      description: $0.description, coachingPoints: $0.coachingPoints) }
        }
        return a
    }
}

private struct IdRow: Decodable { let id: String }

@MainActor
final class BuilderModel: ObservableObject {
    @Published var teamId: String
    @Published var hasDate = true
    @Published var start: Date
    @Published var durationMinutes = 90
    @Published var locationId: String?
    @Published var notes = ""
    @Published var activities: [BuilderActivity] = []
    @Published var locations: [BuilderLocation] = []
    @Published var loading = false
    @Published var saving = false
    @Published var error: String?
    @Published private(set) var practiceId: String?
    private var baseline = ""

    init(practiceId: String?, teamId: String) {
        self.practiceId = practiceId
        self.teamId = teamId
        // A new practice starts at the next whole hour.
        let cal = Calendar.current
        let nextHour = cal.date(byAdding: .hour, value: 1, to: Date()) ?? Date()
        start = cal.date(bySetting: .minute, value: 0, of: nextHour) ?? nextHour
    }

    var isNew: Bool { practiceId == nil }
    var planMinutes: Int { activities.reduce(0) { $0 + $1.totalMinutes } }
    var hasChanges: Bool { fingerprint != baseline }

    private var fingerprint: String {
        "\(teamId)|\(hasDate)|\(start.timeIntervalSince1970)|\(durationMinutes)|\(locationId ?? "")|\(notes)|"
            + activities.map { "\($0.id),\($0.name),\($0.totalMinutes),\($0.description ?? ""),\($0.coachingPoints ?? ""),\($0.stations.map(\.id))" }.joined(separator: ";")
    }

    func load(_ store: AppStore) async {
        loading = true
        defer { loading = false; baseline = fingerprint }
        guard let api = try? await store.api() else { error = "You're offline. Connect to plan a practice."; return }
        locations = (try? await api.select("locations", ["select": "id,name,address", "archived_at": "is.null", "order": "name"])) ?? []
        guard let practiceId else { return }
        do {
            let rows: [LoadedPractice] = try await api.select("practices", [
                "select": "id,team_id,scheduled_at,scheduled_duration_minutes,location_id,pre_practice_notes", "id": "eq.\(practiceId)"])
            guard let p = rows.first else { error = "This practice couldn't be found."; return }
            teamId = p.teamId
            if let d = Timestamp.parse(p.scheduledAt) { start = d; hasDate = true } else { hasDate = false }
            durationMinutes = p.scheduledDurationMinutes ?? 0
            locationId = p.locationId
            notes = p.prePracticeNotes ?? ""
            let acts: [LoadedActivity] = try await api.select("practice_activities", [
                "select": LoadedActivity.select, "practice_id": "eq.\(practiceId)", "archived_at": "is.null", "order": "position"])
            activities = acts.map(\.builder)
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: Adding

    func add(_ a: BuilderActivity) { activities.append(a) }

    func addTemplate(_ t: PracticeTemplate, store: AppStore) {
        let drills = Dictionary(store.data.library.drills.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for ta in t.activities {
            let drill = ta.libraryActivityId.flatMap { drills[$0] }
            var a = BuilderActivity(type: ta.type == "water_break" ? "break" : ta.type, name: ta.name ?? drill?.name ?? "",
                                    minutes: ta.durationMinutes ?? drill?.durationMinutes ?? 10,
                                    description: ta.description ?? drill?.description, coachingPoints: ta.coachingPoints ?? drill?.coachingPoints,
                                    libraryId: ta.libraryActivityId, equipment: drill?.equipmentIds ?? [])
            // Scrimmage, benchmark and checklist setup lives on the website;
            // here they come in as a plain timed activity with the same name.
            if !["activity", "break", "station_block"].contains(a.type) { a.type = "activity" }
            if ta.type == "station_block" {
                let block = ta.templateStationBlocks?.first
                a.stationMinutes = block?.stationDurationSeconds.map { max(1, $0 / 60) } ?? 10
                a.transitionMinutes = block?.transitionDurationSeconds.map { max(0, $0 / 60) } ?? 2
                a.rotate = block?.rotate ?? true
                a.stations = ta.stations.map { st in
                    let d = st.libraryActivityId.flatMap { drills[$0] }
                    return BuilderStation(name: st.name ?? d?.name ?? "", libraryId: st.libraryActivityId,
                                          description: d?.description, coachingPoints: d?.coachingPoints, equipment: d?.equipmentIds ?? [])
                }
            }
            activities.append(a)
        }
    }

    // MARK: Saving

    /// Returns the practice id once everything is saved.
    func save(_ store: AppStore) async -> String? {
        guard !saving else { return nil }
        saving = true
        error = nil
        defer { saving = false }
        do {
            let api = try await store.api()
            let loc = locations.first { $0.id == locationId }
            var row: [String: Any] = [
                "location_id": orNull(locationId),
                "scheduled_at": hasDate ? ISO8601DateFormatter().string(from: start) as Any : NSNull() as Any,
                "status": hasDate ? "scheduled" : "draft",
                "scheduled_duration_minutes": durationMinutes > 0 ? durationMinutes as Any : NSNull() as Any,
                "pre_practice_notes": orNull(notes.nilIfBlank),
                "location_name_snapshot": orNull(loc?.name),
                "location_address_snapshot": orNull(loc?.address),
                "last_edited_by": store.userId,
            ]
            var pid = practiceId
            if let id = pid {
                try await api.patch("practices", filter: ["id": "eq.\(id)"], values: row)
            } else {
                row["team_id"] = teamId
                row["created_by"] = store.userId
                let created: [IdRow] = try await api.insert("practices", row, select: "id")
                guard let id = created.first?.id else { throw LiveAPI.Failure(message: "The practice wasn't saved.") }
                pid = id
                practiceId = id   // a retry after a later failure updates, never duplicates
            }
            try await saveTree(api, practiceId: pid!)
            baseline = fingerprint
            await store.refresh()
            return pid
        } catch {
            self.error = libraryErrorMessage(error)
            return nil
        }
    }

    private func saveTree(_ api: LiveAPI, practiceId: String) async throws {
        let existing: [IdRow] = try await api.select("practice_activities", [
            "select": "id", "practice_id": "eq.\(practiceId)", "archived_at": "is.null"])

        // Tag snapshots (Goals & Insights keeps working if a drill is deleted later).
        let libraryIds = Set(activities.compactMap(\.libraryId) + activities.flatMap { $0.stations.compactMap(\.libraryId) })
        var tagsByDrill: [String: [String]] = [:]
        if !libraryIds.isEmpty {
            struct TagRow: Decodable { let activityLibraryId: String; let skillTagId: String }
            let tags: [TagRow] = try await api.select("drill_tags", [
                "select": "activity_library_id,skill_tag_id", "activity_library_id": "in.(\(libraryIds.joined(separator: ",")))"])
            for t in tags { tagsByDrill[t.activityLibraryId, default: []].append(t.skillTagId) }
        }
        func snapshot(_ libraryId: String?) -> Any { libraryId.flatMap { tagsByDrill[$0] }.map { $0 as Any } ?? NSNull() }

        var keep = Set<String>()
        for (i, a) in activities.enumerated() {
            var values: [String: Any] = [
                "position": i, "name": orNull(a.name.nilIfBlank),
                "duration_minutes": (a.isBlock || a.minutes <= 0) ? NSNull() as Any : a.minutes as Any,
            ]
            if a.isSimple || a.isNew {
                values["description"] = orNull(a.description?.nilIfBlank)
                values["coaching_points"] = orNull(a.coachingPoints?.nilIfBlank)
                values["library_activity_id"] = orNull(a.libraryId)
                values["tag_snapshot"] = snapshot(a.libraryId)
            }
            var actId = a.id
            if a.isNew {
                values["practice_id"] = practiceId
                values["type"] = a.type
                values["grouping"] = "whole"
                let created: [IdRow] = try await api.insert("practice_activities", values, select: "id")
                guard let id = created.first?.id else { throw LiveAPI.Failure(message: "An activity wasn't saved.") }
                actId = id
                if !a.equipment.isEmpty {
                    try await api.insertRows("practice_activity_equipment", a.equipment.map { ["practice_activity_id": id, "asset_id": $0] })
                }
            } else {
                try await api.patch("practice_activities", filter: ["id": "eq.\(actId)"], values: values)
            }
            keep.insert(actId)
            if a.isBlock { try await saveBlock(api, activityId: actId, a, snapshot: snapshot) }
        }
        let now = ISO8601DateFormatter().string(from: Date())
        for e in existing where !keep.contains(e.id) {
            try await api.patch("practice_activities", filter: ["id": "eq.\(e.id)"], values: ["archived_at": now])
        }
    }

    private func saveBlock(_ api: LiveAPI, activityId: String, _ a: BuilderActivity, snapshot: (String?) -> Any) async throws {
        let blockValues: [String: Any] = [
            "rotate": a.rotate, "station_duration_seconds": a.stationMinutes * 60, "transition_duration_seconds": a.transitionMinutes * 60,
        ]
        var blockId = a.blockId
        if blockId == nil {
            let found: [IdRow] = try await api.select("station_blocks", ["select": "id", "practice_activity_id": "eq.\(activityId)"])
            blockId = found.first?.id
        }
        if let blockId {
            try await api.patch("station_blocks", filter: ["id": "eq.\(blockId)"], values: blockValues)
        } else {
            var v = blockValues
            v["practice_activity_id"] = activityId
            let created: [IdRow] = try await api.insert("station_blocks", v, select: "id")
            blockId = created.first?.id
        }
        guard let blockId else { throw LiveAPI.Failure(message: "The stations weren't saved.") }
        let existing: [IdRow] = try await api.select("stations", ["select": "id", "station_block_id": "eq.\(blockId)", "archived_at": "is.null"])
        var keep = Set<String>()
        for (i, st) in a.stations.enumerated() {
            var v: [String: Any] = [
                "position": i, "name": orNull(st.name.nilIfBlank),
                "description": orNull(st.description?.nilIfBlank), "coaching_points": orNull(st.coachingPoints?.nilIfBlank),
                "library_activity_id": orNull(st.libraryId), "tag_snapshot": snapshot(st.libraryId),
            ]
            if st.isNew {
                v["station_block_id"] = blockId
                v["grouping"] = "whole"
                v["assignments"] = [Any]()
                let created: [IdRow] = try await api.insert("stations", v, select: "id")
                guard let id = created.first?.id else { throw LiveAPI.Failure(message: "A station wasn't saved.") }
                keep.insert(id)
                if !st.equipment.isEmpty {
                    try await api.insertRows("station_equipment", st.equipment.map { ["station_id": id, "asset_id": $0] })
                }
            } else {
                try await api.patch("stations", filter: ["id": "eq.\(st.id)"], values: v)
                keep.insert(st.id)
            }
        }
        let now = ISO8601DateFormatter().string(from: Date())
        for e in existing where !keep.contains(e.id) {
            try await api.patch("stations", filter: ["id": "eq.\(e.id)"], values: ["archived_at": now])
        }
    }

    func deletePractice(_ store: AppStore) async -> Bool {
        guard let practiceId else { return true }
        do {
            try await store.api().patch("practices", filter: ["id": "eq.\(practiceId)"],
                                        values: ["archived_at": ISO8601DateFormatter().string(from: Date())])
            await store.refresh()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }
}

extension String {
    var nilIfBlank: String? { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self }
}

// MARK: - Screen

/// What opens the Builder: a practice to edit, or a new one (optionally on a team).
struct BuilderRoute: Identifiable, Hashable {
    var practiceId: String?
    var teamId: String?
    var id: String { practiceId ?? "new:\(teamId ?? "")" }
}

struct BuilderView: View {
    @ObservedObject var store: AppStore
    @StateObject private var model: BuilderModel
    @Environment(\.dismiss) private var dismiss
    @State private var sheet: BuilderSheet?
    @State private var editing: BuilderActivity?
    @State private var confirmDiscard = false
    @State private var confirmDelete = false
    @State private var editMode: EditMode = .inactive

    enum BuilderSheet: String, Identifiable { case drill, template; var id: String { rawValue } }

    init(store: AppStore, route: BuilderRoute) {
        self.store = store
        let team = route.teamId ?? store.data.teams.first { store.canPlan(teamId: $0.id) }?.id ?? store.data.teams.first?.id ?? ""
        _model = StateObject(wrappedValue: BuilderModel(practiceId: route.practiceId, teamId: team))
    }

    private var team: Team? { store.team(model.teamId) }
    private var tz: TimeZone { team?.timeZone ?? .current }

    var body: some View {
        NavigationStack {
            List {
                detailsSection
                planSection
                addSection
                if !model.isNew {
                    Section {
                        Button("Delete practice", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(ROP.canvas)
            .environment(\.editMode, $editMode)
            .navigationTitle(model.isNew ? "New practice" : "Edit practice")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { if model.hasChanges { confirmDiscard = true } else { dismiss() } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.saving ? "Saving…" : "Save") {
                        Task { if await model.save(store) != nil { dismiss() } }
                    }
                    .fontWeight(.bold)
                    .disabled(model.saving || model.loading || model.teamId.isEmpty)
                }
            }
            .overlay { if model.loading { ProgressView() } }
            .sheet(item: $sheet) { s in
                switch s {
                case .drill:
                    DrillChooser(store: store, sport: team?.sport) { model.add(.from($0)) }
                case .template:
                    TemplateChooser(store: store, sport: team?.sport) { model.addTemplate($0, store: store) }
                }
            }
            .sheet(item: $editing) { a in
                ActivityEditor(store: store, activity: a, sport: team?.sport) { apply($0) }
            }
            .alert("Couldn't save", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(model.error ?? "") }
            .confirmationDialog("Discard your changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard changes", role: .destructive) { dismiss() }
                Button("Keep editing", role: .cancel) {}
            }
            .confirmationDialog("Delete this practice?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete practice", role: .destructive) {
                    Task { if await model.deletePractice(store) { dismiss() } }
                }
                Button("Cancel", role: .cancel) {}
            } message: { Text("It's removed from the schedule for everyone on the team.") }
        }
        .interactiveDismissDisabled(model.hasChanges)
        .task { await model.load(store) }
    }

    // MARK: Sections

    private var detailsSection: some View {
        Section("Details") {
            if model.isNew {
                Picker("Team", selection: $model.teamId) {
                    ForEach(store.data.teams.filter { store.canPlan(teamId: $0.id) }) { Text($0.name).tag($0.id) }
                }
            } else {
                LabeledContent("Team", value: team?.name ?? "")
            }
            Toggle("Scheduled", isOn: $model.hasDate.animation())
            if model.hasDate {
                DatePicker("Starts", selection: $model.start, displayedComponents: [.date, .hourAndMinute])
                    .environment(\.timeZone, tz)
            }
            Stepper(value: $model.durationMinutes, in: 0...480, step: 15) {
                LabeledContent("Length", value: model.durationMinutes > 0 ? PracticeFormat.minutes(model.durationMinutes) : "Not set")
            }
            Picker("Location", selection: $model.locationId) {
                Text("No location").tag(String?.none)
                ForEach(model.locations) { Text($0.name).tag(Optional($0.id)) }
            }
            TextField("Notes before practice", text: $model.notes, axis: .vertical)
                .lineLimit(1...4)
        }
    }

    private var planSection: some View {
        Section {
            if model.activities.isEmpty && !model.loading {
                Text("Nothing planned yet. Add a drill, a template, or your own activity below.")
                    .font(.barlow(15)).foregroundStyle(ROP.textMuted)
            }
            ForEach(Array(model.activities.enumerated()), id: \.element.id) { i, a in
                Button { editing = a } label: { ActivityRow(number: i + 1, activity: a, startsAt: startTime(of: i), tz: tz) }
                    .buttonStyle(.plain)
            }
            .onMove { model.activities.move(fromOffsets: $0, toOffset: $1) }
            .onDelete { model.activities.remove(atOffsets: $0) }
        } header: {
            HStack {
                Text("Run of practice")
                Spacer()
                Text(totalLabel).foregroundStyle(overPlan ? ROP.caution : ROP.textDim)
                if model.activities.count > 1 {
                    Button(editMode.isEditing ? "Done" : "Reorder") {
                        withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                    }
                    .font(.barlow(14, .semibold)).tint(ROP.field).padding(.leading, 8)
                }
            }
        } footer: {
            if overPlan { Text("The plan runs \(model.planMinutes - model.durationMinutes) min longer than the practice.") }
        }
    }

    private var addSection: some View {
        Section("Add") {
            Button { sheet = .drill } label: { Label("Drill from My Drills", systemImage: "figure.run") }
            Button { sheet = .template } label: { Label("From a template", systemImage: "doc.on.doc") }
            Button { editing = BuilderActivity() } label: { Label("Custom activity", systemImage: "square.and.pencil") }
            Button { model.add(BuilderActivity(type: "break", name: "Water Break", minutes: 5)) } label: { Label("Water break", systemImage: "drop") }
            Button {
                editing = BuilderActivity(type: "station_block", name: "Stations",
                                          stations: [BuilderStation(name: "Station 1"), BuilderStation(name: "Station 2")])
            } label: { Label("Station block", systemImage: "square.grid.2x2") }
        }
    }

    private var totalLabel: String {
        // Plain minutes ("42 / 90 min") so it fits beside the title and Reorder.
        model.durationMinutes > 0 ? "\(model.planMinutes) / \(model.durationMinutes) min" : PracticeFormat.minutes(model.planMinutes)
    }
    private var overPlan: Bool { model.durationMinutes > 0 && model.planMinutes > model.durationMinutes }

    private func startTime(of index: Int) -> Date? {
        guard model.hasDate else { return nil }
        let before = model.activities.prefix(index).reduce(0) { $0 + $1.totalMinutes }
        return model.start.addingTimeInterval(TimeInterval(before * 60))
    }
}

extension BuilderView {
    /// The editor's Save, for a new custom activity or station block too.
    fileprivate func apply(_ a: BuilderActivity) {
        if let i = model.activities.firstIndex(where: { $0.id == a.id }) { model.activities[i] = a } else { model.add(a) }
    }
}

private struct ActivityRow: View {
    let number: Int
    let activity: BuilderActivity
    let startsAt: Date?
    let tz: TimeZone

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(number)").font(.mono(14, .medium)).foregroundStyle(ROP.textDim).frame(minWidth: 18, alignment: .trailing)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if activity.type != "activity" {
                        Text(kind).font(.condensed(11, .bold)).tracking(1).textCase(.uppercase).foregroundStyle(ROP.fieldAccent)
                    }
                    if let startsAt {
                        Text(PracticeFormat.time(startsAt, in: tz)).font(.mono(12)).foregroundStyle(ROP.textDim)
                    }
                }
                Text(activity.label).font(.condensed(18, .bold)).foregroundStyle(ROP.ink)
                if activity.isBlock {
                    Text(activity.stations.map { $0.name.nilIfBlank ?? "Station" }.joined(separator: " · "))
                        .font(.barlow(13)).foregroundStyle(ROP.textMuted).lineLimit(2)
                }
            }
            Spacer()
            Text(PracticeFormat.minutes(activity.totalMinutes)).font(.mono(14, .medium)).foregroundStyle(ROP.field)
        }
        .contentShape(Rectangle())
    }

    private var kind: String {
        switch activity.type {
        case "station_block": return "Stations"
        case "break": return "Break"
        default: return activity.type.replacingOccurrences(of: "_", with: " ")
        }
    }
}

// MARK: - Activity editor

private struct ActivityEditor: View {
    @ObservedObject var store: AppStore
    @State var activity: BuilderActivity
    let sport: String?
    var onSave: (BuilderActivity) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var choosingStation: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $activity.name)
                    if !activity.isBlock {
                        Stepper(value: $activity.minutes, in: 1...240) {
                            LabeledContent("Minutes", value: "\(activity.minutes)")
                        }
                    }
                }
                if activity.isBlock {
                    Section {
                        Stepper(value: $activity.stationMinutes, in: 1...120) { LabeledContent("Each station", value: "\(activity.stationMinutes) min") }
                        Toggle("Groups rotate", isOn: $activity.rotate)
                        if activity.rotate {
                            Stepper(value: $activity.transitionMinutes, in: 0...15) { LabeledContent("Transition", value: "\(activity.transitionMinutes) min") }
                        }
                        LabeledContent("Total", value: PracticeFormat.minutes(activity.totalMinutes))
                    }
                    Section("Stations") {
                        ForEach($activity.stations) { $st in
                            VStack(alignment: .leading, spacing: 4) {
                                TextField("Station name", text: $st.name)
                                Button(st.libraryId == nil ? "Use a drill from My Drills" : "Change drill") { choosingStation = st.id }
                                    .font(.barlow(14)).tint(ROP.field)
                            }
                        }
                        .onDelete { activity.stations.remove(atOffsets: $0) }
                        .onMove { activity.stations.move(fromOffsets: $0, toOffset: $1) }
                        Button { activity.stations.append(BuilderStation(name: "Station \(activity.stations.count + 1)")) } label: {
                            Label("Add station", systemImage: "plus")
                        }
                    }
                } else if activity.isSimple || activity.isNew {
                    Section("Description") {
                        TextField("What the players do", text: Binding(get: { activity.description ?? "" }, set: { activity.description = $0 }), axis: .vertical)
                            .lineLimit(2...8)
                    }
                    Section("Coaching focus") {
                        TextField("Coaching points", text: Binding(get: { activity.coachingPoints ?? "" }, set: { activity.coachingPoints = $0 }), axis: .vertical)
                            .lineLimit(2...8)
                    }
                } else {
                    Section {
                        Text("This \(activity.label.lowercased())'s setup is edited on the website. Here you can rename it and change its length.")
                            .font(.barlow(14)).foregroundStyle(ROP.textMuted)
                    }
                }
            }
            .navigationTitle(activity.isBlock ? "Station block" : activity.label)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { onSave(activity); dismiss() }.fontWeight(.bold)
                        .disabled(activity.isBlock && activity.stations.isEmpty)
                }
            }
            .sheet(item: Binding(get: { choosingStation.map { StationKey(id: $0) } }, set: { choosingStation = $0?.id })) { key in
                DrillChooser(store: store, sport: sport) { d in
                    if let i = activity.stations.firstIndex(where: { $0.id == key.id }) {
                        activity.stations[i].name = d.name
                        activity.stations[i].libraryId = d.id
                        activity.stations[i].description = d.description
                        activity.stations[i].coachingPoints = d.coachingPoints
                        activity.stations[i].equipment = d.equipmentIds
                    }
                }
            }
        }
    }

    private struct StationKey: Identifiable { let id: String }
}

// MARK: - Template chooser

private struct TemplateChooser: View {
    @ObservedObject var store: AppStore
    let sport: String?
    var onPick: (PracticeTemplate) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var templates: [PracticeTemplate]?
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Group {
                if let templates {
                    if templates.isEmpty {
                        EmptyState(icon: "doc.on.doc", title: "No templates yet", message: "Templates you make in the Library show up here.")
                    } else {
                        List(sorted(templates)) { t in
                            Button { onPick(t); dismiss() } label: {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(t.name).foregroundStyle(ROP.ink)
                                        Text("\(t.activities.count) activities · \(t.sport ?? "General")").font(.barlow(13)).foregroundStyle(ROP.textDim)
                                    }
                                    Spacer()
                                    Text(PracticeFormat.minutes(t.minutes)).font(.mono(13)).foregroundStyle(ROP.field)
                                }
                            }
                        }
                    }
                } else if failed {
                    EmptyState(icon: "wifi.exclamationmark", title: "Couldn't load templates")
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("Add a template")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .task {
            do { templates = try await store.loadTemplates() } catch { failed = true }
        }
    }

    private func sorted(_ ts: [PracticeTemplate]) -> [PracticeTemplate] {
        ts.sorted { a, b in
            let sa = a.sport == sport, sb = b.sport == sport
            return sa != sb ? sa : a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }
}
