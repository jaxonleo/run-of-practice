import SwiftUI
import UIKit

// Build My Station: an assistant asked to plan a station gets a screen with
// only that station, never the whole Builder (the website's
// MyStationBuilder.jsx). Each save goes through update_station_content, which
// writes that one station, so two coaches can plan at the same time.

extension AppStore {
    /// Stations in this practice this coach was asked to plan. Always empty
    /// for whoever runs the team: they get the whole Builder.
    func myStations(practiceId: String) async throws -> Set<String> {
        let me = data.staff.filter {
            $0.userId?.lowercased() == userId && $0.canBuildPractices == true && !canManage(teamId: $0.teamId) && canPlan(teamId: $0.teamId)
        }.map(\.id)
        guard !me.isEmpty else { return [] }
        struct Row: Decodable { let id: String }
        let rows: [Row] = try await api().select("stations", [
            "select": "id,station_blocks!inner(practice_activities!inner(practice_id))",
            "delegated_to": "in.(\(me.joined(separator: ",")))", "archived_at": "is.null",
            "station_blocks.practice_activities.practice_id": "eq.\(practiceId)",
            "station_blocks.practice_activities.archived_at": "is.null"])
        return Set(rows.map(\.id))
    }
}

/// Opens the Builder, or Build My Station for a coach asked to plan one.
struct PlanScreen: View {
    @ObservedObject var store: AppStore
    let route: BuilderRoute
    private enum Phase { case checking, full, mine, failed }
    @State private var phase = Phase.checking
    @Environment(\.dismiss) private var dismiss

    private var practice: Practice? { store.data.practices.first { $0.id == route.practiceId } }

    var body: some View {
        if route.practiceId == nil || phase == .full || practice.map({ store.canManage(teamId: $0.teamId) }) == true {
            BuilderView(store: store, route: route)
        } else if phase == .mine, let id = route.practiceId {
            MyStationView(store: store, practiceId: id, teamId: practice?.teamId ?? "", focus: route.stationId)
        } else {
            NavigationStack {
                Group {
                    if phase == .failed {
                        VStack(spacing: 16) {
                            EmptyState(icon: "wifi.exclamationmark", title: "Couldn't open the plan", message: "Check your connection and try again.")
                            Button("Try again") { Task { await check() } }.buttonStyle(.ropOutline)
                        }
                        .padding(24)
                    } else { ProgressView() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(ROP.canvas)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            }
            .task { await check() }
        }
    }

    private func check() async {
        guard let id = route.practiceId else { return }
        phase = .checking
        do { phase = try await store.myStations(practiceId: id).isEmpty ? .full : .mine } catch { phase = .failed }
    }
}

struct MyStationView: View {
    @ObservedObject var store: AppStore
    @StateObject private var model: BuilderModel
    let focus: String?
    @Environment(\.dismiss) private var dismiss
    @State private var path: [String] = []
    /// Every station of mine seen while this is open, in plan order. One
    /// that's removed or handed to someone else stays, so notes aren't lost.
    @State private var mine: [String] = []
    @State private var drafts: [String: BuilderStation] = [:]
    @State private var saved: [String: BuilderStation] = [:]
    @State private var saving: Set<String> = []
    @State private var errors: [String: String] = [:]
    /// Goes up with each save, so a refresh that began before it is ignored.
    @State private var saves = 0
    @State private var confirmDiscard = false
    @State private var copied = false

    init(store: AppStore, practiceId: String, teamId: String, focus: String?) {
        self.store = store
        self.focus = focus
        _model = StateObject(wrappedValue: BuilderModel(practiceId: practiceId, teamId: teamId))
    }

    private var staff: [StaffMember] { store.staff(of: model.teamId) }
    private var myStaffId: String? { staff.first { $0.userId?.lowercased() == store.userId }?.id }
    private var blocks: [BuilderActivity] { model.activities.filter { a in a.isBlock && a.stations.contains { mine.contains($0.id) } } }
    private var lost: [String] { mine.filter { current($0)?.delegatedTo != myStaffId } }

    private func current(_ id: String) -> BuilderStation? { model.activities.flatMap(\.stations).first { $0.id == id } }
    private func hasChanges(_ id: String) -> Bool { drafts[id] != saved[id] }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if !model.loading, mine.isEmpty {
                    EmptyState(icon: "list.bullet.clipboard", title: model.error == nil ? "Nothing to plan here" : "Couldn't open the plan",
                               message: model.error ?? "You haven't been asked to plan a station in this practice.")
                }
                if !lost.isEmpty {
                    ROPSection("No longer yours") { ForEach(lost, id: \.self) { row($0) } }
                }
                ForEach(blocks) { block in
                    ROPSection {
                        ForEach(block.stations.filter { mine.contains($0.id) && !lost.contains($0.id) }) { row($0.id) }
                    } header: { SectionLabel("Yours to plan · \(block.name.nilIfBlank ?? "Station block")") } footer: {
                        Text("Each station is \(block.stationMinutes) min.")
                    }
                    let others = block.stations.filter { !mine.contains($0.id) }
                    if !others.isEmpty {
                        ROPSection("Other stations") {
                            ForEach(others) { ValueRow(title: $0.name.nilIfBlank ?? "Station", value: summary($0)) }
                        }
                    }
                }
            }
            .ropForm()
            .navigationTitle("Build My Station")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: String.self) { editor($0) }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { if mine.contains(where: hasChanges) { confirmDiscard = true } else { dismiss() } }
                }
            }
            .overlay { if model.loading { ProgressView() } }
            .confirmationDialog("Discard your changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard changes", role: .destructive) { dismiss() }
                Button("Keep editing", role: .cancel) {}
            }
        }
        .interactiveDismissDisabled()
        .task {
            await model.load(store)
            take(model.activities)
            if let focus, mine.contains(focus) { path = [focus] } else if mine.count == 1 { path = mine }
            // The website's pace for noticing what other coaches changed.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(25))
                if !Task.isCancelled { await refresh() }
            }
        }
    }

    private func row(_ id: String) -> some View {
        let station = drafts[id] ?? BuilderStation()
        let status = lost.contains(id) ? "Open to copy your notes" : hasChanges(id) ? "Not saved yet" : (current(id)?.isPlanned == true ? "Planned" : "Needs planning")
        return NavigationLink(value: id) {
            VStack(alignment: .leading, spacing: 2) {
                Text(station.name.nilIfBlank ?? "Station").foregroundStyle(ROP.ink)
                Text(status).font(.barlow(14, .semibold)).foregroundStyle(status == "Planned" ? ROP.field : ROP.caution)
            }
        }
    }

    private func summary(_ st: BuilderStation) -> String {
        let lead = staff.first { $0.id == st.coachId }?.name.nilIfBlank ?? st.helperName?.nilIfBlank
        let gear = AssetKind.allCases.flatMap { model.equipmentNames(st.equipment, $0) }
        return [lead.map { "Led by \($0)" } ?? "No lead set", gear.isEmpty ? nil : gear.joined(separator: ", "), lastSaved(st)]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func lastSaved(_ st: BuilderStation) -> String? {
        PlanTime.ago(st.updatedAt).map { when in
            "Last saved \(when)" + (staff.first { $0.id == st.updatedBy }?.name.nilIfBlank.map { " by \($0)" } ?? "")
        }
    }

    @ViewBuilder private func editor(_ id: String) -> some View {
        let station = Binding(get: { drafts[id] ?? BuilderStation() }, set: { drafts[id] = $0 })
        if lost.contains(id) {
            lostNotes(station.wrappedValue, removed: current(id) == nil)
        } else {
            List {
                if let error = errors[id] {
                    ROPSection { Text(error).foregroundStyle(ROP.danger) }
                }
                StationFields(store: store, model: model, sport: store.team(model.teamId)?.sport, station: station) { EmptyView() } more: { EmptyView() }
                if let text = current(id).flatMap(lastSaved) {
                    ROPSection { Text(text).font(.barlow(14)).foregroundStyle(ROP.textMuted) }
                }
            }
            .ropForm()
            .ropInlineTitle(station.wrappedValue.name.nilIfBlank ?? "My station")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving.contains(id) ? "Saving…" : hasChanges(id) ? "Save" : "Saved") { Task { await save(id) } }
                        .fontWeight(.bold)
                        .disabled(saving.contains(id) || !hasChanges(id))
                }
            }
        }
    }

    private func lostNotes(_ st: BuilderStation, removed: Bool) -> some View {
        let notes = [st.name, st.description ?? "", st.coachingPoints ?? ""].compactMap(\.nilIfBlank).joined(separator: "\n")
        return List {
            ROPSection {
                Text(removed ? "This station was removed from the plan" : "You're no longer asked to plan this station")
                    .font(.barlow(16, .semibold)).foregroundStyle(ROP.caution)
                Text("Anything you hadn't saved is only here. Copy your notes if you want to keep them.")
                    .font(.barlow(14)).foregroundStyle(ROP.textMuted)
            }
            if !notes.isEmpty {
                ROPSection("Your notes") {
                    Text(notes).textSelection(.enabled)
                    Button(copied ? "Copied" : "Copy my notes") { UIPasteboard.general.string = notes; copied = true }
                }
            }
        }
        .ropForm()
        .ropInlineTitle(st.name.nilIfBlank ?? "Station")
        .onDisappear { copied = false }
    }

    /// Takes in the plan as it is now, never over something being typed.
    private func take(_ activities: [BuilderActivity]) {
        model.activities = activities
        for st in activities.flatMap(\.stations) where st.delegatedTo != nil && st.delegatedTo == myStaffId {
            if !mine.contains(st.id) { mine.append(st.id) }
            if drafts[st.id] == saved[st.id] { drafts[st.id] = st; saved[st.id] = st }
        }
    }

    private func refresh() async {
        let before = saves
        guard let latest = try? await model.latestPlan(store), before == saves, saving.isEmpty else { return }
        take(latest)
    }

    private func save(_ id: String) async {
        guard let st = drafts[id], !saving.contains(id), let practiceId = model.practiceId,
              let block = model.activities.first(where: { $0.stations.contains { $0.id == id } }) else { return }
        saving.insert(id)
        errors[id] = nil
        saves += 1
        do {
            try await store.api().call("update_station_content", [
                "p_practice_id": practiceId, "p_activity_id": block.id, "p_station_id": id,
                "p_name": orNull(st.name.nilIfBlank), "p_description": orNull(st.description?.nilIfBlank),
                "p_coaching_points": orNull(st.coachingPoints?.nilIfBlank), "p_library_activity_id": orNull(st.libraryId),
                "p_sublocation_id": orNull(st.areaId), "p_grouping": st.grouping,
                "p_num_groups": st.grouping == "groups" ? (st.numGroups ?? 2) as Any : NSNull(),
                "p_equipment_asset_ids": orderedUnique(st.equipment)])
            saved[id] = st
        } catch {
            let text = error.localizedDescription
            errors[id] = text.contains("STATION_NOT_FOUND") ? "This station was removed from the plan before your save went through."
                : text.contains("NOT_AUTHORIZED") ? "You're no longer asked to plan this station."
                : "Couldn't save. Check your connection and try again."
        }
        saving.remove(id)
        await refresh()
    }
}
