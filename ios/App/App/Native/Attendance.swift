import SwiftUI

// Who's expected at a practice, and who has been coming. The plan shows known
// attendance beside the work, so a coach can see who is free to lead what and
// which stations still need someone.

/// Who a practice will be without, as far as anyone has said.
struct KnownAbsences: Equatable {
    var players: Set<String> = []
    var late: Set<String> = []
    var early: Set<String> = []
    /// Nil when the server can't say (coach absences came later than the app).
    var coaches: Set<String>?
}

struct AttendanceRecord: Hashable {
    var came = 0
    var of = 0
    var rate: Double { of == 0 ? 0 : Double(came) / Double(of) }
}

extension AppStore {
    /// The people who coach, head coach first. Helpers and managers aside.
    func coaches(of teamId: String) -> [StaffMember] {
        staff(of: teamId).filter { ["head_coach", "assistant_coach"].contains($0.role ?? "") }
            .sorted { ($0.role == "head_coach" ? 0 : 1, $0.name) < ($1.role == "head_coach" ? 0 : 1, $1.name) }
    }

    func knownAbsences(practiceId: String) async -> KnownAbsences {
        async let players = plannedStatuses(practiceIds: [practiceId])
        async let coaches = coachAbsences(practiceId: practiceId)
        let known = await players.known
        func who(_ s: PlannedStatus) -> Set<String> { Set(known.filter { $0.value == s }.map(\.key.playerId)) }
        return KnownAbsences(players: who(.out), late: who(.late), early: who(.early), coaches: await coaches)
    }

    func coachAbsences(practiceId: String) async -> Set<String>? {
        struct Row: Decodable { let staffId: String }
        guard let api = try? await api() else { return nil }
        let rows: [Row]? = try? await api.select("planned_staff_absences", ["select": "staff_id", "practice_id": "eq.\(practiceId)"])
        return rows.map { Set($0.map(\.staffId)) }
    }

    func setCoachAbsences(_ selected: Set<String>, was existing: Set<String>, practiceId: String) async throws {
        let api = try await api()
        for id in existing.subtracting(selected) {
            try await api.delete("planned_staff_absences", filter: ["practice_id": "eq.\(practiceId)", "staff_id": "eq.\(id)"])
        }
        let add = selected.subtracting(existing)
        if !add.isEmpty {
            try await api.insertRows("planned_staff_absences", add.map { ["practice_id": practiceId, "staff_id": $0, "noted_by": userId] })
        }
    }

    /// Each player's attendance over the practices this team has finished.
    /// Only practices where the player was marked either way count, so someone
    /// who joined late isn't held to the ones before.
    func attendance(teamId: String) async -> [String: AttendanceRecord] {
        struct Mark: Decodable { let playerId: String; let status: String; let createdAt: String? }
        struct Session: Decodable { let sessionAttendance: [Mark]? }
        guard let api = try? await api(), let sessions: [Session] = try? await api.select("practice_live_sessions", [
            "select": "id,practices!inner(team_id),session_attendance(player_id,status,created_at)",
            "practices.team_id": "eq.\(teamId)", "status": "eq.completed"]) else { return [:] }
        var out: [String: AttendanceRecord] = [:]
        for s in sessions {
            // The latest mark is the one that stands.
            let marks = (s.sessionAttendance ?? []).sorted { ($0.createdAt ?? "") < ($1.createdAt ?? "") }
            for m in Dictionary(marks.map { ($0.playerId, $0) }, uniquingKeysWith: { $1 }).values {
                out[m.playerId, default: AttendanceRecord()].of += 1
                if m.status != "absent" { out[m.playerId]?.came += 1 }
            }
        }
        return out
    }
}

/// Known attendance on a plan: how many are coming, who isn't, and which
/// coaches nobody has given a job to.
struct AttendanceSummary: View {
    @ObservedObject var store: AppStore
    let teamId: String
    let out: KnownAbsences
    /// Coaches with nothing to lead yet; empty hides the line.
    var free: [StaffMember] = []
    /// Stations nobody leads yet.
    var unstaffed = 0
    var onEdit: (() -> Void)?

    private func short(_ p: Player) -> String { [p.firstName, p.lastName?.first.map { "\($0)." }].compactMap { $0 }.joined(separator: " ") }

    var body: some View {
        let players = store.players(of: teamId), coaches = store.coaches(of: teamId)
        let missing = players.filter { out.players.contains($0.id) }
        let away = coaches.filter { out.coaches?.contains($0.id) == true }
        let here = coaches.filter { out.coaches?.contains($0.id) != true }
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                SectionLabel("Who's coming")
                Spacer()
                if let onEdit { Button("Who's out?", action: onEdit).buttonStyle(.ropSmallGhost) }
            }
            line("figure.run", "\(players.count - missing.count) of \(players.count) players", nil, out: missing.map(short),
                 late: players.filter { out.late.contains($0.id) }.map(short), early: players.filter { out.early.contains($0.id) }.map(short))
            line("person.2.fill", "\(here.count) of \(coaches.count) coaches", here.map { $0.name.nilIfBlank ?? "Coach" }, out: away.map { $0.name.nilIfBlank ?? "Coach" })
            if unstaffed > 0 {
                note("person.fill.questionmark", "\(unstaffed) station\(unstaffed == 1 ? " has" : "s have") no one assigned yet", ROP.caution)
            }
            if !free.isEmpty {
                note("hand.raised.fill", "Free to help: " + free.map { $0.name.nilIfBlank ?? "Coach" }.joined(separator: ", "), ROP.field)
            }
        }
    }

    private func line(_ icon: String, _ count: String, _ names: [String]?, out: [String], late: [String] = [], early: [String] = []) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).font(.system(size: 13)).foregroundStyle(ROP.field).frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(count).font(.barlow(16, .semibold)).foregroundStyle(ROP.ink)
                if let names, !names.isEmpty { Text(names.joined(separator: ", ")).font(.barlow(14)).foregroundStyle(ROP.textMuted) }
                if !out.isEmpty { Text("Out: " + out.joined(separator: ", ")).font(.barlow(14, .medium)).foregroundStyle(ROP.danger) }
                if !late.isEmpty { Text("Arriving late: " + late.joined(separator: ", ")).font(.barlow(14, .medium)).foregroundStyle(ROP.caution) }
                if !early.isEmpty { Text("Leaving early: " + early.joined(separator: ", ")).font(.barlow(14, .medium)).foregroundStyle(ROP.caution) }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func note(_ icon: String, _ text: String, _ color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).font(.system(size: 13)).frame(width: 22).accessibilityHidden(true)
            Text(text).font(.barlow(14, .semibold))
        }
        .foregroundStyle(color)
    }
}

/// A roster row's ring: how many practices a player has made, colored when
/// that's well under the rest of the team.
struct AttendanceRing: View {
    let record: AttendanceRecord
    let team: Double

    /// 15 points under the team's average.
    static func isLow(_ r: AttendanceRecord, team: Double) -> Bool { r.of >= 2 && r.rate < team - 0.15 }
    private var color: Color { Self.isLow(record, team: team) ? ROP.caution : ROP.field }

    var body: some View {
        ZStack {
            Circle().stroke(ROP.border, lineWidth: 3.5)
            Circle().trim(from: 0, to: record.rate).stroke(color, style: StrokeStyle(lineWidth: 3.5, lineCap: .round)).rotationEffect(.degrees(-90))
            Text("\(record.came)/\(record.of)").font(.mono(10, .medium)).foregroundStyle(color).minimumScaleFactor(0.7).lineLimit(1).padding(5)
        }
        .frame(width: 38, height: 38)
        .accessibilityElement()
        .accessibilityLabel("At \(record.came) of \(record.of) practices" + (Self.isLow(record, team: team) ? ", below the team average" : ""))
    }
}

/// What to carry where: a plan's equipment by the area that uses it, in the
/// order the plan reaches each one. A station without its own area is in its
/// block's. Equipment with no area comes last.
func gearByArea(_ plan: [PlanActivity]) -> [(area: String?, names: [String])] {
    var order: [String?] = [], names: [String?: [String]] = [:]
    func add(_ area: String?, _ items: [String]) {
        guard !items.isEmpty else { return }
        if names[area] == nil { order.append(area) }
        names[area, default: []] += items
    }
    for a in plan {
        let area = a.sublocations?.name?.nilIfBlank
        add(area, a.equipmentNames)
        for st in a.liveStations { add(st.sublocations?.name?.nilIfBlank ?? area, st.equipmentNames) }
    }
    return (order.filter { $0 != nil } + order.filter { $0 == nil }).map { ($0, orderedUnique(names[$0] ?? [])) }
}
