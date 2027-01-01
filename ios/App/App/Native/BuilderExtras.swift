import SwiftUI

// Builder add-ons: the website's PRACTICE_COMPONENT_TYPES checklist kinds, a
// "who leads this" picker (a coach on the team or a helper by name), the
// benchmark picker (adopts the benchmark for the team, like
// adoptBenchmarkForTeam), and Save as template (copies the saved practice's
// tree into the template tables, like saveTemplateTree).

enum BuilderComponent {
    struct Checklist { let name: String; let minutes: Int; let icon: String }
    static let checklists = [
        Checklist(name: "Intro", minutes: 5, icon: "megaphone"),
        Checklist(name: "Closer", minutes: 5, icon: "flag.checkered"),
        Checklist(name: "Checklist", minutes: 5, icon: "checklist"),
        Checklist(name: "Water Break", minutes: 2, icon: "drop"),
        Checklist(name: "Stretch", minutes: 5, icon: "figure.flexibility"),
        Checklist(name: "Other", minutes: 5, icon: "square.dashed"),
    ]
    static let scrimmageSports: Set<String> = ["baseball", "softball"]
}

/// team_staff_id or helper_name, never both (the website's coach/helper field).
struct LeadPicker: View {
    let staff: [StaffMember]
    @Binding var coachId: String?
    @Binding var helperName: String?
    var compact = false
    /// Coaches marked out for this practice.
    var out: Set<String> = []
    @State private var helperMode = false

    private var coaches: [StaffMember] { staff.filter { ["head_coach", "assistant_coach"].contains($0.role ?? "") } }
    private func name(_ s: StaffMember) -> String {
        let n = [s.firstName, s.lastName].compactMap { $0?.nilIfBlank }.joined(separator: " ")
        return n.isEmpty ? (s.inviteEmail ?? "Coach") : n
    }

    var body: some View {
        let selection = Binding<String>(
            get: { coachId.map { "staff:\($0)" } ?? (helperMode || helperName?.nilIfBlank != nil ? "helper" : "") },
            set: { v in
                if v.hasPrefix("staff:") { coachId = String(v.dropFirst(6)); helperName = nil; helperMode = false }
                else if v == "helper" { coachId = nil; helperMode = true }
                else { coachId = nil; helperName = nil; helperMode = false }
            })
        Picker(compact ? "Led by" : "Who leads it", selection: selection) {
            Text("No one set").tag("")
            ForEach(coaches) { Text(out.contains($0.id) ? "\(name($0)) (out)" : name($0)).tag("staff:\($0.id)") }
            Text("A helper…").tag("helper")
        }
        .font(compact ? .barlow(14) : .barlow(16, .medium))
        if selection.wrappedValue == "helper" {
            TextField("Helper's name, e.g. a parent", text: Binding(get: { helperName ?? "" }, set: { helperName = $0 }))
                .font(compact ? .barlow(14) : .barlow(16, .medium))
        }
    }
}

struct BenchmarkChooser: View {
    @ObservedObject var store: AppStore
    let teamId: String
    let sport: String?
    var onPick: (BenchmarkDef, BenchmarkDef.Version) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var items: [BenchmarkDef]?
    @State private var failed = false
    @State private var adopting = false

    var body: some View {
        NavigationStack {
            Group {
                if let items {
                    if items.isEmpty {
                        EmptyState(icon: "gauge.with.dots.needle.33percent", title: "No benchmarks yet",
                                   message: "Make one in Library > Benchmarks, then add it to a practice here.")
                    } else {
                        List(items) { bm in
                            Button { pick(bm) } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(bm.title).font(.barlow(16, .semibold)).foregroundStyle(ROP.ink)
                                        Text([bm.sport ?? "General", bm.isTeam ? "Team" : "Each player"].joined(separator: " · "))
                                            .font(.barlow(13)).foregroundStyle(ROP.textDim)
                                    }
                                    Spacer()
                                    Text(PracticeFormat.minutes(bm.latest?.plannedMinutes ?? 10)).font(.mono(13)).foregroundStyle(ROP.field)
                                }
                            }
                            .disabled(adopting)
                            .ropRow()
                        }
                    }
                } else if failed {
                    EmptyState(icon: "wifi.exclamationmark", title: "Couldn't load benchmarks")
                } else { ProgressView() }
            }
            .ropForm()
            .navigationTitle("Add a benchmark")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .tint(ROP.field)
        .task {
            do {
                items = try await store.loadBenchmarks().filter {
                    $0.archivedAt == nil && $0.latest != nil && ($0.sport == sport || $0.sport == "General")
                }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            } catch { failed = true }
        }
    }

    private func pick(_ bm: BenchmarkDef) {
        guard let v = bm.latest else { return }
        adopting = true
        Task {
            // Adopting keeps it measurable for this team even if its author leaves. Best effort, like the website.
            if !teamId.isEmpty, let api = try? await store.api() {
                try? await api.call("adopt_benchmark_for_team", ["p_benchmark_id": bm.id, "p_team_id": teamId, "p_version_id": v.id])
            }
            onPick(bm, v)
            dismiss()
        }
    }
}

extension AppStore {
    /// saveTemplateTree for a saved practice: a new template of mine with
    /// the practice's activities, checklist steps, equipment and stations.
    /// Team-only parts (who leads, groups' players, tag snapshots) stay behind.
    func saveTemplate(fromPractice practiceId: String, name: String, sport: String?, teamId: String,
                      locationId: String?, notes: String?) async throws {
        struct Equip: Decodable { let assetId: String }
        struct Item: Decodable { let position: Int?; let text: String? }
        struct Station: Decodable {
            let position: Int?; let name: String?; let description: String?; let coachingPoints: String?
            let sublocationId: String?; let libraryActivityId: String?; let archivedAt: String?
            let grouping: String?; let numGroups: Int?
            let benchmarkId: String?; let benchmarkVersionId: String?; let benchmarkSharedOccurrence: Bool?
            let stationEquipment: [Equip]?
        }
        struct Block: Decodable { let rotate: Bool?; let stationDurationSeconds: Int?; let transitionDurationSeconds: Int?; let stations: [Station]? }
        struct Act: Decodable {
            let position: Int; let type: String; let name: String?; let durationMinutes: Int?
            let description: String?; let coachingPoints: String?; let grouping: String?; let numGroups: Int?
            let libraryActivityId: String?; let sublocationId: String?
            let scrimmageConfig: String?; let benchmarkId: String?; let benchmarkVersionId: String?
            let practiceActivityEquipment: [Equip]?
            let practiceActivityChecklistItems: [Item]?
            let stationBlocks: Block?
        }
        struct IdOnly: Decodable { let id: String }
        let api = try await api()
        let acts: [Act] = try await api.select("practice_activities", [
            "select": "position,type,name,duration_minutes,description,coaching_points,grouping,num_groups,library_activity_id,sublocation_id,"
                + "scrimmage_config:scrimmage_config::text,benchmark_id,benchmark_version_id,practice_activity_equipment(asset_id),"
                + "practice_activity_checklist_items(position,text),station_blocks(rotate,station_duration_seconds,transition_duration_seconds,"
                + "stations(position,name,description,coaching_points,sublocation_id,library_activity_id,archived_at,grouping,num_groups,"
                + "benchmark_id,benchmark_version_id,benchmark_shared_occurrence,station_equipment(asset_id)))",
            "practice_id": "eq.\(practiceId)", "archived_at": "is.null", "order": "position"])
        let made: [IdOnly] = try await api.insert("templates", [
            "owner_user_id": userId, "name": name, "sport": sport ?? "General", "location_id": orNull(locationId),
            "default_team_id": teamId, "pre_practice_notes": orNull(notes),
        ], select: "id")
        guard let templateId = made.first?.id else { throw LiveAPI.Failure(message: "The template wasn't saved.") }
        for (i, a) in acts.enumerated() {
            var row: [String: Any] = [
                "template_id": templateId, "position": i, "type": a.type, "name": orNull(a.name),
                "duration_minutes": orNull(a.durationMinutes), "description": orNull(a.description),
                "coaching_points": orNull(a.coachingPoints), "grouping": a.grouping ?? "whole", "num_groups": orNull(a.numGroups),
                "library_activity_id": orNull(a.libraryActivityId), "sublocation_id": orNull(a.sublocationId),
                "benchmark_id": orNull(a.benchmarkId), "benchmark_version_id": orNull(a.benchmarkVersionId),
            ]
            if a.type == "scrimmage", let json = a.scrimmageConfig, let cfg = try? JSONSerialization.jsonObject(with: Data(json.utf8)) {
                row["scrimmage_config"] = cfg
            }
            let created: [IdOnly] = try await api.insert("template_activities", row, select: "id")
            guard let actId = created.first?.id else { throw LiveAPI.Failure(message: "An activity wasn't copied.") }
            if let eq = a.practiceActivityEquipment, !eq.isEmpty {
                try await api.insertRows("template_activity_equipment", eq.map { ["template_activity_id": actId, "asset_id": $0.assetId] })
            }
            let items = (a.practiceActivityChecklistItems ?? []).sorted { ($0.position ?? 0) < ($1.position ?? 0) }.compactMap { $0.text?.nilIfBlank }
            if a.type == "checklist", !items.isEmpty {
                try await api.insertRows("template_activity_checklist_items", items.enumerated().map {
                    ["template_activity_id": actId, "position": $0.offset, "text": $0.element] })
            }
            if a.type == "station_block", let b = a.stationBlocks {
                let blocks: [IdOnly] = try await api.insert("template_station_blocks", [
                    "template_activity_id": actId, "rotate": b.rotate ?? true,
                    "station_duration_seconds": b.stationDurationSeconds ?? 600, "transition_duration_seconds": b.transitionDurationSeconds ?? 120,
                ], select: "id")
                guard let blockId = blocks.first?.id else { continue }
                let stations = (b.stations ?? []).filter { $0.archivedAt == nil }.sorted { ($0.position ?? 0) < ($1.position ?? 0) }
                for (si, st) in stations.enumerated() {
                    let sts: [IdOnly] = try await api.insert("template_stations", [
                        "template_station_block_id": blockId, "position": si, "name": orNull(st.name),
                        "description": orNull(st.description), "coaching_points": orNull(st.coachingPoints),
                        "sublocation_id": orNull(st.sublocationId), "library_activity_id": orNull(st.libraryActivityId),
                        "grouping": st.grouping ?? "whole", "num_groups": orNull(st.numGroups),
                        "benchmark_id": orNull(st.benchmarkId), "benchmark_version_id": orNull(st.benchmarkVersionId),
                        "benchmark_shared_occurrence": st.benchmarkSharedOccurrence ?? false,
                    ], select: "id")
                    if let stId = sts.first?.id, let eq = st.stationEquipment, !eq.isEmpty {
                        try await api.insertRows("template_station_equipment", eq.map { ["template_station_id": stId, "asset_id": $0.assetId] })
                    }
                }
            }
        }
    }
}
