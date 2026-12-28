import SwiftUI

// Builder, continued: what an activity or station needs (team equipment and
// player gear), how its players are split, who goes in which group or starts
// at which station, and the screen for one station. Same rules and columns as
// the website's ActConfig / StationConfig.

// MARK: - Equipment

struct PlanAsset: Decodable, Identifiable, Hashable {
    struct Place: Decodable, Hashable { let locationId: String }
    let id: String
    let name: String
    let type: String
    var sport: String?
    var ownerUserId: String?
    var organizationId: String?
    var acquired: Bool?
    var availableToTeamPlanners: Bool?
    var archivedAt: String?
    var assetLocations: [Place]?

    static let select = "id,name,type,sport,owner_user_id,organization_id,acquired,available_to_team_planners,archived_at,asset_locations(location_id)"

    /// No places listed means it goes everywhere.
    func isAt(_ locationId: String?) -> Bool {
        guard let locationId, let places = assetLocations, !places.isEmpty else { return true }
        return places.contains { $0.locationId == locationId }
    }
}

extension BuilderModel {
    func loadAssets(_ api: LiveAPI) async {
        var all: [PlanAsset] = (try? await api.select("assets", [
            "select": PlanAsset.select, "archived_at": "is.null", "source_catalog_id": "is.null"])) ?? []
        // Something this practice uses may since have been deleted.
        let linked = Set(activities.flatMap { $0.equipment + $0.stations.flatMap(\.equipment) }).subtracting(all.map(\.id))
        if !linked.isEmpty {
            all += (try? await api.select("assets", ["select": PlanAsset.select, "id": "in.(\(linked.joined(separator: ",")))"])) ?? []
        }
        assets = all
    }

    /// What can be picked for this practice: the coach's own, what a coach on
    /// this team shares with planners, and the organization's kept at this
    /// location. Then whatever is already picked, so it can be seen and removed.
    func equipmentChoices(_ kind: AssetKind, selected: [String], store: AppStore) -> [PlanAsset] {
        let team = store.team(teamId)
        let sport = templateSport ?? team?.sport?.nilIfBlank ?? "General"
        let staff = Set(store.staff(of: teamId).compactMap { $0.userId?.lowercased() })
        return assets.filter { a in
            guard a.type == kind.rawValue else { return false }
            if selected.contains(a.id) { return true }
            let s = a.sport?.nilIfBlank ?? "General"
            guard a.archivedAt == nil, a.acquired != false, s == sport || s == "General" || (kind == .gear && sport == "General"),
                  a.isAt(locationId) else { return false }
            if let owner = a.ownerUserId?.lowercased() {
                return owner == store.userId || (a.availableToTeamPlanners == true && staff.contains(owner))
            }
            if let org = a.organizationId, org == team?.organizationId, let locationId {
                return (a.assetLocations ?? []).contains { $0.locationId == locationId }
            }
            return false
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func equipmentNames(_ ids: [String], _ kind: AssetKind) -> [String] {
        ids.compactMap { id in assets.first { $0.id == id && $0.type == kind.rawValue }?.name }
    }

    func addEquipment(_ name: String, _ kind: AssetKind, store: AppStore) async throws -> String {
        let made = try await store.createAsset(name: name, type: kind.rawValue, sport: templateSport ?? store.team(teamId)?.sport ?? "General")
        assets.append(PlanAsset(id: made.id, name: made.name, type: made.type, sport: made.sport, ownerUserId: made.ownerUserId, acquired: true))
        Task { await store.refreshLibrary() }
        return made.id
    }

    func gotEquipment(_ id: String, store: AppStore) async throws {
        try await store.changeAsset(id, ["acquired": true])
        if let i = assets.firstIndex(where: { $0.id == id }) { assets[i].acquired = true }
        Task { await store.refreshLibrary() }
    }

    /// Makes each row's saved equipment match the plan, touching only what differs.
    func syncEquipment(_ api: LiveAPI, table: String, key: String, wanted: [String: [String]]) async throws {
        guard !wanted.isEmpty else { return }
        struct Row: Decodable {
            let practiceActivityId: String?; let stationId: String?
            let templateActivityId: String?; let templateStationId: String?
            let assetId: String
        }
        let rows: [Row] = try await api.select(table, ["select": "\(key),asset_id", "\(key)": "in.(\(wanted.keys.joined(separator: ",")))"])
        var have: [String: Set<String>] = [:]
        for r in rows { if let id = r.practiceActivityId ?? r.stationId ?? r.templateActivityId ?? r.templateStationId { have[id, default: []].insert(r.assetId) } }
        var add: [[String: Any]] = []
        for (id, assets) in wanted {
            let now = have[id] ?? []
            add += orderedUnique(assets).filter { !now.contains($0) }.map { [key: id, "asset_id": $0] }
            let gone = now.subtracting(assets)
            if !gone.isEmpty { try await api.delete(table, filter: [key: "eq.\(id)", "asset_id": "in.(\(gone.joined(separator: ",")))"]) }
        }
        if !add.isEmpty { try await api.insertRows(table, add) }
    }
}

/// "Team equipment" and "Player gear" rows, each opening its picker.
struct EquipmentRows: View {
    @ObservedObject var store: AppStore
    @ObservedObject var model: BuilderModel
    @Binding var selected: [String]

    var body: some View {
        ForEach(AssetKind.allCases, id: \.self) { kind in
            NavigationLink {
                PlanEquipmentPicker(store: store, model: model, kind: kind, selected: $selected)
            } label: {
                ValueRow(title: kind.label, value: model.equipmentNames(selected, kind).joined(separator: ", ").nilIfBlank ?? "None")
            }
        }
    }
}

struct ValueRow: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).foregroundStyle(ROP.ink)
            Text(value).font(.barlow(14)).foregroundStyle(ROP.textMuted).lineLimit(2)
        }
    }
}

private struct PlanEquipmentPicker: View {
    @ObservedObject var store: AppStore
    @ObservedObject var model: BuilderModel
    let kind: AssetKind
    @Binding var selected: [String]
    @State private var newName = ""
    @State private var adding = false
    @State private var error: String?

    private var choices: [PlanAsset] { model.equipmentChoices(kind, selected: selected, store: store) }

    var body: some View {
        List {
            ROPSection {
                HStack {
                    TextField(kind == .gear ? "New gear (e.g. Gloves)" : "New equipment (e.g. Cones)", text: $newName).onSubmit(add)
                    if adding { ProgressView() } else {
                        Button("Add", action: add).disabled(newName.nilIfBlank == nil)
                    }
                }
                if let error { Text(error).font(.barlow(14)).foregroundStyle(ROP.danger) }
            }
            ROPSection {
                if choices.isEmpty { Text("Nothing to pick yet. Add one above.").foregroundStyle(ROP.textDim) }
                ForEach(choices) { a in
                    let on = selected.contains(a.id)
                    HStack {
                        Button { toggle(a.id) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(a.name).foregroundStyle(ROP.ink)
                                    if let n = note(a) { Text(n).font(.barlow(13)).foregroundStyle(ROP.caution) }
                                }
                                Spacer()
                                if on { Image(systemName: "checkmark").foregroundStyle(ROP.field) }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                        if a.acquired == false, a.ownerUserId?.lowercased() == store.userId {
                            Button("Got it") { got(a.id) }.buttonStyle(.ropSmallOutline).accessibilityLabel("Mark \(a.name) as something you have")
                        }
                    }
                }
            } footer: {
                if let l = model.location { Text("Shows what goes everywhere or stays at \(l.name).") }
            }
        }
        .ropForm()
        .ropInlineTitle(kind.label)
    }

    private func note(_ a: PlanAsset) -> String? {
        if a.archivedAt != nil { return "Deleted from your equipment" }
        if a.acquired == false { return "You don't have this yet" }
        if !a.isAt(model.locationId), let l = model.location { return "Not kept at \(l.name)" }
        return nil
    }

    private func toggle(_ id: String) {
        if let i = selected.firstIndex(of: id) { selected.remove(at: i) } else { selected.append(id) }
    }

    private func add() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !adding else { return }
        if let same = choices.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            if !selected.contains(same.id) { selected.append(same.id) }
            newName = ""
            return
        }
        adding = true; error = nil
        Task {
            do {
                selected.append(try await model.addEquipment(name, kind, store: store))
                newName = ""
            } catch { self.error = libraryErrorMessage(error) }
            adding = false
        }
    }

    private func got(_ id: String) {
        error = nil
        Task { do { try await model.gotEquipment(id, store: store) } catch { self.error = libraryErrorMessage(error) } }
    }
}

// MARK: - Groups

enum GroupMaker {
    struct Result { var ids: [String]; var label = "" }

    /// The first `count` groups, padded with empty ones.
    static func padded(_ groups: [[String]], _ count: Int) -> [[String]] {
        (0..<count).map { groups.indices.contains($0) ? groups[$0] : [] }
    }

    static func random(_ players: [Player], count: Int) -> [Result] {
        var out = Array(repeating: Result(ids: []), count: count)
        for (i, p) in players.shuffled().enumerated() { out[i % count].ids.append(p.id) }
        return out
    }

    /// groupByAttribute in constants.js: players who share a value stay
    /// together where they fit, biggest set first, each into the smallest
    /// group; players with no value fill in last. A group holding only one
    /// value is labelled with it.
    static func by(_ players: [Player], count: Int, maxSize: Int?, value: (Player) -> String?, label: (String) -> String) -> [Result] {
        var groups = Array(repeating: [String](), count: count)
        var values = Array(repeating: Set<String>(), count: count)
        var order: [String] = []
        var buckets: [String: [String]] = [:]
        var none: [String] = []
        for p in players {
            guard let v = value(p)?.nilIfBlank else { none.append(p.id); continue }
            if buckets[v] == nil { order.append(v) }
            buckets[v, default: []].append(p.id)
        }
        func smallest() -> Int? {
            groups.indices.filter { maxSize == nil || groups[$0].count < maxSize! }.min { (groups[$0].count, $0) < (groups[$1].count, $1) }
        }
        let bySize = order.enumerated().sorted { a, b in
            let ca = buckets[a.element]!.count, cb = buckets[b.element]!.count
            return ca != cb ? ca > cb : a.offset < b.offset
        }.map(\.element)
        for v in bySize {
            let ids = buckets[v]!
            guard let g = smallest() else { break }
            if maxSize == nil || ids.count <= maxSize! - groups[g].count {
                groups[g] += ids
                values[g].insert(v)
            } else {
                for id in ids { if let g = smallest() { groups[g].append(id); values[g].insert(v) } }
            }
        }
        for id in none { if let g = smallest() { groups[g].append(id) } }
        return groups.indices.map { Result(ids: groups[$0], label: values[$0].count == 1 ? label(values[$0].first!) : "") }
    }
}

/// Whole team, partners or groups, for an activity or inside one station.
struct GroupingPicker: View {
    let whole: String
    @Binding var grouping: String
    @Binding var numGroups: Int?

    var body: some View {
        Picker("Grouping", selection: $grouping) {
            Text(whole).tag("whole")
            Text("Partners").tag("partners")
            Text("Groups").tag("groups")
        }
        .pickerStyle(.segmented)
        if grouping == "groups" {
            let n = Binding(get: { numGroups ?? 2 }, set: { numGroups = $0 })
            Stepper("\(n.wrappedValue) groups", value: n, in: 2...max(6, n.wrappedValue))
        }
    }
}

/// Puts players into groups (or at stations) before practice.
struct GroupBoard: View {
    let title: String
    let names: [String]
    let players: [Player]
    let out: Set<String>
    let sport: String?
    /// Two for pairs.
    var maxSize: Int?
    let footer: String
    @Binding var groups: [GroupMaker.Result]

    private var available: [Player] { players.filter { !out.contains($0.id) } }

    var body: some View {
        let assigned = Set(groups.flatMap(\.ids))
        let left = available.filter { !assigned.contains($0.id) }
        let away = players.filter { out.contains($0.id) }
        List {
            ROPSection {
                HStack(spacing: 8) {
                    Button("Shuffle") { groups = GroupMaker.random(available, count: names.count) }.buttonStyle(.ropSmall)
                    Menu {
                        Button("Position") { group { $0.positions?.first } label: { $0 } }
                        ForEach(RosterRules.handFields(sport), id: \.key) { f in
                            Button(f.label) {
                                group { f.key == "bats" ? $0.bats : $0.throwHand } label: { ["L": "Lefties", "R": "Righties", "S": "Switch"][$0] ?? $0 }
                            }
                        }
                    } label: { Text("Group by") }
                    .buttonStyle(.ropSmallOutline)
                    Spacer()
                    Button("Clear") { groups = names.map { _ in .init(ids: []) } }.buttonStyle(.ropSmallGhost).disabled(assigned.isEmpty)
                }
            } footer: { Text(footer) }
            ForEach(names.indices, id: \.self) { g in
                let here = available.filter { groups.indices.contains(g) && groups[g].ids.contains($0.id) }
                ROPSection {
                    if here.isEmpty { Text("No one yet").foregroundStyle(ROP.textDim) }
                    ForEach(here) { row($0, in: g) }
                } header: {
                    SectionLabel([names[g], groups.indices.contains(g) ? groups[g].label.nilIfBlank : nil].compactMap { $0 }.joined(separator: " · ")
                        + " (\(here.count))")
                }
            }
            if !left.isEmpty {
                ROPSection("Not assigned (\(left.count))") { ForEach(left) { row($0, in: nil) } }
            }
            if !away.isEmpty {
                ROPSection("Out for this practice") {
                    ForEach(away) { Text($0.name).foregroundStyle(ROP.textDim) }
                }
            }
        }
        .ropForm()
        .ropInlineTitle(title)
    }

    private func row(_ p: Player, in g: Int?) -> some View {
        Menu {
            ForEach(names.indices, id: \.self) { i in
                Button { move(p.id, to: i) } label: { if i == g { Label(names[i], systemImage: "checkmark") } else { Text(names[i]) } }
            }
            if g != nil { Divider(); Button("Not assigned") { move(p.id, to: nil) } }
        } label: {
            HStack {
                if let n = p.jerseyNumber?.nilIfBlank { Text("#\(n)").font(.mono(13)).foregroundStyle(ROP.textDim) }
                Text(p.name).foregroundStyle(ROP.ink)
                Spacer()
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(ROP.field)
            }
            .contentShape(Rectangle())
        }
        .accessibilityLabel("\(p.name), \(g.map { names[$0] } ?? "not assigned")")
        .accessibilityHint("Moves this player")
    }

    private func group(_ value: (Player) -> String?, label: (String) -> String) {
        groups = GroupMaker.by(available, count: names.count, maxSize: maxSize, value: value, label: label)
    }

    /// A label like "Lefties" stops being true once a group is changed by hand.
    private func move(_ id: String, to g: Int?) {
        var next = names.indices.map { groups.indices.contains($0) ? groups[$0] : .init(ids: []) }
        for i in next.indices where next[i].ids.contains(id) && i != g { next[i].ids.removeAll { $0 == id }; next[i].label = "" }
        if let g, !next[g].ids.contains(id) { next[g].ids.append(id); next[g].label = "" }
        groups = next
    }
}

/// How an activity splits its players, and who's with whom.
struct ActivityGroupingSection: View {
    @ObservedObject var store: AppStore
    @ObservedObject var model: BuilderModel
    @Binding var activity: BuilderActivity

    private var players: [Player] { store.players(of: model.teamId) }
    private var pairs: Bool { activity.grouping == "partners" }
    private var count: Int {
        guard pairs else { return activity.numGroups ?? 2 }
        return max(1, (players.count + 1) / 2, (activity.groupAssignments.lastIndex { !$0.isEmpty } ?? -1) + 1)
    }

    var body: some View {
        ROPSection {
            GroupingPicker(whole: "Whole team", grouping: Binding(get: { activity.grouping }, set: {
                if $0 != activity.grouping { activity.groupAssignments = [] }
                activity.grouping = $0
            }), numGroups: $activity.numGroups)
            if activity.grouping != "whole", !players.isEmpty {
                let groups = GroupMaker.padded(activity.groupAssignments, count)
                let coming = players.filter { !model.out.contains($0.id) }
                let placed = Set(groups.flatMap { $0 }).intersection(coming.map(\.id)).count
                NavigationLink {
                    GroupBoard(title: pairs ? "Partners" : "Groups", names: (1...count).map { "\(pairs ? "Pair" : "Group") \($0)" },
                               players: players, out: model.out, sport: store.team(model.teamId)?.sport, maxSize: pairs ? 2 : nil,
                               footer: "Leave everyone unassigned to have \(pairs ? "pairs" : "groups") made at random from who's there.",
                               groups: Binding(get: { GroupMaker.padded(activity.groupAssignments, count).map { .init(ids: $0) } },
                                               set: { activity.groupAssignments = $0.map(\.ids) }))
                } label: {
                    ValueRow(title: pairs ? "Who's with whom" : "Who's in each group",
                             value: placed == 0 ? "Random when practice starts" : "\(placed) of \(coming.count) players assigned")
                }
            }
        } header: { SectionLabel("Grouping") }
    }
}

// MARK: - One station

/// A station in the Builder, for whoever plans the whole practice.
struct StationEditor: View {
    @ObservedObject var store: AppStore
    @ObservedObject var model: BuilderModel
    let sport: String?
    let staff: [StaffMember]
    @Binding var station: BuilderStation

    /// Only coaches the server lets plan can be asked to.
    private var planners: [StaffMember] { staff.filter { $0.canBuildPractices == true } }

    var body: some View {
        List {
            StationFields(store: store, model: model, sport: sport, station: $station) {
                if !model.isTemplate { ROPSection {
                    if planners.isEmpty, station.delegatedTo == nil {
                        Text("To ask an assistant to plan this station, turn on Share Practice Planning for them in the team's Coaches tab.")
                            .font(.barlow(14)).foregroundStyle(ROP.textMuted)
                    } else {
                        Picker("Ask a coach", selection: $station.delegatedTo) {
                            Text("No one").tag(String?.none)
                            ForEach(planners) { Text($0.name.nilIfBlank ?? "Coach").tag(String?.some($0.id)) }
                            if let id = station.delegatedTo, !planners.contains(where: { $0.id == id }) {
                                Text(staff.first { $0.id == id }?.name.nilIfBlank ?? "A former coach").tag(String?.some(id))
                            }
                        }
                        if station.delegatedTo != nil {
                            LabeledContent("Status") {
                                Text(station.isPlanned ? "Planned" : "Needs planning")
                                    .foregroundStyle(station.isPlanned ? ROP.field : ROP.caution)
                            }
                            if let when = PlanTime.ago(station.updatedAt) { LabeledContent("Last saved", value: when) }
                        }
                    }
                } header: { SectionLabel("Who plans this station") } footer: {
                    if station.delegatedTo != nil { Text("They're asked on their Home screen once you save the practice.") }
                }
                ROPSection { LeadPicker(staff: staff, coachId: $station.coachId, helperName: $station.helperName) } }
            }
        }
        .ropForm()
        .ropInlineTitle(station.name.nilIfBlank ?? "Station")
    }
}

enum PlanTime {
    static func ago(_ iso: String?) -> String? {
        guard let date = Timestamp.parse(iso) else { return nil }
        if Date().timeIntervalSince(date) < 60 { return "just now" }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f.localizedString(for: date, relativeTo: Date())
    }
}

/// What a station is: its drill, area, grouping, needs and notes. `extra`
/// is what only the coach planning the whole practice sets.
struct StationFields<Extra: View>: View {
    @ObservedObject var store: AppStore
    @ObservedObject var model: BuilderModel
    let sport: String?
    @Binding var station: BuilderStation
    @ViewBuilder var extra: Extra
    @State private var choosingDrill = false

    var body: some View {
        ROPSection {
            TextField("Station name", text: $station.name)
            Button(station.libraryId == nil ? "Use a drill from the library" : "Change drill") { choosingDrill = true }
                .sheet(isPresented: $choosingDrill) { DrillChooser(store: store, sport: sport, onPick: use) }
        }
        extra
        if model.location != nil {
            ROPSection { PlanAreaPicker(store: store, model: model, areaId: $station.areaId, areaName: $station.areaName) }
        }
        ROPSection("Grouping at this station") {
            GroupingPicker(whole: "Together", grouping: $station.grouping, numGroups: $station.numGroups)
        }
        ROPSection("Needs") { EquipmentRows(store: store, model: model, selected: $station.equipment) }
        ROPSection("Description") {
            TextField("What the players do", text: Binding(get: { station.description ?? "" }, set: { station.description = $0 }), axis: .vertical)
                .lineLimit(2...8)
        }
        ROPSection("Coaching focus") {
            TextField("Coaching points", text: Binding(get: { station.coachingPoints ?? "" }, set: { station.coachingPoints = $0 }), axis: .vertical)
                .lineLimit(2...8)
        }
    }

    private func use(_ d: Drill) {
        station.name = d.name
        station.libraryId = d.id
        station.description = d.description
        station.coachingPoints = d.coachingPoints
        station.equipment = d.equipmentIds
        station.grouping = d.grouping ?? "whole"
        station.numGroups = d.numGroups
    }
}

/// The area picker, when this practice has a location.
struct PlanAreaPicker: View {
    @ObservedObject var store: AppStore
    @ObservedObject var model: BuilderModel
    @Binding var areaId: String?
    @Binding var areaName: String?

    var body: some View {
        if let location = model.location {
            AreaPicker(location: location, areaId: $areaId, areaName: $areaName,
                       onAdd: location.ownerUserId?.lowercased() == store.userId ? { try await model.addArea($0, store: store) } : nil)
        }
    }
}
