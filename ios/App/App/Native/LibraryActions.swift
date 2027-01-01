import Foundation

// Library writes and the on-demand library reads (Explore, Templates,
// Benchmarks), the same calls the website's src/supabase.js makes. Every
// write goes through RLS and the server's plan caps exactly as on the web;
// the app's own checks (canCreatePersonalDrill and so on) are only so a
// coach isn't told after filling a whole form.

/// What a refused write says, in words a coach can act on.
func libraryErrorMessage(_ error: Error) -> String {
    let text = error.localizedDescription
    if text.contains("ENTITLEMENT") || text.contains("row-level security") && text.contains("activity_library") {
        return "Your plan's limit is reached, so this can't be saved."
    }
    return text.isEmpty ? "Something went wrong. Nothing was saved." : text
}

/// A JSON null for a missing value.
func orNull(_ v: Any?) -> Any { v ?? NSNull() }

private let isoNow: () -> String = { ISO8601DateFormatter().string(from: Date()) }

// MARK: - Drills

struct DrillForm: Equatable {
    var name = ""
    var sport = "Basketball"
    var duration = 10
    var description = ""
    var coachingPoints = ""
    var grouping = "whole"
    var numGroups = 2
    var equipmentIds: [String] = []
    var skillTagIds: [String] = []
    var isPrivate = false
    var sharedOrgIds: [String] = []

    init(sport: String = "Basketball") { self.sport = sport }

    init(_ d: Drill) {
        name = d.name; sport = d.sport; duration = d.durationMinutes ?? 10
        description = d.description ?? ""; coachingPoints = d.coachingPoints ?? ""
        grouping = d.grouping ?? "whole"; numGroups = d.numGroups ?? 2
        equipmentIds = d.equipmentIds; skillTagIds = d.skillTagIds
        isPrivate = d.isPrivate; sharedOrgIds = d.sharedOrgIds
    }

    fileprivate var rpcFields: [String: Any] {
        [
            "p_name": name.trimmingCharacters(in: .whitespacesAndNewlines),
            "p_sport": sport.isEmpty ? "General" : sport,
            "p_duration_minutes": duration,
            "p_description": description.isEmpty ? NSNull() : description,
            "p_coaching_points": coachingPoints.isEmpty ? NSNull() : coachingPoints,
            "p_grouping": grouping,
            "p_num_groups": grouping == "groups" ? numGroups : NSNull(),
            "p_equipment_asset_ids": equipmentIds,
            "p_skill_tag_ids": skillTagIds,
        ]
    }
}

extension AppStore {
    /// The personal drill cap, checked before the form opens (fails open).
    func canCreatePersonalDrill() async -> Bool {
        guard let api = try? await api() else { return true }
        return (try? await api.rpc("can_create_personal_drill", [:]) as Bool) ?? true
    }

    func canCreatePersonalTemplate() async -> Bool {
        guard let api = try? await api() else { return true }
        return (try? await api.rpc("can_create_personal_template", [:]) as Bool) ?? true
    }

    /// Create (id nil) or update a drill: one atomic RPC for the row, its
    /// equipment and its tags, then privacy and org sharing if they changed.
    func saveDrill(id: String?, form: DrillForm, original: Drill?) async throws {
        let api = try await api()
        var drillId = id
        if let id {
            var p = form.rpcFields; p["p_drill_id"] = id
            try await api.call("update_drill_with_equipment", p)
        } else {
            var p = form.rpcFields; p["p_owner_user_id"] = userId
            let newId: String = try await api.rpc("create_drill_with_equipment", p)
            drillId = newId
        }
        guard let drillId else { return }
        if form.isPrivate != (original?.isPrivate ?? false) {
            try await api.patch("activity_library", filter: ["id": "eq.\(drillId)"], values: ["is_private": form.isPrivate])
        }
        if Set(form.sharedOrgIds) != Set(original?.sharedOrgIds ?? []) {
            try await api.call("set_drill_org_shares", ["p_drill_ids": [drillId], "p_organization_ids": form.sharedOrgIds])
        }
        await refreshLibrary()
    }

    func archiveDrill(_ id: String) async throws {
        try await api().patch("activity_library", filter: ["id": "eq.\(id)"], values: ["archived_at": isoNow()])
        await refreshLibrary()
    }

    /// Positions follow the given order (one sport's drills), as on the web.
    func reorderDrills(_ orderedIds: [String]) async {
        guard let api = try? await api() else { return }
        await withTaskGroup(of: Void.self) { group in
            for (i, id) in orderedIds.enumerated() {
                group.addTask { try? await api.patch("activity_library", filter: ["id": "eq.\(id)"], values: ["position": i]) }
            }
        }
        await refreshLibrary()
    }

    func createSkillTag(categoryId: String, name: String) async throws -> SkillTag {
        let rows: [SkillTag] = try await api().insert("skill_tags", [
            "category_id": categoryId, "scope": "coach", "owner_user_id": userId, "name": name,
        ], select: "id,category_id,name,scope,owner_user_id")
        guard let tag = rows.first else { throw LiveAPI.Failure(message: "The tag wasn't saved.") }
        return tag
    }

    func createAsset(name: String, type: String, sport: String, acquired: Bool = true) async throws -> Asset {
        let rows: [Asset] = try await api().insert("assets", [
            "name": name, "type": type, "sport": sport.isEmpty ? "General" : sport,
            "owner_user_id": userId, "acquired": acquired,
        ], select: Asset.select)
        guard let asset = rows.first else { throw LiveAPI.Failure(message: "The equipment wasn't saved.") }
        return asset
    }
}

// MARK: - Explore

struct Catalog: Decodable, Identifiable, Hashable {
    let id: String
    let name: String?
    let sport: String?
    let publisherName: String?
    let organizationName: String?
}

/// Everything Explore browses: the public catalogs, and other coaches' and
/// organizations' drills that RLS lets this coach see.
struct ExploreData {
    var catalogs: [Catalog] = []
    var publicDrills: [Drill] = []
    var sharedDrills: [Drill] = []
    var orgNames: [String: String] = [:]
    var coachNames: [String: String] = [:]
}

extension AppStore {
    func loadExplore() async throws -> ExploreData {
        let api = try await api()
        async let catalogs: [Catalog] = api.select("content_catalogs", [
            "select": "id,name,sport,publisher_name,organization_name", "archived_at": "is.null", "visibility": "eq.public"])
        async let publicRows: [DrillRow] = api.select("activity_library", [
            "select": DrillRow.select, "archived_at": "is.null", "source_catalog_id": "not.is.null", "order": "name"])
        async let sharedRows: [DrillRow] = api.select("activity_library", [
            "select": DrillRow.select, "archived_at": "is.null", "source_catalog_id": "is.null",
            "or": "(owner_user_id.neq.\(userId),owner_user_id.is.null)", "order": "name"])
        var out = ExploreData()
        out.catalogs = try await catalogs
        let catalogIds = Set(out.catalogs.map(\.id))
        out.publicDrills = try await publicRows.map(\.drill).filter { catalogIds.contains($0.sourceCatalogId ?? "") }
        out.sharedDrills = try await sharedRows.map(\.drill)

        let orgIds = Set(out.sharedDrills.compactMap(\.organizationId) + out.sharedDrills.flatMap(\.sharedOrgIds)
                         + data.library.myOrgs.map(\.id))
        let ownerIds = Set(out.sharedDrills.compactMap(\.ownerUserId))
        if !orgIds.isEmpty {
            let orgs: [NamedRow] = (try? await api.select("organizations", [
                "select": "id,name", "id": "in.(\(orgIds.joined(separator: ",")))"])) ?? []
            for o in orgs { out.orgNames[o.id] = o.name }
        }
        // profiles only answers for co-members; team_staff names fill in.
        for s in data.staff { if let u = s.userId?.lowercased(), !s.name.isEmpty { out.coachNames[u] = s.name } }
        if !ownerIds.isEmpty {
            let profiles: [Profile] = (try? await api.select("profiles", [
                "select": "id,email,first_name,last_name", "id": "in.(\(ownerIds.joined(separator: ",")))"])) ?? []
            for p in profiles where !p.needsName { out.coachNames[p.id.lowercased()] = p.displayName }
        }
        return out
    }

    /// A drill's equipment as its owner has it (names and types to match).
    func sourceAssets(for drill: Drill) async -> [Asset] {
        guard !drill.equipmentIds.isEmpty, let api = try? await api() else { return [] }
        return (try? await api.select("assets", [
            "select": Asset.select, "id": "in.(\(drill.equipmentIds.joined(separator: ",")))"])) ?? []
    }

    /// Equipment the drill needs that I don't own yet (matched by name and
    /// type, and only counting equipment I've marked as acquired).
    func missingEquipment(_ source: [Asset]) -> [Asset] {
        let mine = data.library.assets.filter { $0.ownerUserId?.lowercased() == userId && $0.acquired != false && $0.archivedAt == nil }
        return source.filter { s in !mine.contains { $0.name.lowercased() == s.name.lowercased() && $0.type == s.type } }
    }

    /// My own equipment for someone else's list, matched by name and type;
    /// what I don't have is created, marked acquired only if I said I have it.
    func myEquipment(matching source: [Asset], sport: String, acquired: Bool) async throws -> [String] {
        var pool = data.library.assets.filter { $0.ownerUserId?.lowercased() == userId && $0.archivedAt == nil }
        var ids: [String] = []
        for s in source {
            let same = pool.filter { $0.name.lowercased() == s.name.lowercased() && $0.type == s.type }
            // One already on the list to get counts too, so it's never listed twice.
            if let match = same.first(where: { $0.acquired != false }) ?? same.first {
                if acquired, match.acquired == false { try? await changeAsset(match.id, ["acquired": true]) }
                ids.append(match.id); continue
            }
            if let made = try? await createAsset(name: s.name, type: s.type, sport: s.sport ?? sport, acquired: acquired) {
                ids.append(made.id); pool.append(made)
            }
        }
        if ids.contains(where: { id in !data.library.assets.contains { $0.id == id } }) { await refreshLibrary() }
        return ids
    }

    /// copyDrillToMyLibrary: a copy that remembers where it came from, with
    /// equipment resolved into my own (created as needed; marked acquired
    /// only if I chose to add it) and only the global skill tags.
    func copyDrill(_ drill: Drill, source: [Asset], addEquipment: Bool) async throws {
        let api = try await api()
        let row: [String: Any] = [
            "owner_user_id": userId, "name": drill.name, "sport": drill.sport,
            "duration_minutes": orNull(drill.durationMinutes), "description": orNull(drill.description),
            "coaching_points": orNull(drill.coachingPoints), "grouping": drill.grouping ?? "whole",
            "num_groups": orNull(drill.numGroups),
            "copied_from_owner_user_id": orNull(drill.ownerUserId),
            "copied_from_organization_id": orNull(drill.organizationId),
            "copied_from_catalog_id": orNull(drill.sourceCatalogId),
        ]
        let created: [NamedRow] = try await api.insert("activity_library", row, select: "id,name")
        guard let newId = created.first?.id else { throw LiveAPI.Failure(message: "The copy wasn't saved.") }

        let assetIds = (try? await myEquipment(matching: source, sport: drill.sport, acquired: addEquipment)) ?? []
        if !assetIds.isEmpty {
            try? await api.insertRows("activity_library_equipment", assetIds.map { ["activity_library_id": newId, "asset_id": $0] })
        }
        let global = Set(data.library.tags.filter { $0.scope == "global" }.map(\.id))
        let tags = drill.skillTagIds.filter(global.contains)
        if !tags.isEmpty {
            try? await api.insertRows("drill_tags", tags.map { ["activity_library_id": newId, "skill_tag_id": $0] })
        }
        await refreshLibrary()
    }
}

// MARK: - Templates

struct PracticeTemplate: Decodable, Identifiable, Hashable {
    struct Station: Decodable, Hashable {
        let name: String?
        let libraryActivityId: String?
        let archivedAt: String?
        let position: Int?
    }
    struct Block: Decodable, Hashable {
        var rotate: Bool?
        var stationDurationSeconds: Int?
        var transitionDurationSeconds: Int?
        let templateStations: [Station]?
    }
    struct Activity: Decodable, Identifiable, Hashable {
        let id: String
        let position: Int
        let type: String
        let name: String?
        let durationMinutes: Int?
        let libraryActivityId: String?
        let archivedAt: String?
        var description: String?
        var coachingPoints: String?
        /// One per activity, so it comes back as an object, not a list.
        let templateStationBlocks: Block?

        var stations: [Station] {
            (templateStationBlocks?.templateStations ?? [])
                .filter { $0.archivedAt == nil }.sorted { ($0.position ?? 0) < ($1.position ?? 0) }
        }
        /// A station block's length comes from its stations, like actSecs in constants.js.
        var minutes: Int {
            guard type == "station_block", let b = templateStationBlocks else { return durationMinutes ?? 0 }
            let n = stations.count
            return (n * (b.stationDurationSeconds ?? 0) + (b.rotate == false ? 0 : max(0, n - 1) * (b.transitionDurationSeconds ?? 0))) / 60
        }
        var label: String {
            if let name, !name.isEmpty { return name }
            switch type {
            case "station_block": return "Stations"
            case "scrimmage": return "Scrimmage"
            case "benchmark": return "Benchmark"
            case "checklist": return "Checklist"
            case "break", "water_break": return "Break"
            default: return "Activity"
            }
        }
    }
    let id: String
    let name: String
    let sport: String?
    let defaultTeamId: String?
    let locationId: String?
    let prePracticeNotes: String?
    let createdAt: String?
    let updatedAt: String?
    let templateActivities: [Activity]?

    var activities: [Activity] {
        (templateActivities ?? []).filter { $0.archivedAt == nil }.sorted { $0.position < $1.position }
    }
    var minutes: Int { activities.reduce(0) { $0 + $1.minutes } }

    static let select = "id,name,sport,default_team_id,location_id,pre_practice_notes,created_at,updated_at,template_activities(id,position,type,name,duration_minutes,"
        + "library_activity_id,archived_at,description,coaching_points,"
        + "template_station_blocks(rotate,station_duration_seconds,transition_duration_seconds,template_stations(name,library_activity_id,archived_at,position)))"
}

extension AppStore {
    /// My templates (owned by me, as the website's Library shows them).
    func loadTemplates() async throws -> [PracticeTemplate] {
        try await api().select("templates", [
            "select": PracticeTemplate.select, "archived_at": "is.null",
            "owner_user_id": "eq.\(userId)", "order": "name"])
    }

    func loadTemplate(_ id: String) async throws -> PracticeTemplate? {
        let rows: [PracticeTemplate] = try await api().select("templates", ["select": PracticeTemplate.select, "id": "eq.\(id)"])
        return rows.first
    }

    func createTemplate(name: String, sport: String) async throws -> String {
        let rows: [NamedRow] = try await api().insert("templates", [
            "owner_user_id": userId, "name": name, "sport": sport.isEmpty ? "General" : sport,
        ], select: "id,name")
        guard let id = rows.first?.id else { throw LiveAPI.Failure(message: "The template wasn't saved.") }
        return id
    }

    func updateTemplate(_ id: String, _ values: [String: Any]) async throws {
        try await api().patch("templates", filter: ["id": "eq.\(id)"], values: values)
    }

    func archiveTemplate(_ id: String) async throws {
        try await api().patch("templates", filter: ["id": "eq.\(id)"], values: ["archived_at": isoNow()])
    }

    func removeTemplateActivity(_ activityId: String) async throws {
        try await api().patch("template_activities", filter: ["id": "eq.\(activityId)"], values: ["archived_at": isoNow()])
    }

    func reorderTemplateActivities(_ orderedIds: [String]) async throws {
        let api = try await api()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (i, id) in orderedIds.enumerated() {
                group.addTask { try await api.patch("template_activities", filter: ["id": "eq.\(id)"], values: ["position": i]) }
            }
            try await group.waitForAll()
        }
    }

    /// A library drill added to the end of a template, carrying the drill's
    /// fields and equipment the way the Builder snapshots them.
    func addDrill(_ drill: Drill, toTemplate templateId: String, position: Int) async throws {
        let api = try await api()
        let rows: [NamedRow] = try await api.insert("template_activities", [
            "template_id": templateId, "position": position, "type": "activity", "name": drill.name,
            "duration_minutes": drill.durationMinutes ?? 10, "description": orNull(drill.description),
            "coaching_points": orNull(drill.coachingPoints), "grouping": drill.grouping ?? "whole",
            "num_groups": orNull(drill.numGroups), "library_activity_id": drill.id,
            "library_activity_synced_at": isoNow(),
        ], select: "id,name")
        if let actId = rows.first?.id, !drill.equipmentIds.isEmpty {
            try? await api.insertRows("template_activity_equipment",
                                      drill.equipmentIds.map { ["template_activity_id": actId, "asset_id": $0] })
        }
    }
}

// MARK: - Benchmarks

struct BenchmarkDef: Decodable, Identifiable, Hashable {
    struct Conditions: Decodable, Hashable {
        let distance: String?
        let timedWindowSeconds: Double?
        let surfaceSetup: String?
        let scoringCriteria: String?
    }
    struct Version: Decodable, Identifiable, Hashable {
        let id: String
        let versionNumber: Int
        let metricType: String
        let direction: String?
        let resultRule: String?
        let scoredAttempts: Int?
        let opportunitiesPerSet: Int?
        let rubricLevels: [BenchmarkPayload.Level]?
        let scoreMin: Double?
        let scoreMax: Double?
        let scoreIncrement: Double?
        let displayUnit: String?
        let instructions: String?
        let protocolConditions: Conditions?
        let invalidGuidance: String?
        let plannedMinutes: Int?
        let skillTagIds: [String]?
        let tagSnapshot: [String]?
        let firstUsedAt: String?
    }
    let id: String
    let ownerUserId: String?
    let organizationId: String?
    let sport: String?
    let title: String
    let subjectMode: String?
    let sourceDrillId: String?
    let archivedAt: String?
    let benchmarkVersions: [Version]?

    var versions: [Version] { (benchmarkVersions ?? []).sorted { $0.versionNumber > $1.versionNumber } }
    var latest: Version? { versions.first }
    var isTeam: Bool { subjectMode == "team" }
}

struct BenchmarkAssessmentRow: Decodable, Identifiable, Hashable {
    let id: String
    let label: String?
    let measuredAt: String?
    let measuredLocalDate: String?
    let state: String
    let underCorrection: Bool?
    let excludedFromComparisons: Bool?
}

extension AppStore {
    func loadBenchmarks() async throws -> [BenchmarkDef] {
        try await api().select("benchmarks", ["select": "*,benchmark_versions(*)", "order": "created_at.desc"])
    }

    /// Returns the new benchmark's id.
    func createBenchmark(sport: String, title: String, subjectMode: String, protocolBody: [String: Any],
                         sourceDrillId: String?) async throws -> String? {
        struct Created: Decodable { let benchmarkId: String? }
        let r: Created = try await api().rpc("create_benchmark", [
            "p_organization_id": NSNull(), "p_sport": sport, "p_title": title, "p_subject_mode": subjectMode,
            "p_protocol": protocolBody, "p_source_drill_id": orNull(sourceDrillId), "p_source_benchmark_id": NSNull(),
        ])
        return r.benchmarkId
    }

    func createBenchmarkVersion(_ benchmarkId: String, protocolBody: [String: Any]) async throws {
        try await api().call("create_benchmark_version", ["p_benchmark_id": benchmarkId, "p_protocol": protocolBody])
    }

    func correctBenchmarkWording(versionId: String, instructions: String, note: String?) async throws {
        try await api().call("correct_benchmark_version_wording", [
            "p_version_id": versionId, "p_instructions": instructions, "p_title": NSNull(), "p_note": orNull(note)])
    }

    func setBenchmarkArchived(_ id: String, _ archived: Bool) async throws {
        try await api().patch("benchmarks", filter: ["id": "eq.\(id)"], values: ["archived_at": archived ? isoNow() : NSNull()])
    }

    func adoptBenchmark(_ benchmarkId: String, teamId: String, versionId: String) async throws {
        try await api().call("adopt_benchmark_for_team", ["p_benchmark_id": benchmarkId, "p_team_id": teamId, "p_version_id": versionId])
    }

    func benchmarkAssessments(teamId: String, benchmarkId: String) async throws -> [BenchmarkAssessmentRow] {
        try await api().select("benchmark_assessments", [
            "select": "id,label,measured_at,measured_local_date,state,under_correction,excluded_from_comparisons",
            "team_id": "eq.\(teamId)", "benchmark_id": "eq.\(benchmarkId)", "order": "measured_at.desc", "limit": "25"])
    }
}

extension AppStore {
    /// Measure Again: a standalone assessment, not tied to a practice.
    func startStandaloneAssessment(benchmarkId: String, versionId: String?, teamId: String) async throws -> String {
        struct Resolved: Decodable { let assessmentId: String? }
        let team = data.teams.first { $0.id == teamId }
        let tz = team?.timeZone ?? .current
        let day = DateFormatter(); day.dateFormat = "yyyy-MM-dd"; day.timeZone = tz
        day.locale = Locale(identifier: "en_US_POSIX")
        let r: Resolved = try await api().rpc("resolve_benchmark_assessment", [
            "p_team_id": teamId, "p_benchmark_id": benchmarkId, "p_version_id": orNull(versionId),
            "p_occurrence_key": "manual:\(UUID().uuidString.lowercased())", "p_practice_id": NSNull(),
            "p_practice_activity_id": NSNull(), "p_station_id": NSNull(), "p_live_session_id": NSNull(),
            "p_label": "Measure Again", "p_measured_at": isoNow(), "p_measured_local_date": day.string(from: Date()),
            "p_timezone": tz.identifier, "p_join_assessment_id": NSNull(), "p_standalone": true,
        ])
        guard let id = r.assessmentId else { throw LiveAPI.Failure(message: "The assessment couldn't be started.") }
        return id
    }
}
