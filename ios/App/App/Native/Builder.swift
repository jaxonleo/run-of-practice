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
    /// Who leads it: a team_staff row, or a helper by name (never both).
    var coachId: String?
    var helperName: String?
    /// Part of the practice's location, and its name as last saved.
    var areaId: String?
    var areaName: String?
    /// How players split up inside this station, and who starts here.
    var grouping = "whole"
    var numGroups: Int?
    var assignments: [String] = []
    /// What the players here share ("Lefties"), when grouped by it.
    var groupLabel = ""
    /// The coach asked to plan this station (a team_staff row), which is
    /// separate from who leads it live, and when it was last planned that way.
    var delegatedTo: String?
    var updatedAt: String?
    var updatedBy: String?
    /// A station that runs a benchmark, from a template. Saved once, when new.
    var benchmarkId: String?
    var benchmarkVersionId: String?
    var benchmarkShared = false
    var isNew: Bool { id.hasPrefix("new:") }

    /// stationIsPlanned in constants.js.
    var isPlanned: Bool {
        let named = name.nilIfBlank.map { $0.range(of: #"^\s*Station \d+\s*$"#, options: .regularExpression) == nil } ?? false
        return libraryId != nil || updatedAt != nil || description?.nilIfBlank != nil || coachingPoints?.nilIfBlank != nil || !equipment.isEmpty || named
    }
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
    var coachId: String?
    var helperName: String?
    var areaId: String?
    var areaName: String?
    /// Whole team, partners or groups; and, if chosen ahead, who's in each.
    var grouping = "whole"
    var numGroups: Int?
    var groupAssignments: [[String]] = []
    /// Checklist steps (Intro, Closer, Stretch, Water Break, Checklist).
    var items: [String] = []
    var benchmarkId: String?
    var benchmarkVersionId: String?
    /// A scrimmage's rules and its planned lineup, as JSON text.
    var scrimmageConfigJSON: String?
    var scrimmageRoundsJSON: String?
    // Station blocks.
    var blockId: String?
    var stationMinutes = 10
    var transitionMinutes = 2
    var rotate = true
    var stations: [BuilderStation] = []

    var isNew: Bool { id.hasPrefix("new:") }
    var isBlock: Bool { type == "station_block" }
    /// Activities, breaks and checklists are fully editable here, and a
    /// scrimmage's rules; a benchmark's protocol stays as made and only
    /// takes a new name, length and lead.
    var isSimple: Bool { type == "activity" || type == "break" }
    var isChecklist: Bool { type == "checklist" }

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
                        coachingPoints: d.coachingPoints, libraryId: d.id, equipment: d.equipmentIds,
                        grouping: d.grouping ?? "whole", numGroups: d.numGroups)
    }
}

/// The practice row plus its tree, as the Builder loads it.
private struct LoadedPractice: Decodable {
    let id: String
    let teamId: String
    let scheduledAt: String?
    let scheduledDurationMinutes: Int?
    let locationId: String?
    let locationNameSnapshot: String?
    let prePracticeNotes: String?
}

private struct LoadedActivity: Decodable {
    struct Equip: Decodable { let assetId: String }
    /// Free-form JSON in the database, so anything unexpected reads as none.
    struct Groups: Decodable {
        let ids: [[String]]
        init(from decoder: Decoder) throws { ids = (try? decoder.singleValueContainer().decode([[String]].self)) ?? [] }
    }
    struct Station: Decodable {
        let id: String
        let position: Int?
        let name: String?
        let description: String?
        let coachingPoints: String?
        let libraryActivityId: String?
        let archivedAt: String?
        let teamStaffId: String?
        let helperName: String?
        let sublocationId: String?
        let sublocationNameSnapshot: String?
        let grouping: String?
        let numGroups: Int?
        let assignments: [String]?
        let groupLabel: String?
        let delegatedTo: String?
        let stationUpdatedAt: String?
        let stationUpdatedBy: String?
        let stationEquipment: [Equip]?
    }
    struct Item: Decodable { let position: Int?; let text: String? }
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
    let teamStaffId: String?
    let helperName: String?
    let sublocationId: String?
    let sublocationNameSnapshot: String?
    let benchmarkId: String?
    let benchmarkVersionId: String?
    let grouping: String?
    let numGroups: Int?
    let groupAssignments: Groups?
    let scrimmageConfig: String?
    let scrimmageRounds: String?
    let practiceActivityEquipment: [Equip]?
    let practiceActivityChecklistItems: [Item]?
    let stationBlocks: Block?

    static let select = "id,position,type,name,duration_minutes,description,coaching_points,library_activity_id,"
        + "team_staff_id,helper_name,sublocation_id,sublocation_name_snapshot,benchmark_id,benchmark_version_id,grouping,num_groups,group_assignments,"
        + "scrimmage_config:scrimmage_config::text,scrimmage_rounds:scrimmage_rounds::text,"
        + "practice_activity_equipment(asset_id),practice_activity_checklist_items(position,text),"
        + "station_blocks(id,rotate,station_duration_seconds,transition_duration_seconds,"
        + "stations(id,position,name,description,coaching_points,library_activity_id,archived_at,team_staff_id,helper_name,sublocation_id,sublocation_name_snapshot,"
        + "grouping,num_groups,assignments,group_label,delegated_to,station_updated_at,station_updated_by,station_equipment(asset_id)))"

    var builder: BuilderActivity {
        func mins(_ s: Int?, _ fallback: Int) -> Int { (s ?? 0) == 0 ? fallback : max(1, Int((Double(s!) / 60).rounded())) }
        var a = BuilderActivity(id: id, type: type, name: name ?? "", minutes: durationMinutes ?? 0, description: description,
                                coachingPoints: coachingPoints, libraryId: libraryActivityId)
        a.coachId = teamStaffId
        a.helperName = helperName
        a.areaId = sublocationId
        a.areaName = sublocationNameSnapshot
        a.benchmarkId = benchmarkId
        a.benchmarkVersionId = benchmarkVersionId
        a.scrimmageConfigJSON = scrimmageConfig
        a.scrimmageRoundsJSON = scrimmageRounds
        a.equipment = (practiceActivityEquipment ?? []).map(\.assetId)
        a.grouping = grouping ?? "whole"
        a.numGroups = numGroups
        a.groupAssignments = groupAssignments?.ids ?? []
        a.items = (practiceActivityChecklistItems ?? []).sorted { ($0.position ?? 0) < ($1.position ?? 0) }.compactMap(\.text)
        if let b = stationBlocks {
            a.blockId = b.id
            a.rotate = b.rotate ?? true
            a.stationMinutes = mins(b.stationDurationSeconds, 10)
            a.transitionMinutes = mins(b.transitionDurationSeconds, 2)
            a.stations = (b.stations ?? []).filter { $0.archivedAt == nil }.sorted { ($0.position ?? 0) < ($1.position ?? 0) }
                .map { BuilderStation(id: $0.id, name: $0.name ?? "", libraryId: $0.libraryActivityId,
                                      description: $0.description, coachingPoints: $0.coachingPoints,
                                      equipment: ($0.stationEquipment ?? []).map(\.assetId),
                                      coachId: $0.teamStaffId, helperName: $0.helperName,
                                      areaId: $0.sublocationId, areaName: $0.sublocationNameSnapshot,
                                      grouping: $0.grouping ?? "whole", numGroups: $0.numGroups,
                                      assignments: $0.assignments ?? [], groupLabel: $0.groupLabel ?? "",
                                      delegatedTo: $0.delegatedTo, updatedAt: $0.stationUpdatedAt, updatedBy: $0.stationUpdatedBy) }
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
    @Published var locations: [CoachLocation] = []
    @Published var teamLocations: [TeamLocationLink] = []
    @Published var assets: [PlanAsset] = []
    /// Players already marked out for this practice.
    @Published var out: Set<String> = []
    @Published var loading = false
    @Published var saving = false
    @Published var error: String?
    @Published private(set) var practiceId: String?
    /// Set when this is editing a template, which has a sport but no team.
    @Published var templateSport: String?
    var isTemplate: Bool { templateSport != nil }
    private var baseline = ""
    private var loadedLocationId: String?
    private var loadedLocationName: String?
    /// Each station as last loaded or saved, so saving leaves alone the ones
    /// not touched here: another coach may have planned theirs since.
    private var savedStations: [String: BuilderStation] = [:]
    /// Each activity the same way, and where everything sat in the order.
    private var savedActivities: [String: BuilderActivity] = [:]
    private var savedOrder: [String: Int] = [:]

    init(practiceId: String?, teamId: String) {
        self.practiceId = practiceId
        self.teamId = teamId
        // A new practice starts at the next whole hour.
        let cal = Calendar.current
        let nextHour = cal.date(byAdding: .hour, value: 1, to: Date()) ?? Date()
        start = cal.date(bySetting: .minute, value: 0, of: nextHour) ?? nextHour
    }

    var isNew: Bool { practiceId == nil }
    var location: CoachLocation? { locations.first { $0.id == locationId } }
    var locationChoices: [CoachLocation] { locations.forTeam(teamId, links: teamLocations, keeping: locationId) }

    /// The practice's own location when it has since been deleted: still
    /// listed, so the picker shows where this practice is.
    var goneLocation: (id: String, name: String)? {
        guard !loading, let id = loadedLocationId, !locations.contains(where: { $0.id == id }) else { return nil }
        return (id, loadedLocationName?.nilIfBlank ?? "Deleted location")
    }

    /// Areas belong to one location, so moving the practice clears them.
    func moveTo(_ id: String?) {
        guard id != locationId else { return }
        locationId = id
        for i in activities.indices {
            activities[i].areaId = nil; activities[i].areaName = nil
            for j in activities[i].stations.indices { activities[i].stations[j].areaId = nil; activities[i].stations[j].areaName = nil }
        }
    }

    func addArea(_ name: String, store: AppStore) async throws -> CoachLocation.Area {
        guard let i = locations.firstIndex(where: { $0.id == locationId }) else { throw LiveAPI.Failure(message: "Pick a location first.") }
        let id = locations[i].id
        let made = try await store.createArea(locationId: id, name: name)
        if let j = locations.firstIndex(where: { $0.id == id }) { locations[j].sublocations = (locations[j].sublocations ?? []) + [made] }
        return made
    }

    /// An area's current name, or the one saved with it if it's since been deleted.
    private func areaLabel(_ id: String?, _ saved: String?) -> Any {
        orNull(location?.areas.first { $0.id == id }?.name ?? saved)
    }

    var planMinutes: Int { activities.reduce(0) { $0 + $1.totalMinutes } }
    var hasChanges: Bool { fingerprint != baseline }

    private var fingerprint: String {
        "\(teamId)|\(hasDate)|\(start.timeIntervalSince1970)|\(durationMinutes)|\(locationId ?? "")|\(notes)|"
            + "\(activities)"
    }

    func load(_ store: AppStore) async {
        loading = true
        defer { loading = false; baseline = fingerprint }
        guard let api = try? await store.api() else { error = "You're offline. Connect to plan a practice."; return }
        locations = (try? await store.loadLocations()) ?? []
        teamLocations = (try? await store.loadTeamLocationLinks()) ?? []
        guard let practiceId else { await loadAssets(api); return }
        do {
            let rows: [LoadedPractice] = try await api.select("practices", [
                "select": "id,team_id,scheduled_at,scheduled_duration_minutes,location_id,location_name_snapshot,pre_practice_notes", "id": "eq.\(practiceId)"])
            guard let p = rows.first else { error = "This practice couldn't be found."; return }
            teamId = p.teamId
            if let d = Timestamp.parse(p.scheduledAt) { start = d; hasDate = true } else { hasDate = false }
            durationMinutes = p.scheduledDurationMinutes ?? 0
            locationId = p.locationId
            loadedLocationId = p.locationId
            loadedLocationName = p.locationNameSnapshot
            notes = p.prePracticeNotes ?? ""
            activities = try await loadPlan(api, practiceId)
            rememberStations()
            await loadAssets(api)
            out = Set(await store.plannedAbsences(practiceIds: [practiceId]).map(\.playerId))
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func loadPlan(_ api: LiveAPI, _ id: String) async throws -> [BuilderActivity] {
        let acts: [LoadedActivity] = try await api.select("practice_activities", [
            "select": LoadedActivity.select, "practice_id": "eq.\(id)", "archived_at": "is.null", "order": "position"])
        return acts.map(\.builder)
    }

    /// The plan as it is on the server now (for a coach planning one station).
    func latestPlan(_ store: AppStore) async throws -> [BuilderActivity] {
        guard let practiceId else { return [] }
        return try await loadPlan(store.api(), practiceId)
    }

    private func rememberStations() {
        savedStations = Dictionary(activities.flatMap(\.stations).filter { !$0.isNew }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        savedActivities = Dictionary(activities.filter { !$0.isNew }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        savedOrder = [:]
        for (i, a) in activities.enumerated() {
            savedOrder[a.id] = i
            for (n, st) in a.stations.enumerated() { savedOrder[st.id] = n }
        }
    }

    // MARK: Adding

    func add(_ a: BuilderActivity) { activities.append(a) }

    /// A new practice moved to another team: its coaches and players aren't on this one.
    func teamChanged(from old: String, store: AppStore) {
        func head(_ team: String) -> String? { store.staff(of: team).first { $0.role == "head_coach" }?.id }
        let oldHead = head(old), newHead = head(teamId)
        for i in activities.indices {
            activities[i].coachId = activities[i].coachId != nil && activities[i].coachId == oldHead ? newHead : nil
            activities[i].groupAssignments = []
            for j in activities[i].stations.indices {
                activities[i].stations[j].coachId = nil
                activities[i].stations[j].assignments = []
                activities[i].stations[j].groupLabel = ""
                activities[i].stations[j].delegatedTo = nil
            }
        }
    }

    func addTemplate(_ t: PracticeTemplate, store: AppStore) async {
        guard let rows = try? await store.templateActivities(t.id) else { error = "Couldn't load that template. Check your connection."; return }
        // Its areas belong to the template's own location, so they come along
        // only when this practice is there too.
        let home = try? await store.templateLocation(t.id)
        let sameplace = locationId != nil && home == locationId
        func area(_ id: String?) -> CoachLocation.Area? { sameplace ? location?.areas.first { $0.id == id } : nil }
        let head = store.staff(of: teamId).first { $0.role == "head_coach" }?.id
        let drills = Dictionary(store.data.library.drills.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // The template's own list, or its drill's when it has none.
        func needs(_ own: [String], _ drill: Drill?) -> [String] {
            let mine = own.filter { id in assets.contains { $0.id == id } }
            return mine.isEmpty ? drill?.equipmentIds ?? [] : mine
        }
        for row in rows {
            let drill = row.libraryActivityId.flatMap { drills[$0] }
            var a = row.builder(minutes: drill?.durationMinutes ?? 10)
            a.id = "new:" + UUID().uuidString
            a.blockId = nil
            if a.name.isEmpty { a.name = drill?.name ?? "" }
            a.description = a.description ?? drill?.description
            a.coachingPoints = a.coachingPoints ?? drill?.coachingPoints
            a.equipment = needs(a.equipment, drill)
            let place = area(a.areaId)
            a.areaId = place?.id; a.areaName = place?.name
            if a.type == "checklist" || a.type == "benchmark" { a.coachId = head }
            // A scrimmage or benchmark missing its setup comes in as a plain timed activity.
            if (a.type == "scrimmage" && a.scrimmageConfigJSON == nil) || (a.type == "benchmark" && a.benchmarkVersionId == nil) { a.type = "activity" }
            if !["activity", "break", "station_block", "checklist", "scrimmage", "benchmark"].contains(a.type) { a.type = "activity" }
            for i in a.stations.indices {
                let d = a.stations[i].libraryId.flatMap { drills[$0] }
                a.stations[i].id = "new:" + UUID().uuidString
                if a.stations[i].name.isEmpty { a.stations[i].name = d?.name ?? "" }
                a.stations[i].description = a.stations[i].description ?? d?.description
                a.stations[i].coachingPoints = a.stations[i].coachingPoints ?? d?.coachingPoints
                a.stations[i].equipment = needs(a.stations[i].equipment, d)
                let p = area(a.stations[i].areaId)
                a.stations[i].areaId = p?.id; a.stations[i].areaName = p?.name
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
                "last_edited_by": store.userId,
            ]
            // Leave the saved location label alone unless the location changed
            // (a practice can carry a label with no location row behind it).
            if isNew || locationId != loadedLocationId || loc != nil {
                row["location_name_snapshot"] = orNull(loc?.name)
                row["location_address_snapshot"] = orNull(loc?.address)
            }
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
            try await saveTree(api, practiceId: pid!, roster: store.players(of: teamId).filter { !out.contains($0.id) })
            rememberStations()
            baseline = fingerprint
            // The saved practice shows at once; everything else catches up behind.
            await store.reloadPractice(pid!)
            Task { await store.refresh() }
            return pid
        } catch {
            self.error = libraryErrorMessage(error)
            return nil
        }
    }

    /// Writes the plan in a few rounds, each round's requests side by side,
    /// and leaves alone whatever hasn't changed. New rows get their ids here,
    /// fresh on every try: if a save fails partway, the next one archives
    /// what it left behind.
    private func saveTree(_ api: LiveAPI, practiceId: String, roster: [Player]) async throws {
        let plan = activities
        func changed(_ a: BuilderActivity) -> Bool { a.isNew || savedActivities[a.id] != a }

        // What's there now, and what to copy tags from.
        let existing: [IdRow]
        var tagsByDrill: [String: [String]] = [:]
        var tagsByVersion: [String: [String]] = [:]
        do {
            struct TagRow: Decodable { let activityLibraryId: String; let skillTagId: String }
            struct VRow: Decodable { let id: String; let skillTagIds: [String]? }
            let touched = plan.filter(changed)
            // Tag snapshots (Goals & Insights keeps working if a drill is deleted later).
            let libraryIds = Set(touched.compactMap(\.libraryId) + touched.flatMap { $0.stations.compactMap(\.libraryId) })
            // A new benchmark's tags live on its pinned protocol version.
            let versionIds = Set(touched.filter(\.isNew).compactMap(\.benchmarkVersionId)
                + touched.flatMap(\.stations).filter(\.isNew).compactMap(\.benchmarkVersionId))
            async let rows: [IdRow] = api.select("practice_activities", [
                "select": "id", "practice_id": "eq.\(practiceId)", "archived_at": "is.null"])
            async let tags: [TagRow] = libraryIds.isEmpty ? [] : api.select("drill_tags", [
                "select": "activity_library_id,skill_tag_id", "activity_library_id": "in.(\(libraryIds.joined(separator: ",")))"])
            async let versions: [VRow] = versionIds.isEmpty ? [] : api.select("benchmark_versions", [
                "select": "id,skill_tag_ids", "id": "in.(\(versionIds.joined(separator: ",")))"])
            existing = try await rows
            for t in try await tags { tagsByDrill[t.activityLibraryId, default: []].append(t.skillTagId) }
            for v in try await versions { tagsByVersion[v.id] = v.skillTagIds ?? [] }
        }
        func snapshot(_ libraryId: String?) -> Any { libraryId.flatMap { tagsByDrill[$0] }.map { $0 as Any } ?? NSNull() }

        // Activities.
        var saved = plan
        var inserts: [[String: Any]] = []
        var jobs: [() async throws -> Void] = []
        var needs: [String: [String]] = [:]
        for (i, a) in plan.enumerated() {
            guard changed(a) else {
                if savedOrder[a.id] != i {
                    jobs.append { try await api.patch("practice_activities", filter: ["id": "eq.\(a.id)"], values: ["position": i]) }
                }
                continue
            }
            var values = activityValues(a, roster: roster, snapshot: snapshot, benchmarkTags: tagsByVersion)
            values["position"] = i
            if a.isNew {
                let id = UUID().uuidString.lowercased()
                saved[i].id = id
                values["id"] = id
                values["practice_id"] = practiceId
                values["type"] = a.type
                if a.type != "activity" { values["grouping"] = "whole" }
                inserts.append(values)
            } else {
                let sending = values
                jobs.append { try await api.patch("practice_activities", filter: ["id": "eq.\(a.id)"], values: sending) }
            }
            needs[saved[i].id] = a.equipment
        }
        if !inserts.isEmpty { let rows = inserts; jobs.append { try await Self.insertAll(api, "practice_activities", rows) } }
        try await Self.together(jobs)

        // What hangs off them: checklist steps, equipment, stations.
        let changedAt = plan.indices.filter { changed(plan[$0]) }
        let activityNeeds = needs, rows = saved
        async let steps: Void = saveSteps(api, changedAt.map { rows[$0] }.filter(\.isChecklist))
        async let equipment: Void = syncEquipment(api, table: "practice_activity_equipment", key: "practice_activity_id", wanted: activityNeeds)
        async let blocks = saveBlocks(api, changedAt.map { rows[$0] }.filter(\.isBlock), snapshot: snapshot, benchmarkTags: tagsByVersion)
        _ = try await (steps, equipment)
        for b in try await blocks { if let i = saved.firstIndex(where: { $0.id == b.id }) { saved[i] = b } }

        // Last, so a save that fails earlier never takes anything away.
        let gone = existing.map(\.id).filter { id in !saved.contains { $0.id == id } }
        if !gone.isEmpty {
            try await api.patch("practice_activities", filter: ["id": "in.(\(gone.joined(separator: ",")))"],
                                values: ["archived_at": ISO8601DateFormatter().string(from: Date())])
        }
        activities = saved
    }

    private func activityValues(_ a: BuilderActivity, roster: [Player], snapshot: (String?) -> Any, benchmarkTags: [String: [String]]) -> [String: Any] {
        var values: [String: Any] = [
            "name": orNull(a.name.nilIfBlank),
            "duration_minutes": (a.isBlock || a.minutes <= 0) ? NSNull() as Any : a.minutes as Any,
        ]
        if a.isSimple || a.isChecklist || a.isNew {
            values["description"] = orNull(a.description?.nilIfBlank)
            values["coaching_points"] = orNull(a.coachingPoints?.nilIfBlank)
            values["library_activity_id"] = orNull(a.libraryId)
            values["tag_snapshot"] = snapshot(a.libraryId)
        }
        if !a.isBlock {
            values["team_staff_id"] = orNull(a.coachId)
            values["helper_name"] = a.coachId == nil ? orNull(a.helperName?.nilIfBlank) : NSNull()
            values["sublocation_id"] = orNull(a.areaId)
            values["sublocation_name_snapshot"] = areaLabel(a.areaId, a.areaName)
        }
        if a.type == "activity" {
            values["grouping"] = a.grouping
            values["num_groups"] = a.grouping == "groups" ? (a.numGroups ?? 2) as Any : NSNull()
            let groups = a.grouping == "whole" ? [] : a.grouping == "groups" ? Array(a.groupAssignments.prefix(a.numGroups ?? 2)) : a.groupAssignments
            values["group_assignments"] = groups.contains { !$0.isEmpty } ? groups as Any : NSNull()
        }
        if a.isNew && a.type == "benchmark" {
            values["benchmark_id"] = orNull(a.benchmarkId)
            values["benchmark_version_id"] = orNull(a.benchmarkVersionId)
            let tags = a.benchmarkVersionId.flatMap { benchmarkTags[$0] } ?? []
            values["tag_snapshot"] = tags.isEmpty ? NSNull() : tags as Any
        }
        if a.type == "scrimmage", let json = a.scrimmageConfigJSON, a.isNew || savedActivities[a.id]?.scrimmageConfigJSON != json,
           let cfg = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] {
            values["scrimmage_config"] = cfg
            if let planned = ScrimmageEngine.rounds(fromJSON: a.scrimmageRoundsJSON),
               let board = ScrimmageEngine.refit(planned, ScrimmageRules(json: json), players: roster) {
                values["scrimmage_rounds"] = board
            }
            let tags = cfg["skillTagIds"] as? [String] ?? []
            values["tag_snapshot"] = tags.isEmpty ? NSNull() : tags as Any
        }
        return values
    }

    private func saveSteps(_ api: LiveAPI, _ checklists: [BuilderActivity]) async throws {
        guard !checklists.isEmpty else { return }
        try await api.delete("practice_activity_checklist_items", filter: ["practice_activity_id": "in.(\(checklists.map(\.id).joined(separator: ",")))"])
        let rows = checklists.flatMap { a in
            a.items.compactMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank }.enumerated().map {
                ["practice_activity_id": a.id, "position": $0.offset, "text": $0.element] as [String: Any]
            }
        }
        if !rows.isEmpty { try await api.insertRows("practice_activity_checklist_items", rows) }
    }

    /// Returns the blocks with the ids their new rows were given.
    private func saveBlocks(_ api: LiveAPI, _ blocks: [BuilderActivity], snapshot: (String?) -> Any,
                            benchmarkTags: [String: [String]]) async throws -> [BuilderActivity] {
        guard !blocks.isEmpty else { return [] }
        var out = blocks
        struct BlockRow: Decodable { let id: String; let practiceActivityId: String }
        struct StationRow: Decodable { let id: String }
        let found: [BlockRow] = try await api.select("station_blocks", [
            "select": "id,practice_activity_id", "practice_activity_id": "in.(\(blocks.map(\.id).joined(separator: ",")))"])
        var jobs: [() async throws -> Void] = []
        var inserts: [[String: Any]] = []
        for i in out.indices {
            let a = out[i]
            var v: [String: Any] = ["rotate": a.rotate, "station_duration_seconds": a.stationMinutes * 60, "transition_duration_seconds": a.transitionMinutes * 60]
            if let have = found.first(where: { $0.practiceActivityId == a.id })?.id {
                out[i].blockId = have
                let sending = v
                jobs.append { try await api.patch("station_blocks", filter: ["id": "eq.\(have)"], values: sending) }
            } else {
                let id = UUID().uuidString.lowercased()
                out[i].blockId = id
                v["id"] = id
                v["practice_activity_id"] = a.id
                inserts.append(v)
            }
        }
        if !inserts.isEmpty { let rows = inserts; jobs.append { try await Self.insertAll(api, "station_blocks", rows) } }
        try await Self.together(jobs)

        let existing: [StationRow] = found.isEmpty ? [] : try await api.select("stations", [
            "select": "id", "station_block_id": "in.(\(found.map(\.id).joined(separator: ",")))", "archived_at": "is.null"])
        jobs = []
        inserts = []
        var needs: [String: [String]] = [:]
        for i in out.indices {
            for (n, st) in out[i].stations.enumerated() {
                // Not touched here: another coach may have planned it since.
                if !st.isNew, savedStations[st.id] == st {
                    if savedOrder[st.id] != n {
                        jobs.append { try await api.patch("stations", filter: ["id": "eq.\(st.id)"], values: ["position": n]) }
                    }
                    continue
                }
                var v: [String: Any] = [
                    "position": n, "name": orNull(st.name.nilIfBlank),
                    "description": orNull(st.description?.nilIfBlank), "coaching_points": orNull(st.coachingPoints?.nilIfBlank),
                    "library_activity_id": orNull(st.libraryId),
                    "team_staff_id": orNull(st.coachId),
                    "helper_name": st.coachId == nil ? orNull(st.helperName?.nilIfBlank) : NSNull(),
                    "sublocation_id": orNull(st.areaId),
                    "sublocation_name_snapshot": areaLabel(st.areaId, st.areaName),
                    "grouping": st.grouping, "num_groups": st.grouping == "groups" ? (st.numGroups ?? 2) as Any : NSNull(),
                    "assignments": st.assignments, "group_label": orNull(st.groupLabel.nilIfBlank),
                    "delegated_to": orNull(st.delegatedTo),
                ]
                // A station set up without a drill (a benchmark station) keeps its own tags.
                if st.libraryId != nil || st.isNew { v["tag_snapshot"] = snapshot(st.libraryId) }
                if st.isNew {
                    let id = UUID().uuidString.lowercased()
                    out[i].stations[n].id = id
                    v["id"] = id
                    v["station_block_id"] = orNull(out[i].blockId)
                    if let version = st.benchmarkVersionId {
                        v["benchmark_id"] = orNull(st.benchmarkId)
                        v["benchmark_version_id"] = version
                        v["benchmark_shared_occurrence"] = st.benchmarkShared
                        if st.libraryId == nil, let tags = benchmarkTags[version], !tags.isEmpty { v["tag_snapshot"] = tags }
                    }
                    inserts.append(v)
                } else {
                    let sending = v
                    jobs.append { try await api.patch("stations", filter: ["id": "eq.\(st.id)"], values: sending) }
                }
                needs[out[i].stations[n].id] = st.equipment
            }
        }
        if !inserts.isEmpty { let rows = inserts; jobs.append { try await Self.insertAll(api, "stations", rows) } }
        try await Self.together(jobs)
        try await syncEquipment(api, table: "station_equipment", key: "station_id", wanted: needs)
        let keep = Set(out.flatMap(\.stations).map(\.id))
        let gone = existing.map(\.id).filter { !keep.contains($0) }
        if !gone.isEmpty {
            try await api.patch("stations", filter: ["id": "in.(\(gone.joined(separator: ",")))"],
                                values: ["archived_at": ISO8601DateFormatter().string(from: Date())])
        }
        return out
    }

    /// Requests that don't depend on each other, a few at a time.
    private static func together(_ jobs: [() async throws -> Void]) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            var rest = jobs.makeIterator()
            for _ in 0..<6 { if let job = rest.next() { group.addTask { try await job() } } }
            while try await group.next() != nil { if let job = rest.next() { group.addTask { try await job() } } }
        }
    }

    /// One insert per set of columns (every row in a request needs the same ones).
    private static func insertAll(_ api: LiveAPI, _ table: String, _ rows: [[String: Any]]) async throws {
        for same in Dictionary(grouping: rows, by: { $0.keys.sorted() }).values { try await api.insertRows(table, same) }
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
    /// The station a coach was asked to plan, opened first.
    var stationId: String?
    var id: String { practiceId ?? "new:\(teamId ?? "")" }
}

struct BuilderView: View {
    @ObservedObject var store: AppStore
    @StateObject private var model: BuilderModel
    @Environment(\.dismiss) private var dismiss
    @State private var sheet: BuilderSheet?
    @State private var editing: BuilderActivity?
    @State private var addingLocation = false
    @State private var confirmDiscard = false
    @State private var confirmDelete = false
    @State private var showDetails: Bool
    @State private var showLeft = false
    @State private var width: CGFloat = 0
    /// iPad with room for the plan and the editor side by side.
    private var wide: Bool { Pad.isPad && width >= 860 }

    @State private var namingTemplate = false
    @State private var templateName = ""
    @State private var templateSaved: String?

    enum BuilderSheet: String, Identifiable { case drill, template, benchmark; var id: String { rawValue } }

    init(store: AppStore, route: BuilderRoute) {
        self.store = store
        let team = route.teamId ?? store.data.teams.first { store.canPlan(teamId: $0.id) }?.id ?? store.data.teams.first?.id ?? ""
        _model = StateObject(wrappedValue: BuilderModel(practiceId: route.practiceId, teamId: team))
        // A new practice needs its date and team first; an existing one is here to be planned.
        _showDetails = State(initialValue: route.practiceId == nil)
    }

    private var team: Team? { store.team(model.teamId) }
    private var tz: TimeZone { team?.timeZone ?? .current }

    var body: some View {
        HStack(spacing: 0) {
            planColumn.frame(maxWidth: wide ? width * 0.52 : .infinity)
            if wide {
                Rectangle().fill(ROP.border).frame(width: 1).ignoresSafeArea()
                sidePanel.frame(maxWidth: .infinity)
            }
        }
        .background(ROP.canvas.ignoresSafeArea())
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .interactiveDismissDisabled(model.hasChanges)
        .task { await model.load(store) }
        .onChange(of: model.teamId) { old, _ in if model.isNew { model.teamChanged(from: old, store: store) } }
        // Swiped out of the plan: nothing left to edit.
        .onChange(of: model.activities.map(\.id)) { _, ids in
            if wide, let e = editing, !ids.contains(e.id) { editing = nil }
        }
    }

    /// iPad: the activity being edited, saved into the plan as it changes;
    /// otherwise the coach's drills, ready to tap in.
    @ViewBuilder private var sidePanel: some View {
        if let a = editing {
            ActivityEditor(store: store, model: model, activity: a, sport: team?.sport, staff: store.staff(of: model.teamId),
                           onRemove: { remove(a) }, onClose: { editing = nil }) { apply($0) }
                .id(a.id)
        } else {
            DrillChooser(store: store, sport: team?.sport, onPick: addDrill, stays: true, inPanel: true)
        }
    }

    /// Opens the editor. Beside the plan, a new activity joins the plan right away.
    private func edit(_ a: BuilderActivity) {
        if wide, !model.activities.contains(where: { $0.id == a.id }) { model.add(a) }
        editing = a
    }

    private var planColumn: some View {
        NavigationStack {
            List {
                detailsSection
                planSection
                addSection
                if !model.isNew {
                    Button("Delete practice", role: .destructive) { confirmDelete = true }
                        .font(.barlow(16, .semibold)).foregroundStyle(ROP.danger).frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
            }
            .ropForm()
            // Always: the drag handles are there from the start.
            .environment(\.editMode, .constant(.active))
            .navigationTitle(model.isNew ? "New practice" : "Edit practice")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { if model.hasChanges { confirmDiscard = true } else { dismiss() } }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button { templateName = ""; namingTemplate = true } label: { Label("Save as template", systemImage: "doc.on.doc") }
                            .disabled(model.activities.isEmpty || model.saving)
                    } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityLabel("More")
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
                    DrillChooser(store: store, sport: team?.sport, onPick: addDrill, stays: true)
                case .template:
                    TemplateChooser(store: store, sport: team?.sport, onStarter: { s in
                        // A length the coach hasn't set follows the plan.
                        if model.activities.isEmpty, model.durationMinutes == 0 || (model.isNew && model.durationMinutes == 90) { model.durationMinutes = s.minutes }
                        model.activities += s.builderActivities(lead: headCoachId)
                    }) { t in Task { await model.addTemplate(t, store: store) } }
                case .benchmark:
                    BenchmarkChooser(store: store, teamId: model.teamId, sport: team?.sport) { bm, v in
                        model.add(BuilderActivity(type: "benchmark", name: bm.title, minutes: v.plannedMinutes ?? 10,
                                                  coachId: headCoachId, benchmarkId: bm.id, benchmarkVersionId: v.id))
                    }
                }
            }
            .sheet(item: Binding(get: { wide ? nil : editing }, set: { if !wide { editing = $0 } })) { a in
                ActivityEditor(store: store, model: model, activity: a, sport: team?.sport, staff: store.staff(of: model.teamId),
                               onRemove: model.activities.contains { $0.id == a.id } ? { remove(a) } : nil) { apply($0) }
            }
            .sheet(isPresented: $addingLocation) {
                LocationEditor(store: store, location: nil, teamId: model.teamId) { l in
                    model.locations.upsert(l)
                    model.moveTo(l.id)
                }
            }
            .alert("Save as template", isPresented: $namingTemplate) {
                TextField("Template name", text: $templateName)
                Button("Cancel", role: .cancel) {}
                Button("Save") { saveTemplate() }
            } message: { Text("Saves this practice too, then copies its plan into a new template in your Library.") }
            .alert("Template saved", isPresented: Binding(get: { templateSaved != nil }, set: { if !$0 { templateSaved = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text("\(templateSaved ?? "") is in your Library under Templates.") }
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
    }

    // MARK: Sections

    /// About the practice, not part of the plan: one tinted panel that folds
    /// down to a line, so the drills below are what the screen is about.
    private var detailsSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 0) {
                Button { withAnimation(.snappy) { showDetails.toggle() } } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Practice details").font(.condensed(17, .bold)).foregroundStyle(ROP.ink)
                            if !showDetails {
                                Text(detailsSummary).font(.barlow(14)).foregroundStyle(ROP.textMuted).lineLimit(2)
                            }
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.down").font(.system(size: 13, weight: .bold)).foregroundStyle(ROP.field)
                            .rotationEffect(.degrees(showDetails ? 180 : 0))
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(showDetails ? "Open" : "Closed")
                if showDetails {
                    detailsFields.padding(.top, 6)
                }
            }
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 12, leading: 26, bottom: 12, trailing: 26))
            .listRowBackground(
                RoundedRectangle(cornerRadius: ROP.radiusLarge).fill(ROP.fieldTint)
                    .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).strokeBorder(ROP.fieldTintBorder, lineWidth: 1))
                    .padding(.horizontal, 10).padding(.vertical, 4))
        }
    }

    @ViewBuilder private var detailsFields: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.isNew {
                field("Team") {
                    Picker("Team", selection: $model.teamId) {
                        ForEach(store.data.teams.filter { store.canPlan(teamId: $0.id) }) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden()
                }
            } else {
                field("Team") { Text(team?.name ?? "").foregroundStyle(ROP.textMuted) }
            }
            Divider()
            Toggle("Scheduled", isOn: $model.hasDate.animation())
            if model.hasDate {
                DatePicker("Starts", selection: $model.start, displayedComponents: [.date, .hourAndMinute])
                    .environment(\.timeZone, tz)
            }
            Divider()
            Stepper(value: $model.durationMinutes, in: 0...480, step: 15) {
                field("Length") {
                    Text(model.durationMinutes > 0 ? PracticeFormat.minutes(model.durationMinutes) : "Not set").foregroundStyle(ROP.textMuted)
                }
            }
            Divider()
            field("Location") {
                Picker("Location", selection: Binding(get: { model.locationId }, set: { id in
                    if id == Self.newLocation { addingLocation = true } else { model.moveTo(id) }
                })) {
                    Text("No location").tag(String?.none)
                    if let gone = model.goneLocation { Text(gone.name).tag(Optional(gone.id)) }
                    ForEach(model.locationChoices) { Text($0.name).tag(Optional($0.id)) }
                    if !model.loading {
                        Divider()
                        Label("Add a new location\u{2026}", systemImage: "plus").tag(Optional(Self.newLocation))
                    }
                }
                .labelsHidden()
            }
            Divider()
            TextField("Notes before practice", text: $model.notes, axis: .vertical).lineLimit(1...4)
        }
        .padding(.bottom, 4)
    }

    /// The last choice in the location menu, never a location's id.
    private static let newLocation = "new"

    private func field<V: View>(_ title: String, @ViewBuilder value: () -> V) -> some View {
        HStack { Text(title); Spacer(minLength: 12); value() }
    }

    private var detailsSummary: String {
        let day = Date.FormatStyle(timeZone: tz).weekday(.abbreviated).month(.abbreviated).day()
        let location = model.goneLocation?.id == model.locationId ? model.goneLocation?.name : model.locationChoices.first { $0.id == model.locationId }?.name
        return [team?.name,
                model.hasDate ? "\(model.start.formatted(day)), \(PracticeFormat.time(model.start, in: tz))" : "Not scheduled",
                model.durationMinutes > 0 ? PracticeFormat.minutes(model.durationMinutes) : nil,
                location].compactMap { $0?.nilIfBlank }.joined(separator: " \u{00B7} ")
    }

    private var planSection: some View {
        ROPSection {
            if model.activities.isEmpty && !model.loading {
                Text("Nothing planned yet. Start with a drill from your library.")
                    .font(.barlow(15)).foregroundStyle(ROP.textMuted)
            }
            ForEach(Array(model.activities.enumerated()), id: \.element.id) { i, a in
                Button { edit(a) } label: {
                    ActivityRow(number: i + 1, activity: a, startsAt: startTime(of: i), tz: tz)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(wide && editing?.id == a.id ? .isSelected : [])
                .contextMenu {
                    Button { edit(a) } label: { Label("Edit", systemImage: "pencil") }
                    Button(role: .destructive) { remove(a) } label: { Label("Remove", systemImage: "trash") }
                }
                .accessibilityAction(named: "Remove") { remove(a) }
                .planRow(selected: wide && editing?.id == a.id)
            }
            .onMove { model.activities.move(fromOffsets: $0, toOffset: $1) }
        } header: {
            HStack {
                SectionLabel("Run of practice")
                Spacer()
                if model.durationMinutes > 0 {
                    Button { showLeft.toggle() } label: {
                        Text(showLeft ? leftLabel : "\(model.planMinutes) / \(model.durationMinutes) min")
                            .font(.mono(13, .medium)).textCase(nil)
                            .foregroundStyle(overPlan ? ROP.caution : ROP.field)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(overPlan ? ROP.caution.opacity(0.12) : ROP.fieldTint, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Switches between minutes planned and minutes left")
                } else {
                    Text(PracticeFormat.minutes(model.planMinutes)).font(.mono(13)).textCase(nil).foregroundStyle(ROP.textDim)
                }
            }
        }
    }

    private func remove(_ a: BuilderActivity) {
        if editing?.id == a.id { editing = nil }
        withAnimation { model.activities.removeAll { $0.id == a.id } }
    }

    private var leftLabel: String {
        let left = model.durationMinutes - model.planMinutes
        return left > 0 ? "\(left) min left to plan" : (left < 0 ? "\(-left) min over" : "Fully planned")
    }

    /// The library first, since most plans are made of drills; the rest as
    /// tiles, with the small set pieces together under Practice component.
    private var addSection: some View {
        AddToPlanSection(
            onLibrary: { if wide { editing = nil } else { sheet = .drill } },
            onStations: {
                edit(BuilderActivity(type: "station_block", name: "Stations",
                                     stations: [BuilderStation(name: "Station 1"), BuilderStation(name: "Station 2")]))
            },
            onBenchmark: store.data.library.lockedFeatures.contains("benchmarks.access") ? nil : { sheet = .benchmark },
            onTemplate: { sheet = .template },
            onCustom: { edit(BuilderActivity()) },
            onChecklist: { c in model.add(BuilderActivity(type: "checklist", name: c.name, minutes: c.minutes, coachId: headCoachId)) },
            onScrimmage: BuilderComponent.scrimmageSports.contains(team?.sport?.lowercased() ?? "") ? { model.add(scrimmage()) } : nil)
    }

    private func addDrill(_ d: Drill) {
        model.add(.from(d))
        // Equipment added to the coach's list along with it.
        if !Set(d.equipmentIds).isSubset(of: model.assets.map(\.id)) {
            Task { if let api = try? await store.api() { await model.loadAssets(api) } }
        }
    }

    private var headCoachId: String? { store.staff(of: model.teamId).first { $0.role == "head_coach" }?.id }

    private func scrimmage() -> BuilderActivity { .scrimmage(sport: team?.sport, lib: store.data.library) }

    private func saveTemplate() {
        let name = templateName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        Task {
            guard let pid = await model.save(store) else { return }
            do {
                try await store.saveTemplate(fromPractice: pid, name: name, sport: team?.sport, teamId: model.teamId,
                                             locationId: model.locationId, notes: model.notes.nilIfBlank)
                templateSaved = name
            } catch { model.error = "The practice saved, but the template didn't. \(error.localizedDescription)" }
        }
    }

    private var overPlan: Bool { model.durationMinutes > 0 && model.planMinutes > model.durationMinutes }

    private func startTime(of index: Int) -> Date? {
        guard model.hasDate else { return nil }
        let before = model.activities.prefix(index).reduce(0) { $0 + $1.totalMinutes }
        return model.start.addingTimeInterval(TimeInterval(before * 60))
    }
}

extension BuilderActivity {
    /// buildDefaultScrimmageConfig(60, 6, defaultScrimmageTagIds(...)).
    static func scrimmage(sport: String?, lib: LibraryData) -> BuilderActivity {
        let tagIds: [String] = lib.categories.filter { $0.sport == sport }.compactMap { cat in
            lib.tags.filter { $0.categoryId == cat.id && ($0.scope == nil || $0.scope == "global") }
                .sorted { $0.name < $1.name }.first?.id
        }
        let minutes = 60
        let config: [String: Any] = [
            "format": "everyone_rotates", "rounds": max(1, Int((Double(minutes) / 6).rounded())), "roundLabel": "Round",
            "slots": ["P", "C", "1B", "2B", "3B", "SS", "LF", "CF", "RF"], "hittersPerRound": "auto",
            "absPerHitter": 2, "catcherHold": 2, "pitcherRoundsMax": 1, "perRoundTimer": false,
            "coachRoles": [Any](), "locks": [String: Any](), "skillTagIds": tagIds,
            "seed": String(UUID().uuidString.lowercased().prefix(8)),
        ]
        let json = (try? JSONSerialization.data(withJSONObject: config)).flatMap { String(data: $0, encoding: .utf8) }
        return BuilderActivity(type: "scrimmage", name: "Scrimmage", minutes: minutes, scrimmageConfigJSON: json)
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
            Text("\(number)").font(.condensed(15, .bold)).foregroundStyle(.white)
                .frame(minWidth: 26, minHeight: 26).background(ROP.field, in: Circle())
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

extension View {
    /// An activity in the plan: a white card with a green edge, which reaches
    /// far enough right to hold the list's own drag handle.
    func planRow(selected: Bool = false) -> some View {
        listRowBackground(
            RoundedRectangle(cornerRadius: ROP.radiusLarge).fill(ROP.surface)
                .overlay(alignment: .leading) { Rectangle().fill(ROP.field).frame(width: 5) }
                .clipShape(RoundedRectangle(cornerRadius: ROP.radiusLarge))
                .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).strokeBorder(selected ? ROP.field : ROP.border, lineWidth: selected ? 2 : 1))
                .padding(.horizontal, 10).padding(.vertical, 4))
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 12, leading: 26, bottom: 12, trailing: 10))
    }
}

/// What can go in a plan, shared by the Builder and the template editor.
struct AddToPlanSection: View {
    var onLibrary: () -> Void
    var onStations: () -> Void
    var onBenchmark: (() -> Void)?
    var onTemplate: (() -> Void)?
    var onCustom: () -> Void
    var onChecklist: (BuilderComponent.Checklist) -> Void
    var onScrimmage: (() -> Void)?

    var body: some View {
        Section {
            VStack(spacing: 8) {
                Button(action: onLibrary) { Label("Add from library", systemImage: "plus") }.buttonStyle(.ropPrimary)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    Button(action: onStations) { tile("Station block", "square.grid.2x2") }
                    if let onBenchmark { Button(action: onBenchmark) { tile("Benchmark", "gauge.with.dots.needle.33percent") } }
                    Menu {
                        ForEach(BuilderComponent.checklists, id: \.name) { c in
                            Button { onChecklist(c) } label: { Label(c.name, systemImage: c.icon) }
                        }
                        if let onScrimmage { Button(action: onScrimmage) { Label("Scrimmage", systemImage: "baseball.diamond.bases") } }
                    } label: { tile("Practice component", "checklist") }
                    .accessibilityHint("Intro, closer, checklist, water break and more")
                    Button(action: onCustom) { tile("Custom activity", "square.and.pencil") }
                    if let onTemplate { Button(action: onTemplate) { tile("Start with a plan", "doc.on.doc") } }
                }
                .buttonStyle(.plain)
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 4, leading: 10, bottom: 12, trailing: 10))
        }
    }

    private func tile(_ title: String, _ icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(ROP.field).frame(width: 20)
            Text(title).font(.barlow(15, .semibold)).foregroundStyle(ROP.ink).lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).frame(minHeight: 48)
        .background(RoundedRectangle(cornerRadius: ROP.radiusMedium).strokeBorder(ROP.border, style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])))
        .contentShape(Rectangle())
    }
}

// MARK: - Activity editor

struct ActivityEditor: View {
    @ObservedObject var store: AppStore
    @ObservedObject var model: BuilderModel
    @State var activity: BuilderActivity
    let sport: String?
    var staff: [StaffMember] = []
    /// Takes it out of the plan, when it's already in one.
    var onRemove: (() -> Void)?
    /// Set when shown beside the plan on iPad: every change goes straight in.
    var onClose: (() -> Void)?
    var onSave: (BuilderActivity) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ROPSection {
                    TextField("Name", text: $activity.name)
                    if !activity.isBlock {
                        Stepper(value: $activity.minutes, in: 1...240) {
                            LabeledContent("Minutes", value: "\(activity.minutes)")
                        }
                    }
                }
                if !activity.isBlock, !model.isTemplate || model.location != nil {
                    ROPSection {
                        if !model.isTemplate { LeadPicker(staff: staff, coachId: $activity.coachId, helperName: $activity.helperName) }
                        PlanAreaPicker(store: store, model: model, areaId: $activity.areaId, areaName: $activity.areaName)
                    }
                }
                if activity.type == "activity" {
                    ActivityGroupingSection(store: store, model: model, activity: $activity)
                    ROPSection("Needs") { EquipmentRows(store: store, model: model, selected: $activity.equipment) }
                }
                if activity.isBlock {
                    ROPSection {
                        Stepper(value: $activity.stationMinutes, in: 1...120) { LabeledContent("Each station", value: "\(activity.stationMinutes) min") }
                        Toggle("Groups rotate", isOn: $activity.rotate)
                        if activity.rotate {
                            Stepper(value: $activity.transitionMinutes, in: 0...15) { LabeledContent("Transition", value: "\(activity.transitionMinutes) min") }
                        }
                        LabeledContent("Total", value: PracticeFormat.minutes(activity.totalMinutes))
                    }
                    ROPSection("Stations") {
                        ForEach($activity.stations) { $st in
                            NavigationLink {
                                StationEditor(store: store, model: model, sport: sport, staff: staff, station: $st)
                            } label: {
                                ValueRow(title: st.name.nilIfBlank ?? "Station", value: summary(st))
                            }
                        }
                        .onDelete { activity.stations.remove(atOffsets: $0) }
                        .onMove { activity.stations.move(fromOffsets: $0, toOffset: $1) }
                        Button { activity.stations.append(BuilderStation(name: "Station \(activity.stations.count + 1)")) } label: {
                            Label("Add station", systemImage: "plus")
                        }
                    }
                    if !players.isEmpty, !activity.stations.isEmpty {
                        let coming = players.filter { !model.out.contains($0.id) }
                        let placed = Set(activity.stations.flatMap(\.assignments)).intersection(coming.map(\.id)).count
                        ROPSection("Players") {
                            NavigationLink {
                                GroupBoard(title: whoTitle, names: activity.stations.enumerated().map { "\($0.offset + 1). \($0.element.name.nilIfBlank ?? "Station")" },
                                           players: players, out: model.out, sport: sport,
                                           footer: "Leave everyone unassigned to have groups made at random from who's there.",
                                           groups: stationGroups)
                            } label: {
                                ValueRow(title: whoTitle, value: placed == 0 ? "Random when practice starts" : "\(placed) of \(coming.count) players assigned")
                            }
                        }
                    }
                } else if activity.isChecklist {
                    ROPSection("Checklist") {
                        ForEach(activity.items.indices, id: \.self) { i in
                            TextField("Step \(i + 1)", text: Binding(get: { activity.items.indices.contains(i) ? activity.items[i] : "" },
                                                                    set: { if activity.items.indices.contains(i) { activity.items[i] = $0 } }))
                        }
                        .onDelete { activity.items.remove(atOffsets: $0) }
                        .onMove { activity.items.move(fromOffsets: $0, toOffset: $1) }
                        Button { activity.items.append("") } label: { Label("Add a step", systemImage: "plus") }
                    }
                    ROPSection("Notes") {
                        TextField("Anything to remember", text: Binding(get: { activity.description ?? "" }, set: { activity.description = $0 }), axis: .vertical)
                            .lineLimit(2...6)
                    }
                } else if activity.isSimple || (activity.isNew && activity.type == "activity") {
                    ROPSection("Description") {
                        TextField("What the players do", text: Binding(get: { activity.description ?? "" }, set: { activity.description = $0 }), axis: .vertical)
                            .lineLimit(2...8)
                    }
                    ROPSection("Coaching focus") {
                        TextField("Coaching points", text: Binding(get: { activity.coachingPoints ?? "" }, set: { activity.coachingPoints = $0 }), axis: .vertical)
                            .lineLimit(2...8)
                    }
                } else if activity.type == "scrimmage" {
                    ScrimmageRulesSections(json: $activity.scrimmageConfigJSON, hasBoard: activity.scrimmageRoundsJSON != nil)
                } else {
                    ROPSection {
                        Text(setupNote)
                            .font(.barlow(14)).foregroundStyle(ROP.textMuted)
                    }
                }
                if let onRemove {
                    ROPSection { Button("Remove from plan", role: .destructive) { onRemove(); if onClose == nil { dismiss() } } }
                }
            }
            .ropForm()
            .navigationTitle(activity.isBlock ? "Station block" : activity.label)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if onClose == nil { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { onSave(activity); if let onClose { onClose() } else { dismiss() } }.fontWeight(.bold)
                        .disabled(activity.isBlock && activity.stations.isEmpty)
                }
            }
            .onChange(of: activity) { _, now in
                if onClose != nil, !(now.isBlock && now.stations.isEmpty) { onSave(now) }
            }
        }
    }

    private var players: [Player] { store.players(of: model.teamId) }
    private var whoTitle: String { activity.rotate ? "Who starts where" : "Who's at each station" }

    private var stationGroups: Binding<[GroupMaker.Result]> {
        Binding(get: { activity.stations.map { .init(ids: $0.assignments, label: $0.groupLabel) } }, set: { groups in
            for i in activity.stations.indices where groups.indices.contains(i) {
                activity.stations[i].assignments = groups[i].ids
                activity.stations[i].groupLabel = groups[i].label
            }
        })
    }

    /// Who leads a station, where, and what it needs.
    private func summary(_ st: BuilderStation) -> String {
        let lead = staff.first { $0.id == st.coachId }?.name.nilIfBlank ?? st.helperName?.nilIfBlank
        let area = model.location?.areas.first { $0.id == st.areaId }?.name ?? st.areaName?.nilIfBlank
        let gear = AssetKind.allCases.flatMap { model.equipmentNames(st.equipment, $0) }
        let planner = st.delegatedTo.map { id in
            (st.isPlanned ? "Planned by " : "Needs planning by ") + (staff.first { $0.id == id }?.name.nilIfBlank ?? "a former coach")
        }
        return [planner, model.isTemplate ? nil : lead ?? "No lead set", area, gear.isEmpty ? nil : gear.joined(separator: ", ")].compactMap { $0 }.joined(separator: " · ")
    }

    private var setupNote: String {
        switch activity.type {
        case "benchmark":
            return "The test's protocol comes from your Library. Record results live during practice or later."
        default:
            return "You can rename this \(activity.label.lowercased()) and change its length."
        }
    }
}

// MARK: - Template chooser

private struct TemplateChooser: View {
    @ObservedObject var store: AppStore
    let sport: String?
    var onStarter: (StarterPractice) -> Void
    var onPick: (PracticeTemplate) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var templates: [PracticeTemplate]?
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Group {
                List {
                    ROPSection("Ready-made practices") {
                        ForEach(StarterPractice.forSport(sport)) { s in
                            Button { onStarter(s); dismiss() } label: { row(s.name, s.about, s.minutes) }
                        }
                    }
                    ROPSection("Your templates") {
                        if let templates {
                            if templates.isEmpty { Text("Templates you make in the Library show up here.").font(.barlow(14)).foregroundStyle(ROP.textDim) }
                            ForEach(sorted(templates)) { t in
                                Button { onPick(t); dismiss() } label: { row(t.name, "\(t.activities.count) activities · \(t.sport ?? "General")", t.minutes) }
                            }
                        } else if failed {
                            Text("Couldn't load your templates.").font(.barlow(14)).foregroundStyle(ROP.textDim)
                        } else { ProgressView() }
                    }
                }
            }
            .ropForm()
            .navigationTitle("Start with a plan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .task {
            do { templates = try await store.loadTemplates() } catch { failed = true }
        }
    }

    private func row(_ title: String, _ detail: String, _ minutes: Int) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.barlow(16, .semibold)).foregroundStyle(ROP.ink)
                Text(detail).font(.barlow(13)).foregroundStyle(ROP.textDim).multilineTextAlignment(.leading)
            }
            Spacer()
            Text(PracticeFormat.minutes(minutes)).font(.mono(13)).foregroundStyle(ROP.field)
        }
    }

    private func sorted(_ ts: [PracticeTemplate]) -> [PracticeTemplate] {
        ts.sorted { a, b in
            let sa = a.sport == sport, sb = b.sport == sport
            return sa != sb ? sa : a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }
}
