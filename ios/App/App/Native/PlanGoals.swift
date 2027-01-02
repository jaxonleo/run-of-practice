import SwiftUI

// How a plan measures up to the team's goals, while it's being made. Each
// goal is a share of practice time; here it's turned into minutes of this
// practice, filled in as tagged drills go into the plan.

@MainActor
final class PlanGoalsModel: ObservableObject {
    struct Goal: Identifiable {
        let id: String
        let name: String
        /// Share of practice time the coach set.
        let target: Double
        /// Where the team has been, when it has practiced enough to say.
        let soFar: Double?
    }
    /// Furthest behind first, so the order doesn't jump as drills go in.
    @Published private(set) var goals: [Goal] = []
    private var loaded: String?
    /// Skills of drills in the plan that aren't the coach's own (public, or
    /// another coach's), so they count toward goals too.
    @Published private(set) var borrowed: [String: [String]] = [:]

    func remember(_ d: Drill) { borrowed[d.id] = d.skillTagIds }

    func learn(_ plan: [BuilderActivity], _ store: AppStore) async {
        let own = Set(store.data.library.drills.map(\.id))
        let ids = Set(plan.compactMap(\.libraryId) + plan.flatMap { $0.stations.compactMap(\.libraryId) }).subtracting(own).subtracting(borrowed.keys)
        guard !goals.isEmpty, !ids.isEmpty, let api = try? await store.api() else { return }
        struct Row: Decodable { let activityLibraryId: String; let skillTagId: String }
        guard let rows: [Row] = try? await api.select("drill_tags", ["select": "activity_library_id,skill_tag_id", "activity_library_id": "in.(\(ids.joined(separator: ",")))"]) else { return }
        var found = Dictionary(uniqueKeysWithValues: ids.map { ($0, [String]()) })
        for r in rows { found[r.activityLibraryId, default: []].append(r.skillTagId) }
        borrowed.merge(found) { a, _ in a }
    }

    func load(_ store: AppStore, teamId: String) async {
        guard !teamId.isEmpty, loaded != teamId else { return }
        loaded = teamId; goals = []
        guard let api = try? await store.api() else { loaded = nil; return }
        async let r: GoalsReport = api.rpc("get_team_goal_report", ["p_team_id": teamId])
        async let e: [String: Entitlement] = api.rpc("get_team_entitlements", ["p_team_id": teamId])
        guard let allowed = try? await e, let report = try? await r else { loaded = nil; return }
        guard loaded == teamId, allowed["goals.builder_projection"]?.state == "full" else { return }
        let actual = (report.denominators?.actualMinutesTotal ?? 0) > 0
        goals = (report.skills ?? []).compactMap { s in
            guard let id = s.skillCategoryId, let t = s.targetPct, t > 0 else { return nil }
            return Goal(id: id, name: s.name ?? "Skill", target: t, soFar: actual ? s.actualPct ?? 0 : nil)
        }
        .sorted { ($0.target - ($0.soFar ?? 0), $1.name) > ($1.target - ($1.soFar ?? 0), $0.name) }
    }
}

/// A plan's minutes by skill category (categoryMinutesForPracticeActivities).
struct PlanMix {
    var byCategory: [String: Double] = [:]
    var total = 0.0
    var untagged: Double { max(0, total - byCategory.values.reduce(0, +)) }

    init(_ plan: [BuilderActivity], _ lib: LibraryData, borrowed: [String: [String]] = [:]) {
        let drills = borrowed.merging(lib.drills.map { ($0.id, $0.skillTagIds) }) { _, own in own }
        let category = Dictionary(lib.tags.map { ($0.id, $0.categoryId) }, uniquingKeysWith: { a, _ in a })
        func credit(_ tags: [String], _ minutes: Int) {
            total += Double(minutes)
            for t in tags { if let c = category[t] ?? nil { byCategory[c, default: 0] += Double(minutes) / Double(tags.count) } }
        }
        for a in plan where a.type != "break" && a.type != "checklist" {
            if a.isBlock {
                for st in a.stations { credit(st.libraryId.flatMap { drills[$0] } ?? [], a.stationMinutes) }
            } else if a.type == "scrimmage" {
                let config = a.scrimmageConfigJSON.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
                credit(config?["skillTagIds"] as? [String] ?? [], a.minutes)
            } else {
                credit(a.libraryId.flatMap { drills[$0] } ?? [], a.minutes)
            }
        }
    }
}

/// The team's goals on the green panel. A goal opens the drills for it.
struct GoalStrip: View {
    let goals: [PlanGoalsModel.Goal]
    let mix: PlanMix
    /// The practice's length, or the plan's own when none is set.
    let length: Int
    var selected: String?
    let onPick: (String) -> Void
    @State private var showing = false

    static func aim(_ g: PlanGoalsModel.Goal, _ length: Int) -> Int { Int((g.target / 100 * Double(length)).rounded()) }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button { showing = true } label: {
                    Label("Goals", systemImage: "target").font(.condensed(15, .bold)).foregroundStyle(.white)
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityHint("How this plan compares to the team's goals")
                ForEach(goals) { chip($0) }
            }
            .padding(.horizontal, 16)
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showing) { GoalCheckSheet(goals: goals, mix: mix, length: length) { id in showing = false; onPick(id) } }
    }

    private func chip(_ g: PlanGoalsModel.Goal) -> some View {
        let planned = Int((mix.byCategory[g.id] ?? 0).rounded()), aim = Self.aim(g, length)
        let met = aim > 0 && planned >= aim, on = selected == g.id
        return Button { onPick(g.id) } label: {
            HStack(spacing: 7) {
                ZStack {
                    Circle().stroke((on ? ROP.buttonFill : .white).opacity(0.3), lineWidth: 3)
                    Circle().trim(from: 0, to: aim > 0 ? min(1, Double(planned) / Double(aim)) : 0)
                        .stroke(on ? ROP.buttonFill : .white, style: StrokeStyle(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90))
                    if met { Image(systemName: "checkmark").font(.system(size: 8, weight: .black)) }
                }
                .frame(width: 18, height: 18)
                Text(g.name).font(.barlow(14, .semibold))
                Text("\(planned)/\(aim)m").font(.mono(12)).opacity(0.85)
            }
            .foregroundStyle(on ? ROP.buttonFill : .white)
            .padding(.horizontal, 11).frame(minHeight: 34)
            .background(on ? .white : .white.opacity(0.14), in: Capsule())
            .frame(minHeight: 44).contentShape(Rectangle())
            .animation(.snappy, value: planned)
        }
        .accessibilityLabel("\(g.name), \(planned) of \(aim) minutes planned")
        .accessibilityHint("Shows drills for it")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct GoalCheckSheet: View {
    let goals: [PlanGoalsModel.Goal]
    let mix: PlanMix
    let length: Int
    let onPick: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ROPSection {
                    ForEach(goals) { g in
                        let planned = Int((mix.byCategory[g.id] ?? 0).rounded()), aim = GoalStrip.aim(g, length)
                        Button { onPick(g.id) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(g.name).font(.condensed(18, .bold)).foregroundStyle(ROP.ink)
                                    Spacer()
                                    Text("\(planned) of \(aim) min").font(.mono(14, .medium)).foregroundStyle(planned >= aim ? ROP.field : ROP.textMuted)
                                }
                                ProgressView(value: aim > 0 ? min(1, Double(planned) / Double(aim)) : 0).tint(ROP.field)
                                Text("Goal \(GoalRules.fmt(g.target))% of practice time" + (g.soFar.map { " · team is at \(GoalRules.fmt($0))%" } ?? ""))
                                    .font(.barlow(14)).foregroundStyle(ROP.textMuted)
                                if planned < aim { Text("Find \(g.name.lowercased()) drills").font(.barlow(14, .semibold)).foregroundStyle(ROP.field) }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } footer: {
                    Text("Minutes come from each drill\u{2019}s skill tags." + (mix.untagged >= 1 ? " \(Int(mix.untagged.rounded())) min of this plan has no tags, so it doesn\u{2019}t count toward a goal." : ""))
                }
            }
            .ropForm()
            .ropInlineTitle("This plan and your goals")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}
