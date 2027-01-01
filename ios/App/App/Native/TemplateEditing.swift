import SwiftUI

// A template's activities as the Builder edits them: read with everything
// they carry (equipment, areas, steps, stations, scrimmage rules, benchmarks),
// opened in the Builder's own editor, and saved one at a time to the
// template tables. Adding a template to a practice reads the same rows.

struct TemplateActivityRow: Decodable {
    struct Equip: Decodable { let assetId: String }
    struct Item: Decodable { let position: Int?; let text: String? }
    struct Station: Decodable {
        let id: String
        let position: Int?
        let name: String?
        let description: String?
        let coachingPoints: String?
        let sublocationId: String?
        let libraryActivityId: String?
        let archivedAt: String?
        let grouping: String?
        let numGroups: Int?
        let benchmarkId: String?
        let benchmarkVersionId: String?
        let benchmarkSharedOccurrence: Bool?
        let templateStationEquipment: [Equip]?
    }
    struct Block: Decodable {
        let id: String
        let rotate: Bool?
        let stationDurationSeconds: Int?
        let transitionDurationSeconds: Int?
        let templateStations: [Station]?
    }
    let id: String
    let position: Int
    let type: String
    let name: String?
    let durationMinutes: Int?
    let description: String?
    let coachingPoints: String?
    let grouping: String?
    let numGroups: Int?
    let libraryActivityId: String?
    let sublocationId: String?
    let scrimmageConfig: String?
    let benchmarkId: String?
    let benchmarkVersionId: String?
    let templateActivityEquipment: [Equip]?
    let templateActivityChecklistItems: [Item]?
    let templateStationBlocks: Block?

    static let select = "id,position,type,name,duration_minutes,description,coaching_points,grouping,num_groups,library_activity_id,sublocation_id,"
        + "scrimmage_config:scrimmage_config::text,benchmark_id,benchmark_version_id,template_activity_equipment(asset_id),"
        + "template_activity_checklist_items(position,text),"
        + "template_station_blocks(id,rotate,station_duration_seconds,transition_duration_seconds,"
        + "template_stations(id,position,name,description,coaching_points,sublocation_id,library_activity_id,archived_at,grouping,num_groups,"
        + "benchmark_id,benchmark_version_id,benchmark_shared_occurrence,template_station_equipment(asset_id)))"

    /// The row as the Builder's activity, keeping its id.
    func builder(minutes fallback: Int = 0) -> BuilderActivity {
        var a = BuilderActivity(id: id, type: type == "water_break" ? "break" : type, name: name ?? "", minutes: durationMinutes ?? fallback,
                                description: description, coachingPoints: coachingPoints, libraryId: libraryActivityId,
                                equipment: (templateActivityEquipment ?? []).map(\.assetId))
        a.areaId = sublocationId
        a.grouping = grouping ?? "whole"
        a.numGroups = numGroups
        a.items = (templateActivityChecklistItems ?? []).sorted { ($0.position ?? 0) < ($1.position ?? 0) }.compactMap(\.text)
        a.benchmarkId = benchmarkId
        a.benchmarkVersionId = benchmarkVersionId
        a.scrimmageConfigJSON = scrimmageConfig
        if let b = templateStationBlocks {
            a.blockId = b.id
            a.rotate = b.rotate ?? true
            a.stationMinutes = b.stationDurationSeconds.map { max(1, $0 / 60) } ?? 10
            a.transitionMinutes = b.transitionDurationSeconds.map { max(0, $0 / 60) } ?? 2
            a.stations = (b.templateStations ?? []).filter { $0.archivedAt == nil }.sorted { ($0.position ?? 0) < ($1.position ?? 0) }.map { st in
                var s = BuilderStation(id: st.id, name: st.name ?? "", libraryId: st.libraryActivityId, description: st.description,
                                       coachingPoints: st.coachingPoints, equipment: (st.templateStationEquipment ?? []).map(\.assetId))
                s.areaId = st.sublocationId
                s.grouping = st.grouping ?? "whole"
                s.numGroups = st.numGroups
                s.benchmarkId = st.benchmarkId
                s.benchmarkVersionId = st.benchmarkVersionId
                s.benchmarkShared = st.benchmarkSharedOccurrence ?? false
                return s
            }
        }
        return a
    }
}

extension AppStore {
    func templateActivities(_ templateId: String) async throws -> [TemplateActivityRow] {
        try await api().select("template_activities", [
            "select": TemplateActivityRow.select, "template_id": "eq.\(templateId)", "archived_at": "is.null", "order": "position"])
    }

    /// Where a template was planned for (its areas belong to that location).
    func templateLocation(_ templateId: String) async throws -> String? {
        struct Row: Decodable { let locationId: String? }
        let rows: [Row] = try await api().select("templates", ["select": "location_id", "id": "eq.\(templateId)"])
        return rows.first?.locationId
    }

    func templateWarmup(_ templateId: String) async -> String? {
        struct Row: Decodable { let prePracticeNotes: String? }
        let rows: [Row]? = try? await api().select("templates", ["select": "pre_practice_notes", "id": "eq.\(templateId)"])
        return rows?.first?.prePracticeNotes?.nilIfBlank
    }
}

extension BuilderModel {
    /// Set up for editing one template: my equipment, and areas when the
    /// template has a location. There's no team, so no players or coaches.
    func loadForTemplate(_ store: AppStore, templateId: String, sport: String?) async {
        templateSport = sport ?? "General"
        guard let api = try? await store.api() else { return }
        locations = (try? await store.loadLocations()) ?? []
        locationId = try? await store.templateLocation(templateId)
        await loadAssets(api)
    }

    func saveTemplateActivity(_ a: BuilderActivity, templateId: String, position: Int, store: AppStore) async throws {
        struct IdRow: Decodable { let id: String }
        let api = try await store.api()
        var v: [String: Any] = [
            "name": orNull(a.name.nilIfBlank), "duration_minutes": (a.isBlock || a.minutes <= 0) ? NSNull() as Any : a.minutes as Any,
            "description": orNull(a.description?.nilIfBlank), "coaching_points": orNull(a.coachingPoints?.nilIfBlank),
            "library_activity_id": orNull(a.libraryId), "sublocation_id": orNull(a.areaId),
            "grouping": a.grouping, "num_groups": a.grouping == "groups" ? (a.numGroups ?? 2) as Any : NSNull(),
        ]
        if a.type == "scrimmage", let json = a.scrimmageConfigJSON { v["scrimmage_config"] = ScrimmageRules(json: json).values }
        var id = a.id
        if a.isNew {
            v["template_id"] = templateId
            v["position"] = position
            v["type"] = a.type
            v["benchmark_id"] = orNull(a.benchmarkId)
            v["benchmark_version_id"] = orNull(a.benchmarkVersionId)
            let made: [IdRow] = try await api.insert("template_activities", v, select: "id")
            guard let new = made.first?.id else { throw LiveAPI.Failure(message: "The activity wasn't saved.") }
            id = new
        } else {
            try await api.patch("template_activities", filter: ["id": "eq.\(id)"], values: v)
        }
        try await syncEquipment(api, table: "template_activity_equipment", key: "template_activity_id", wanted: [id: a.equipment])
        if a.isChecklist {
            try await api.delete("template_activity_checklist_items", filter: ["template_activity_id": "eq.\(id)"])
            let items = a.items.compactMap(\.nilIfBlank)
            if !items.isEmpty {
                try await api.insertRows("template_activity_checklist_items", items.enumerated().map {
                    ["template_activity_id": id, "position": $0.offset, "text": $0.element] })
            }
        }
        guard a.isBlock else { return }

        let block: [String: Any] = ["rotate": a.rotate, "station_duration_seconds": a.stationMinutes * 60,
                                    "transition_duration_seconds": a.transitionMinutes * 60]
        let blockId: String
        if let have = a.blockId {
            blockId = have
            try await api.patch("template_station_blocks", filter: ["id": "eq.\(have)"], values: block)
        } else {
            let made: [IdRow] = try await api.insert("template_station_blocks", block.merging(["template_activity_id": id]) { $1 }, select: "id")
            guard let new = made.first?.id else { throw LiveAPI.Failure(message: "The stations weren't saved.") }
            blockId = new
        }
        let existing: [IdRow] = try await api.select("template_stations", [
            "select": "id", "template_station_block_id": "eq.\(blockId)", "archived_at": "is.null"])
        var needs: [String: [String]] = [:]
        for (i, st) in a.stations.enumerated() {
            var s: [String: Any] = [
                "position": i, "name": orNull(st.name.nilIfBlank), "description": orNull(st.description?.nilIfBlank),
                "coaching_points": orNull(st.coachingPoints?.nilIfBlank), "library_activity_id": orNull(st.libraryId),
                "sublocation_id": orNull(st.areaId),
                "grouping": st.grouping, "num_groups": st.grouping == "groups" ? (st.numGroups ?? 2) as Any : NSNull(),
            ]
            if st.isNew {
                s["template_station_block_id"] = blockId
                let made: [IdRow] = try await api.insert("template_stations", s, select: "id")
                guard let new = made.first?.id else { throw LiveAPI.Failure(message: "A station wasn't saved.") }
                needs[new] = st.equipment
            } else {
                try await api.patch("template_stations", filter: ["id": "eq.\(st.id)"], values: s)
                needs[st.id] = st.equipment
            }
        }
        try await syncEquipment(api, table: "template_station_equipment", key: "template_station_id", wanted: needs)
        let now = ISO8601DateFormatter().string(from: Date())
        for e in existing where needs[e.id] == nil {
            try await api.patch("template_stations", filter: ["id": "eq.\(e.id)"], values: ["archived_at": now])
        }
    }
}
