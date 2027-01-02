import SwiftUI

// Who's with whom, changed right on the live screen: partners, groups and
// who's at each station. Tap a player and then where they go (or another
// player, to swap them), or press and drag. Someone who arrives late is
// placed the same way. Changes show at once, are kept without signal, and
// are saved the way the website's are: a fresh set of session_groups rows.

@MainActor
extension LiveStore {
    private func isHere(_ id: String) -> Bool { status(of: id) == "present" }

    /// An activity's groups with this phone's own moves on top.
    func groups(for activityId: String) -> [LiveGroup] {
        let base = detail?.activityId == activityId ? detail?.groups ?? [] : planGroups[activityId] ?? []
        guard let edits = groupEdits[activityId], !edits.isEmpty else { return base }
        return LiveGrouping.apply(edits, to: base, isHere: isHere)
    }

    /// Here, but in no group of this activity (someone who came late).
    func unplaced(in activityId: String) -> [String] {
        let groups = groups(for: activityId)
        guard !groups.isEmpty else { return [] }
        let grouped = Set(groups.flatMap(\.playerIds))
        return roster.filter { isHere($0) && !grouped.contains($0) }
    }

    var canMovePlayers: Bool { session?.status == "active" }

    /// The station this coach leads in the current block.
    var myStation: PlanStation? { stations.first { $0.teamStaffId.map(myStaffIds.contains) ?? false } }

    /// Changing who leads something, for coaches who can change the plan.
    var changer: LeadChanger? {
        guard !isSample, !coaches.isEmpty else { return nil }
        return LeadChanger(coaches: coaches) { [weak self] target, staffId, helper in
            guard let self else { return nil }
            let problem = await LeadChanger.write(self.api, target, staffId: staffId, helper: helper)
            if problem == nil { await self.loadPlan(quietly: true) }
            return problem
        }
    }

    // MARK: Moving

    /// A tap on a player: pick them up, put them down, or finish a move.
    func tap(_ id: String, in activityId: String) {
        guard let held = picked, held != id else { picked = picked == nil ? id : nil; return }
        let groups = groups(for: activityId)
        let from = groups.first { $0.playerIds.contains(held) }, to = groups.first { $0.playerIds.contains(id) }
        if let to, from == nil { edit(.move(held, to: to.groupNumber), in: activityId) }
        else if let from, let to, from.groupNumber != to.groupNumber { edit(.swap(held, id), in: activityId) }
        else { picked = id }
    }

    func edit(_ change: GroupEdit, in activityId: String) {
        picked = nil
        if isSample { setCurrentGroups(LiveGrouping.apply([change], to: groups(for: activityId), isHere: isHere)); return }
        groupEdits[activityId, default: []].append(change)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        Task { await saveGroups(activityId) }
    }

    /// Each into whichever group has the fewest.
    func place(_ ids: [String], in activityId: String) {
        for id in ids { edit(.placeSmallest(id, stations: isStations(activityId)), in: activityId) }
    }
    private func isStations(_ activityId: String) -> Bool { activities.first { $0.id == activityId }?.isBlock ?? false }

    /// Deals everyone here into pairs, or n groups, at random.
    func shuffle(_ activityId: String, into n: Int?) {
        let ids = roster.filter(isHere).shuffled()
        guard !ids.isEmpty else { return }
        edit(.replace(n.map { LiveGrouping.deal(ids, into: $0) } ?? LiveGrouping.partners(ids)), in: activityId)
    }

    // MARK: Reading and saving

    private struct GroupRow: Decodable {
        struct Member: Decodable { let playerId: String }
        let practiceActivityId: String
        let groupNumber: Int
        let createdAt: String
        let sessionGroupMembers: [Member]?
    }

    /// The newest set of groups for each activity asked for.
    private func fetchGroups(_ activityIds: [String]) async throws -> [String: [LiveGroup]] {
        let rows: [GroupRow] = try await api.select("session_groups", [
            "select": "practice_activity_id,group_number,created_at,session_group_members(player_id)",
            "session_id": "eq.\(sessionId)", "practice_activity_id": "in.(\(activityIds.joined(separator: ",")))",
            "station_id": "is.null", "order": "created_at.desc"])
        var found: [String: [LiveGroup]] = [:]
        for (activityId, all) in Dictionary(grouping: rows, by: \.practiceActivityId) {
            let newest = all.map(\.createdAt).max()
            let set = all.filter { $0.createdAt == newest }.map { row in
                LiveGroup(groupNumber: row.groupNumber, playerIds: (row.sessionGroupMembers ?? []).map(\.playerId))
            }
            found[activityId] = set.sorted { $0.groupNumber < $1.groupNumber }
        }
        return found
    }

    func loadPlanGroups(_ activityId: String) async {
        guard !isSample, activityId != detail?.activityId else { return }
        let generation = groupGeneration
        guard let found = try? await fetchGroups([activityId]), generation == groupGeneration, savingGroups.isEmpty else { return }
        planGroups[activityId] = found[activityId] ?? []
    }

    func saveGroups(_ activityId: String) async {
        guard !savingGroups.contains(activityId) else { return }
        savingGroups.insert(activityId)
        defer { savingGroups.remove(activityId) }
        while let edits = groupEdits[activityId], !edits.isEmpty {
            do {
                let base = try await fetchGroups([activityId])[activityId] ?? []
                let result = LiveGrouping.apply(edits, to: base, isHere: isHere)
                if result != base, !result.isEmpty { try await insert(result, activityId, replacing: edits.count) }
                if detail?.activityId == activityId { setCurrentGroups(result) }
                planGroups[activityId] = result
                groupEdits[activityId]?.removeFirst(edits.count)
                groupGeneration += 1
            } catch {
                // No signal, or a sign-in about to be refreshed: tried again shortly.
                if LiveOfflineQueue.isConnection(error) || (error as? LiveAPI.Failure)?.status == 401 { return }
                groupEdits[activityId] = nil
                errorMessage = "Couldn't save that move. Try again."
                return
            }
        }
        groupEdits[activityId] = nil
    }

    private func insert(_ groups: [LiveGroup], _ activityId: String, replacing edits: Int) async throws {
        struct Made: Decodable { let id: String; let groupNumber: Int }
        // One request, so they share the time that marks them as a set.
        let made: [Made] = try await api.insert("session_groups", groups.map {
            ["session_id": sessionId, "practice_activity_id": activityId, "group_number": $0.groupNumber, "created_by": userId] as [String: Any]
        }, select: "id,group_number")
        let members = made.flatMap { m in (groups.first { $0.groupNumber == m.groupNumber }?.playerIds ?? []).map { ["group_id": m.id, "player_id": $0] } }
        guard !members.isEmpty else { return }
        do { try await api.insertRows("session_group_members", members) } catch {
            // The server has the set without its players: send the whole thing again.
            groupEdits[activityId]?.replaceSubrange(0..<edits, with: [.replace(groups)])
            throw error
        }
    }

    /// Someone who just arrived joins the smallest group of each later drill.
    /// The drill being run is left to the coach.
    func placeLatecomers() async {
        let players = latecomers, later = activities.dropFirst(index + 1).map(\.id)
        guard !players.isEmpty else { return }
        guard !later.isEmpty else { latecomers.subtract(players); return }
        guard let found = try? await fetchGroups(later) else { return }
        latecomers.subtract(players)
        for (activityId, groups) in found {
            let grouped = Set(groups.flatMap(\.playerIds))
            let missing = players.filter { !grouped.contains($0) && isHere($0) }.sorted()
            guard !missing.isEmpty else { continue }
            groupEdits[activityId, default: []] += missing.map { .placeSmallest($0, stations: isStations(activityId)) }
            await saveGroups(activityId)
        }
    }
}

// MARK: - Views

/// A player who can be tapped or dragged to another group.
struct PlayerChip: View {
    @ObservedObject var store: LiveStore
    let id: String
    let activityId: String
    var waiting = false

    var body: some View {
        let held = store.picked == id
        let number = store.detail?.players[id]?.jerseyNumber ?? ""
        let fill: Color = held ? Palette.accent : waiting ? Palette.caution.opacity(0.22) : Color.white.opacity(0.1)
        let edge: Color = waiting && !held ? Palette.caution : .clear
        Button { store.tap(id, in: activityId) } label: {
            HStack(spacing: 4) {
                if !number.isEmpty { Text("#\(number)").font(.system(size: 12, weight: .bold).monospacedDigit()).opacity(0.7) }
                Text(store.playerName(id)).font(.system(size: 16, weight: .semibold)).lineLimit(1)
            }
            .foregroundColor(held ? .black : .white)
            .padding(.horizontal, 11).frame(height: 36)
            .background(fill, in: Capsule())
            .overlay(Capsule().strokeBorder(edge, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .draggable(id) {
            Text(store.playerName(id)).font(.system(size: 16, weight: .bold)).foregroundColor(.black)
                .padding(.horizontal, 14).frame(height: 38).background(Palette.accent, in: Capsule())
        }
        .accessibilityLabel(store.playerName(id))
        .accessibilityAddTraits(held ? .isSelected : [])
        .accessibilityHint(store.picked == nil ? "Shows what they're working on, and picks them up to move" : "")
    }
}

/// Somewhere a player can be put: takes drops, and a tap while one is held.
private struct GroupTarget: ViewModifier {
    @ObservedObject var store: LiveStore
    let activityId: String
    let number: Int
    @State private var over = false

    private var open: Bool {
        guard let held = store.picked else { return false }
        return store.groups(for: activityId).first { $0.groupNumber == number }?.playerIds.contains(held) != true
    }

    func body(content: Content) -> some View {
        content
            .overlay(RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Palette.accent, style: StrokeStyle(lineWidth: over ? 3 : 1.5, dash: over ? [] : [6, 4])).opacity(open || over ? 1 : 0))
            .contentShape(Rectangle())
            .onTapGesture { if open, let held = store.picked { store.edit(.move(held, to: number), in: activityId) } }
            .dropDestination(for: String.self) { ids, _ in
                guard let id = ids.first, store.detail?.players[id] != nil else { return false }
                store.edit(.move(id, to: number), in: activityId)
                return true
            } isTargeted: { over = $0 }
    }
}

extension View {
    func groupTarget(_ store: LiveStore, _ activityId: String, _ number: Int) -> some View {
        modifier(GroupTarget(store: store, activityId: activityId, number: number))
    }
}

/// The players of one group, wrapping, with a plain way in while one is held.
struct GroupChips: View {
    @ObservedObject var store: LiveStore
    let activityId: String
    let number: Int

    var body: some View {
        let all = store.groups(for: activityId).first { $0.groupNumber == number }?.playerIds ?? []
        let ids = all.filter { store.status(of: $0) == "present" }
        FlowLayout(spacing: 6) {
            ForEach(ids, id: \.self) { PlayerChip(store: store, id: $0, activityId: activityId) }
            if let held = store.picked, !all.contains(held) {
                Button { store.edit(.move(held, to: number), in: activityId) } label: {
                    // Just a plus beside names, so picking someone up doesn't make the rows jump.
                    HStack(spacing: 6) {
                        Image(systemName: "plus")
                        if ids.isEmpty { Text("Move here") }
                    }
                    .font(.system(size: 15, weight: .bold)).foregroundColor(Palette.accent)
                    .padding(.horizontal, ids.isEmpty ? 11 : 0).frame(minWidth: 36).frame(height: 36)
                    .background(Palette.accent.opacity(0.16), in: Capsule())
                }
                .accessibilityLabel("Move \(store.playerName(held)) here")
            }
        }
    }
}

/// Here but not in a group: late arrivals, and anyone taken out.
struct WaitingPlayers: View {
    @ObservedObject var store: LiveStore
    let activityId: String

    var body: some View {
        let ids = store.unplaced(in: activityId)
        if !ids.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Not in a group", systemImage: "person.badge.plus").font(.system(size: 14, weight: .bold)).foregroundColor(Palette.caution)
                    Spacer()
                    Button(ids.count == 1 ? "Place for me" : "Place all") {
                        store.place(ids, in: activityId)
                    }
                    .font(.system(size: 14, weight: .bold)).foregroundColor(Palette.accent).frame(minHeight: 32)
                    .accessibilityHint("Puts them in the smallest group")
                }
                FlowLayout(spacing: 6) {
                    ForEach(ids, id: \.self) { PlayerChip(store: store, id: $0, activityId: activityId, waiting: true) }
                }
            }
            .padding(12)
            .background(Palette.caution.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

/// A drill's partners or groups, to read and to change.
struct GroupEditor: View {
    @ObservedObject var store: LiveStore
    let activity: PlanActivity

    private var groups: [LiveGroup] { store.groups(for: activity.id) }
    private func here(_ g: LiveGroup) -> [String] { g.playerIds.filter { store.status(of: $0) == "present" } }

    var body: some View {
        let shown = groups.filter { !here($0).isEmpty }
        if !groups.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    LiveLabel(shown.filter { here($0).count <= 2 }.count * 2 >= shown.count ? "Partners" : "Groups")
                    Spacer()
                    splitMenu("Change", "shuffle")
                }
                WaitingPlayers(store: store, activityId: activity.id)
                ForEach(Array(shown.enumerated()), id: \.element.groupNumber) { i, g in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(i + 1)").font(.system(size: 14, weight: .heavy).monospacedDigit()).foregroundColor(Palette.accent).frame(width: 18, alignment: .leading)
                        GroupChips(store: store, activityId: activity.id, number: g.groupNumber)
                        Spacer(minLength: 0)
                        if here(g).count == 1, store.picked == nil {
                            Text("Needs a partner").font(.system(size: 13, weight: .semibold)).foregroundColor(Palette.caution)
                        }
                    }
                    .padding(.vertical, 6).padding(.horizontal, 10)
                    .background(Palette.card, in: RoundedRectangle(cornerRadius: 12))
                    .groupTarget(store, activity.id, g.groupNumber)
                }
                if let held = store.picked {
                    HStack(spacing: 8) {
                        target("New group", "plus.circle") { store.edit(.move(held, to: (groups.map(\.groupNumber).max() ?? 0) + 1), in: activity.id) }
                        if groups.contains(where: { $0.playerIds.contains(held) }) {
                            target("Sit out", "minus.circle") { store.edit(.takeOut(held), in: activity.id) }
                        }
                    }
                }
            }
        } else if ["activity", "benchmark"].contains(activity.type), !store.isSample, (store.presentCount ?? 0) > 1 {
            splitMenu("Split into partners or groups", "person.2")
        }
    }

    private func target(_ title: String, _ icon: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Label(title, systemImage: icon).font(.system(size: 15, weight: .bold)).frame(maxWidth: .infinity).frame(height: 44)
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.accent, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
        }
        .foregroundColor(Palette.accent)
    }

    private func splitMenu(_ title: String, _ icon: String) -> some View {
        Menu {
            Button("Shuffle into partners") { store.shuffle(activity.id, into: nil) }
            ForEach(2..<7) { n in
                if n <= (store.presentCount ?? 0) { Button("Shuffle into \(n) groups") { store.shuffle(activity.id, into: n) } }
            }
        } label: {
            Label(title, systemImage: icon).font(.system(size: 14, weight: .bold)).foregroundColor(Palette.accent).frame(minHeight: 32)
        }
    }
}

/// What to do with the player in hand, above the controls where it's always seen.
struct MovingBar: View {
    @ObservedObject var store: LiveStore
    /// The activity whose players these are.
    let activityId: String?
    @State private var card: PlayerCardTarget?

    var body: some View {
        // Always there, so the card stays open once nobody is held.
        VStack(spacing: 0) { bar }
            .sheet(item: $card) { t in LivePlayerCard(store: store, target: t) { store.picked = t.playerId } }
    }

    @ViewBuilder private var bar: some View {
        if let held = store.picked {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Text(store.playerName(held)).font(.system(size: 18, weight: .heavy)).lineLimit(1)
                    Spacer(minLength: 0)
                    if !store.isSample {
                        Button { card = PlayerCardTarget(playerId: held, activityId: activityId); store.picked = nil } label: {
                            Label("Player card", systemImage: "person.text.rectangle").font(.system(size: 15, weight: .heavy))
                                .padding(.horizontal, 12).frame(height: 36).background(.black.opacity(0.14), in: Capsule())
                        }
                    }
                    Button { store.picked = nil } label: {
                        Image(systemName: "xmark").font(.system(size: 15, weight: .heavy)).frame(width: 36, height: 36)
                    }
                    .accessibilityLabel("Put down")
                }
                if let line = store.focusLine(held, in: activityId) {
                    Text(line).font(.system(size: 16, weight: .semibold)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
                Text("To move them, tap where they go or a player to swap").font(.system(size: 13, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundColor(.black)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(Palette.accent)
        }
    }
}

/// The live screens' small section heading.
struct LiveLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text.uppercased()).font(.system(size: 12, weight: .heavy)).tracking(1.5).foregroundColor(Palette.muted) }
}
