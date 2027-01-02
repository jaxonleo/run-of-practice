import SwiftUI
import Charts

// Goals & Insights: the website's GoalsScreen for one team. Overview (goal
// editor for the head coach, Target vs. Planned vs. Actual, Next Practice
// Guidance), Trends (weekly planned/actual per goal category) and History
// (completed sessions with the execution scorecard and notes). Same RPCs and
// rules as the website. A feature the team's plan doesn't include is just
// left out or trimmed, with no upgrade copy (App Store anti-steering).

// MARK: - Data

struct GoalsReport: Decodable {
    struct Skill: Decodable {
        let skillCategoryId: String?
        let name: String?
        let targetPct: Double?
        let actualPct: Double?
        let plannedPct: Double?
        let actualMinutes: Double?
        let plannedMinutes: Double?
    }
    struct Untagged: Decodable { let actualPct: Double?; let plannedPct: Double? }
    struct Practices: Decodable { let completedSessionCount: Int?; let usableActualSessionCount: Int? }
    struct Denominators: Decodable { let actualMinutesTotal: Double?; let plannedMinutesTotal: Double? }
    let skills: [Skill]?
    let untagged: Untagged?
    let practices: Practices?
    let denominators: Denominators?
    let windowWeeks: Int?
    let otherTransitionMinutes: Double?
}

struct GoalTrends: Decodable {
    struct Week: Decodable {
        let weekStartLocal: String
        let weekEndLocal: String?
        let plannedPct: Double?
        let actualPct: Double?
        let hasUsableActualTime: Bool?
    }
    struct Category: Decodable, Identifiable {
        let skillCategoryId: String
        let skillCategoryName: String?
        let targetPct: Double?
        let weeks: [Week]
        var id: String { skillCategoryId }
    }
    let categories: [Category]?
    let hasAnyCompletedSessions: Bool?
}

struct SessionHistoryRow: Decodable, Identifiable, Hashable {
    struct Skill: Decodable, Hashable { let name: String? }
    let sessionId: String
    let practiceId: String?
    let endedAt: String?
    let wallMinutes: Double?
    let attendanceCount: Int?
    let topSkills: [Skill]?
    let status: String?
    let excluded: Bool?
    let adjusted: Bool?
    let hasUnviewedNotes: Bool?
    var id: String { sessionId }
}

struct ExecutionScorecard: Decodable {
    struct Activity: Decodable, Identifiable {
        let unitId: String
        let name: String?
        let categoryNames: [String]?
        let plannedSeconds: Double?
        let actualSeconds: Double?
        let loggedButNotCaptured: Bool?
        var id: String { unitId }
    }
    struct Comparison: Decodable, Identifiable {
        let skillCategoryId: String
        let name: String?
        let plannedPct: Double?
        let actualPct: Double?
        var id: String { skillCategoryId }
    }
    let excluded: Bool?
    let activities: [Activity]?
    let categoryComparison: [Comparison]?
    let plannedDurationMinutes: Double?
    let actualWallMinutes: Double?
    let plannedActivityMinutes: Double?
    let loggedActivityMinutes: Double?
    let planCompletionCount: Int?
    let planTotalCount: Int?
    let attendancePresentCount: Int?
    let rosterCount: Int?
    let otherTransitionMinutes: Double?
}

struct PracticeNote: Decodable, Identifiable {
    struct Tag: Decodable { let playerId: String }
    let id: String
    let text: String?
    let createdAt: String?
    let authorLabel: String?
    let authorKind: String?
    let createdBy: String?
    let notePlayerTags: [Tag]?
}

private struct TeamGoalRow: Decodable { let skillCategoryId: String; let targetPct: Double }
private struct TeamGoalSettings: Decodable { let goalsWindowWeeks: Int?; let goalsSavedAt: String? }

enum GoalRules {
    static let trendFlatPct = 2.0
    static let trendMinUsableWeeks = 3
    static let executionGapPts = 5.0
    static let goalProximityPts = 3.0
    static let onPlanToleranceSeconds = 60.0

    static func round1(_ v: Double) -> Double { (v * 10).rounded() / 10 }
    static func fmt(_ v: Double?) -> String {
        guard let v else { return "0" }
        let r = round1(v)
        return r == r.rounded() ? String(Int(r)) : String(r)
    }

    struct Gap: Identifiable {
        let id: String
        let name: String
        let gapPts: Double
        let goalMixMinutes: Int?
        let minutesNeeded: Int?
        let closable: Bool?
    }

    /// calculateGoalGapGuidance, rows below goal only, biggest gap first.
    static func guidance(_ report: GoalsReport, duration: Int?) -> (source: String, gaps: [Gap])? {
        let skills = (report.skills ?? []).filter { $0.targetPct != nil }
        guard !skills.isEmpty else { return nil }
        let actualTotal = report.denominators?.actualMinutesTotal ?? 0
        let plannedTotal = report.denominators?.plannedMinutesTotal ?? 0
        let source = actualTotal > 0 ? "actual" : (plannedTotal > 0 ? "planned" : "goal_only")
        let gaps: [Gap] = skills.compactMap { s in
            let target = s.targetPct ?? 0
            let current = (source == "planned" ? s.plannedPct : s.actualPct) ?? 0
            let gap = round1(target - current)
            guard gap > 0 else { return nil }
            let curMin = source == "actual" ? s.actualMinutes : (source == "planned" ? s.plannedMinutes : nil)
            let histTotal: Double? = source == "actual" ? actualTotal : (source == "planned" ? plannedTotal : nil)
            var needed: Int?, closable: Bool?
            if let d = duration, let histTotal, let curMin {
                needed = max(0, Int((target / 100 * (histTotal + Double(d)) - curMin).rounded()))
                closable = needed! <= d
            }
            return Gap(id: s.skillCategoryId ?? s.name ?? "", name: s.name ?? "Category", gapPts: gap,
                       goalMixMinutes: duration.map { Int((Double($0) * target / 100).rounded()) },
                       minutesNeeded: needed, closable: closable)
        }
        return (source, gaps.sorted { $0.gapPts > $1.gapPts })
    }

    /// summarizeCategoryTrend (constants.js), rule for rule.
    static func trendSummary(_ c: GoalTrends.Category) -> String {
        let usable = c.weeks.filter { $0.hasUsableActualTime == true && $0.actualPct != nil }
        guard usable.count >= trendMinUsableWeeks else { return "Not enough completed practice data to establish a trend." }
        let vals = usable.map { $0.actualPct! }
        var streakDir = 0, streakLen = 1
        for i in 1..<vals.count {
            let d = vals[i] - vals[i - 1]
            let dir = abs(d) < trendFlatPct ? 0 : (d > 0 ? 1 : -1)
            if dir != 0 && dir == streakDir { streakLen += 1 } else { streakDir = dir; streakLen = dir != 0 ? 2 : 1 }
            if streakLen >= 3 { return "Actual time has \(streakDir < 0 ? "declined" : "increased") for three consecutive active weeks." }
        }
        let first = vals.first!, last = vals.last!
        let delta = last - first
        if abs(delta) < trendFlatPct {
            if let target = c.targetPct {
                let planned = usable.compactMap { $0.plannedPct }
                if !planned.isEmpty {
                    let avgPlanned = planned.reduce(0, +) / Double(planned.count)
                    let avgActual = vals.reduce(0, +) / Double(vals.count)
                    if abs(avgPlanned - target) < goalProximityPts && avgPlanned - avgActual >= executionGapPts {
                        return "Planned time is near goal, but actual time is averaging \(Int((avgPlanned - avgActual).rounded())) points lower."
                    }
                }
            }
            return "Actual time is holding steady, without a clear trend toward or away from goal."
        }
        guard let target = c.targetPct else {
            return delta > 0 ? "Actual time has been increasing." : "Actual time has been decreasing."
        }
        return abs(last - target) < abs(first - target)
            ? "Actual time is moving closer to the \(fmt(target))% goal."
            : "Actual time is moving away from the \(fmt(target))% goal."
    }
}

// MARK: - Model

@MainActor
final class GoalsModel: ObservableObject {
    let teamId: String
    @Published var report: GoalsReport?
    @Published var goals: [String: Double] = [:]
    @Published var windowWeeks = 4
    @Published var savedAt: String?
    @Published var locked: Set<String> = []
    @Published var trends: GoalTrends?
    @Published var history: [SessionHistoryRow]?
    @Published var failed = false

    init(teamId: String) { self.teamId = teamId }

    func load(_ store: AppStore) async {
        do {
            let api = try await store.api()
            async let r: GoalsReport = api.rpc("get_team_goal_report", ["p_team_id": teamId])
            async let g: [TeamGoalRow] = api.select("team_goals", ["select": "skill_category_id,target_pct", "team_id": "eq.\(teamId)", "archived_at": "is.null"])
            async let t: [TeamGoalSettings] = api.select("teams", ["select": "goals_window_weeks,goals_saved_at", "id": "eq.\(teamId)"])
            async let e: [String: Entitlement] = api.rpc("get_team_entitlements", ["p_team_id": teamId])
            report = try await r
            goals = Dictionary((try await g).map { ($0.skillCategoryId, $0.targetPct) }, uniquingKeysWith: { $1 })
            if let s = try? await t.first { windowWeeks = s.goalsWindowWeeks ?? 4; savedAt = s.goalsSavedAt }
            locked = Set(((try? await e) ?? [:]).filter { $0.value.state != "full" }.keys)
            failed = false
        } catch {
            if report == nil { failed = true }
        }
        _ = try? await (store.api()).call("log_goal_viewed_event", ["p_team_id": teamId])
    }

    func loadTrends(_ store: AppStore) async {
        guard let api = try? await store.api() else { return }
        trends = try? await api.rpc("get_team_goal_trends", ["p_team_id": teamId, "p_window_weeks": NSNull()])
    }

    func loadHistory(_ store: AppStore) async {
        guard let api = try? await store.api() else { return }
        if let rows: [SessionHistoryRow] = try? await api.rpc("get_team_session_history", ["p_team_id": teamId]) { history = rows }
        else if history == nil { history = [] }
    }

    func saveGoals(_ store: AppStore, _ targets: [String: Int]) async throws {
        let api = try await store.api()
        let rows: [[String: Any]] = targets.filter { $0.value > 0 }.map { ["skill_category_id": $0.key, "target_pct": $0.value] }
        try await api.call("set_team_goals", ["p_team_id": teamId, "p_targets": rows])
        await load(store)
    }

    func saveWindow(_ store: AppStore, _ weeks: Int) async {
        guard let api = try? await store.api() else { return }
        try? await api.patch("teams", filter: ["id": "eq.\(teamId)"], values: ["goals_window_weeks": weeks])
        await load(store)
        if trends != nil { await loadTrends(store) }
    }
}

// MARK: - Screen

struct GoalsView: View {
    @ObservedObject var store: AppStore
    let team: Team
    @StateObject private var model: GoalsModel
    @State private var view: Int

    init(store: AppStore, team: Team, history: Bool = false) {
        _view = State(initialValue: history ? 2 : 0)
        self.store = store
        self.team = team
        _model = StateObject(wrappedValue: GoalsModel(teamId: team.id))
    }

    private var canManage: Bool { store.canManage(teamId: team.id) }
    private var anyUnviewed: Bool { canManage && (model.history ?? []).contains { $0.hasUnviewedNotes == true } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                OfflineBanner(store: store)
                ROPSegmented(items: [(0, "Overview")] + (model.locked.contains("goals.trends") ? [] : [(1, "Trends")])
                                + [(2, anyUnviewed ? "History •" : "History")], selection: $view)
                if model.failed {
                    Card { EmptyState(icon: "wifi.exclamationmark", title: "Couldn't load Goals & Insights", message: "Pull to try again.") }
                } else if model.report == nil {
                    ProgressView().frame(maxWidth: .infinity).padding(40)
                } else {
                    switch view {
                    case 1: trends
                    case 2: history
                    default: overview
                    }
                }
            }
            .padding(16)
            .readableWidth()
        }
        .background(ROP.canvas)
        .task { await model.load(store); await model.loadHistory(store) }
        .refreshable {
            await model.load(store)
            await model.loadHistory(store)
            if view == 1 { await model.loadTrends(store) }
        }
        .onChange(of: view) { _, v in if v == 1, model.trends == nil { Task { await model.loadTrends(store) } } }
    }

    // MARK: Overview

    @ViewBuilder private var overview: some View {
        if canManage { GoalsEditorCard(store: store, team: team, model: model) }
        if let report = model.report {
            GlanceCard(store: store, model: model, report: report, canManage: canManage)
            GuidanceCard(store: store, team: team, report: report, limited: model.locked.contains("goals.next_practice_guidance"))
        }
    }

    // MARK: Trends

    @ViewBuilder private var trends: some View {
        if let t = model.trends {
            let cats = t.categories ?? []
            if cats.isEmpty {
                Card { EmptyState(icon: "target", title: "No goals yet", message: "Set team goals to see development trends.") }
            } else {
                if t.hasAnyCompletedSessions != true {
                    Card { Text("Run a practice live to begin building actual-time trends.").font(.barlow(15)).foregroundStyle(ROP.textMuted) }
                }
                ForEach(cats) { TrendCard(category: $0) }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity).padding(40)
        }
    }

    // MARK: History

    @ViewBuilder private var history: some View {
        if model.locked.contains("history.practice_history") {
            Card { EmptyState(icon: "clock.arrow.circlepath", title: "Practice history isn't available for this team") }
        } else if let rows = model.history {
            if rows.isEmpty {
                Card { EmptyState(icon: "clock.arrow.circlepath", title: "No practice history yet") }
            }
            ForEach(rows) { s in
                NavigationLink { SessionHistoryDetailView(store: store, team: team, model: model, session: s) } label: {
                    HistoryRowView(session: s, showDot: canManage && s.hasUnviewedNotes == true)
                }
                    .buttonStyle(.plain)
            }
        } else {
            ProgressView().frame(maxWidth: .infinity).padding(40)
        }
    }
}

// MARK: - Goals editor

private struct GoalsEditorCard: View {
    @ObservedObject var store: AppStore
    let team: Team
    @ObservedObject var model: GoalsModel
    @State private var values: [String: Int] = [:]
    @State private var dirty = false
    @State private var saving = false
    @State private var error: String?
    @State private var expanded = false

    private var categories: [SkillCategory] {
        let sport = (team.sport ?? "").lowercased()
        return store.data.library.categories.filter { ($0.sport ?? "").lowercased() == sport }
            .sorted { ($0.sortOrder ?? 0) < ($1.sortOrder ?? 0) }
    }
    private var total: Int { values.values.reduce(0, +) }
    private var valid: Bool { total == 100 || total == 0 }

    var body: some View {
        Card {
            Button { withAnimation { expanded.toggle() } } label: {
                HStack {
                    SectionLabel("Team Goals")
                    Spacer()
                    Text(model.goals.isEmpty ? "Not set" : "\(Int(model.goals.values.reduce(0, +)))% set")
                        .font(.barlow(13)).foregroundStyle(ROP.textMuted)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(ROP.textDim)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded || model.goals.isEmpty {
                Text("How the team's practice time should split across skill categories. Totals must add up to 100%.")
                    .font(.barlow(14)).foregroundStyle(ROP.textMuted)
                banner
                ForEach(categories) { c in row(c) }
                if let error { Text(error).font(.barlow(14)).foregroundStyle(ROP.danger) }
                Button(saving ? "Saving…" : "Save goals") { save() }
                    .buttonStyle(.ropPrimary)
                    .disabled(!dirty || !valid || saving)
                if let saved = Timestamp.parse(model.savedAt) {
                    Text("Last saved \(saved.formatted(date: .abbreviated, time: .shortened))").font(.barlow(12)).foregroundStyle(ROP.textDim)
                }
            }
        }
        .onAppear { reset() }
        .onChange(of: model.goals) { _, _ in if !dirty { reset() } }
    }

    private var banner: some View {
        let (text, color): (String, Color) = {
            if total == 100 { return (dirty ? "100% allocated · Ready to save" : "100% allocated · Saved", ROP.field) }
            if total > 100 { return ("\(total)% allocated · \(total - 100)% over", ROP.danger) }
            if total == 0 { return ("0% allocated", ROP.textMuted) }
            return ("\(total)% allocated · \(100 - total)% remaining", ROP.caution)
        }()
        return Text(text).font(.condensed(16, .bold)).foregroundStyle(color)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ROP.surfaceSoft, in: RoundedRectangle(cornerRadius: ROP.radiusMedium))
    }

    private func row(_ c: SkillCategory) -> some View {
        let binding = Binding<Double>(
            get: { Double(values[c.id] ?? 0) },
            set: { values[c.id] = Int($0.rounded()); dirty = true }
        )
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.name).font(.barlow(15, .semibold)).foregroundStyle(ROP.ink)
                    CategoryDrillsLink(store: store, sport: team.sport ?? "", categoryId: c.id, needed: (values[c.id] ?? 0) > 0)
                }
                Spacer()
                Stepper("\(values[c.id] ?? 0)%") { step(c.id, up: true) } onDecrement: { step(c.id, up: false) }
                    .font(.mono(14, .medium)).fixedSize()
                    .accessibilityLabel(c.name)
                    .accessibilityValue("\(values[c.id] ?? 0) percent")
            }
            Slider(value: binding, in: 0...100, step: 1).tint(ROP.field).accessibilityLabel(c.name)
        }
    }

    /// Plus and minus land on fives: from 1, up is 5 and down is 0.
    private func step(_ id: String, up: Bool) {
        let v = values[id] ?? 0
        values[id] = up ? min(100, (v / 5 + 1) * 5) : max(0, (v + 4) / 5 * 5 - 5)
        dirty = true
    }

    private func reset() {
        values = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, Int((model.goals[$0.id] ?? 0).rounded())) })
        dirty = false
    }

    private func save() {
        saving = true; error = nil
        Task {
            do { try await model.saveGoals(store, values); dirty = false; reset() }
            catch { self.error = "Couldn't save goals. \(error.localizedDescription)" }
            saving = false
        }
    }
}

/// How many of the coach's drills work on a skill category, opening them.
/// Stands out when a goal has nothing behind it.
private struct CategoryDrillsLink: View {
    @ObservedObject var store: AppStore
    let sport: String
    let categoryId: String
    var needed = true

    var body: some View {
        let n = store.data.library.drills(inCategory: categoryId).count
        NavigationLink { SkillTagPicker(store: store, sport: sport, category: categoryId) } label: {
            HStack(spacing: 4) {
                if n == 0 && needed { Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)) }
                Text(n == 0 ? (needed ? "No drills yet. Add some" : "No drills yet") : "\(n) drill\(n == 1 ? "" : "s") in your library")
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
            }
            .font(.barlow(13, .semibold)).foregroundStyle(n == 0 ? (needed ? ROP.caution : ROP.textMuted) : ROP.field)
            .frame(minHeight: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Glance

private struct GlanceCard: View {
    @ObservedObject var store: AppStore
    @ObservedObject var model: GoalsModel
    let report: GoalsReport
    let canManage: Bool

    var body: some View {
        let weeks = report.windowWeeks ?? model.windowWeeks
        let skills = report.skills ?? []
        let untagged = report.untagged
        let completed = report.practices?.completedSessionCount ?? 0
        Card {
            HStack {
                SectionLabel("Target vs. Planned vs. Actual")
                Spacer()
                if canManage && !model.locked.contains("goals.window_config") {
                    Menu {
                        ForEach(1...12, id: \.self) { w in
                            Button("Last \(w) week\(w == 1 ? "" : "s")") { Task { await model.saveWindow(store, w) } }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text("Last \(weeks) wk\(weeks == 1 ? "" : "s")")
                            Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                        }
                        .font(.barlow(13, .semibold)).foregroundStyle(ROP.field)
                    }
                } else {
                    Text("Last \(weeks) week\(weeks == 1 ? "" : "s")").font(.barlow(13)).foregroundStyle(ROP.textMuted)
                }
            }
            HStack(spacing: 14) {
                legend(ROP.fieldTintBorder, "Planned")
                legend(ROP.field, "Actual")
                HStack(spacing: 4) { Rectangle().fill(ROP.ink).frame(width: 2, height: 12); Text("Target") }
            }
            .font(.barlow(12)).foregroundStyle(ROP.textDim)
            if skills.isEmpty {
                Text("No goals set and nothing tagged yet this window.").font(.barlow(14)).foregroundStyle(ROP.textDim)
            }
            ForEach(Array(skills.enumerated()), id: \.offset) { _, s in
                SkillBars(name: s.name ?? "Category", target: s.targetPct, planned: s.plannedPct, actual: s.actualPct)
            }
            Divider()
            SkillBars(name: "Untagged", target: nil, planned: untagged?.plannedPct, actual: untagged?.actualPct)
            let other = completed > 0 ? GoalRules.fmt((report.otherTransitionMinutes ?? 0) / Double(completed)) : "0"
            Text("Other / transitions: ~\(other) min/practice between drills").font(.barlow(13)).foregroundStyle(ROP.textDim)
            if (untagged?.plannedPct ?? 0) > 25 || (untagged?.actualPct ?? 0) > 25 {
                Text("A lot of practice time isn't tagged to a skill. Linking drills to the library when you build a practice will make this report more useful.")
                    .font(.barlow(13)).foregroundStyle(ROP.caution)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(ROP.cautionTint, in: RoundedRectangle(cornerRadius: ROP.radiusMedium))
            }
            if (report.denominators?.actualMinutesTotal ?? 0) == 0 && completed == 0 {
                Text("No completed practices in this window yet.").font(.barlow(13)).foregroundStyle(ROP.textDim)
            }
        }
    }

    private func legend(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 4) { RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 10); Text(label) }
    }
}

private struct SkillBars: View {
    let name: String
    let target: Double?
    let planned: Double?
    let actual: Double?

    var body: some View {
        let delta = target.map { GoalRules.round1((actual ?? 0) - $0) }
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(name).font(.barlow(15, .semibold)).foregroundStyle(ROP.ink).lineLimit(1)
                Spacer()
                if let target { Text("target \(GoalRules.fmt(target))%").font(.barlow(12)).foregroundStyle(ROP.textDim) }
                if let delta, abs(delta) >= 3 {
                    Text("\(delta > 0 ? "+" : "")\(GoalRules.fmt(delta)) pts vs target")
                        .font(.barlow(11, .bold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .foregroundStyle(delta < 0 ? ROP.textMuted : ROP.field)
                        .background(delta < 0 ? ROP.surfaceSoft : ROP.fieldTint, in: Capsule())
                }
            }
            bar("Planned", planned, ROP.fieldTintBorder)
            bar("Actual", actual, ROP.field)
        }
        .padding(.bottom, 4)
        .accessibilityElement(children: .combine)
    }

    private func bar(_ label: String, _ pct: Double?, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.barlow(11)).foregroundStyle(ROP.textDim).frame(width: 48, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3).fill(ROP.surfaceSoft)
                    RoundedRectangle(cornerRadius: 3).fill(color).frame(width: geo.size.width * min(1, max(0, (pct ?? 0) / 100)))
                    if let target {
                        Rectangle().fill(ROP.ink).frame(width: 2).offset(x: geo.size.width * min(1, target / 100) - 1)
                    }
                }
            }
            .frame(height: 10)
            Text("\(GoalRules.fmt(pct))%").font(.mono(12)).foregroundStyle(ROP.textMuted).frame(width: 40, alignment: .trailing)
        }
    }
}

// MARK: - Next Practice Guidance

private struct GuidanceCard: View {
    @ObservedObject var store: AppStore
    let team: Team
    let report: GoalsReport
    let limited: Bool
    @State private var showAll = false
    @State private var expanded: Set<String> = []

    /// Next non-cancelled practice's length, else the most recent scheduled length.
    private var duration: Int? {
        let mine = store.data.practices.filter { $0.teamId == team.id && $0.status != "cancelled" }
        let today = Calendar.current.startOfDay(for: .now)
        let next = mine.filter { ($0.date ?? .distantPast) >= today }.sorted { ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture) }.first
        let recent = mine.filter { $0.scheduledDurationMinutes != nil }.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }.first
        return next?.scheduledDurationMinutes ?? recent?.scheduledDurationMinutes
    }

    var body: some View {
        if let g = GoalRules.guidance(report, duration: duration) {
            let below = g.gaps
            let shown = limited ? Array(below.prefix(1)) : (showAll ? below : Array(below.prefix(3)))
            Card {
                SectionLabel("Next Practice Guidance")
                if g.source == "planned" {
                    Text("Based on planned practice time until actual timing is available.").font(.barlow(13)).foregroundStyle(ROP.caution)
                }
                if g.source == "goal_only" {
                    Text("No practice history yet. Showing your goal mix as a starting point.").font(.barlow(13)).foregroundStyle(ROP.textDim)
                }
                if duration == nil {
                    Text("Schedule a practice to see minute recommendations. Percentages only for now.").font(.barlow(13)).foregroundStyle(ROP.textDim)
                }
                if below.isEmpty {
                    Text("Every category is at or above its goal right now.").font(.barlow(15)).foregroundStyle(ROP.textDim)
                }
                ForEach(shown) { gap in gapRow(gap) }
                if !limited && below.count > 3 && !showAll {
                    Button("Show all categories") { showAll = true }.buttonStyle(ROPButtonStyle(kind: .ghost, fullWidth: false))
                }
                if below.contains(where: { $0.closable == false }) && below.count > 1 {
                    Text("The current gaps can't all be closed in one practice. Prioritize the areas that matter most for this team right now.")
                        .font(.barlow(13)).foregroundStyle(ROP.textDim)
                }
            }
        }
    }

    private func gapRow(_ g: GoalRules.Gap) -> some View {
        let open = expanded.contains(g.id)
        return VStack(alignment: .leading, spacing: 4) {
            Button {
                if open { expanded.remove(g.id) } else { expanded.insert(g.id) }
            } label: {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(g.name) is \(GoalRules.fmt(g.gapPts)) point\(g.gapPts == 1 ? "" : "s") below goal.")
                        .font(.barlow(15, .bold)).foregroundStyle(ROP.ink).multilineTextAlignment(.leading)
                    Spacer()
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(ROP.textDim)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            let detail = [
                g.goalMixMinutes.map { "A goal-balanced \(duration ?? 0)-minute practice would include \($0) minute\($0 == 1 ? "" : "s")." },
                g.minutesNeeded.flatMap { n in g.closable == true ? "Add about \(n) minute\(n == 1 ? "" : "s") of \(g.name) to fully close the current rolling gap in one practice." : nil },
                g.closable == false ? "This gap is too large to fully close in one practice. Prioritize it over several sessions instead." : nil,
            ].compactMap { $0 }.joined(separator: " ")
            if !detail.isEmpty { Text(detail).font(.barlow(13)).foregroundStyle(ROP.textMuted) }
            if open {
                let drills = drillsFor(category: g.id)
                if drills.isEmpty {
                    Text("No drills in your library are tagged to \(g.name) yet. Tag a drill with this category from your Library to see it here.")
                        .font(.barlow(13)).foregroundStyle(ROP.textDim)
                }
                ForEach(drills) { d in
                    HStack {
                        Text(d.name).font(.barlow(14)).foregroundStyle(ROP.inkSoft)
                        Spacer()
                        if let m = d.durationMinutes { Text("\(m)m").font(.mono(13)).foregroundStyle(ROP.textMuted) }
                    }
                }
            }
            Divider().padding(.top, 4)
        }
    }

    private func drillsFor(category: String) -> [Drill] {
        let lib = store.data.library
        let tagIds = Set(lib.tags.filter { $0.categoryId == category }.map(\.id))
        return lib.drills.filter { $0.ownerUserId == store.userId && !Set($0.skillTagIds).isDisjoint(with: tagIds) }
            .sorted { $0.name < $1.name }
    }
}

// MARK: - Trends

private struct TrendCard: View {
    let category: GoalTrends.Category
    @State private var showWeeks = false

    private func avg(_ xs: [Double]) -> Double? { xs.isEmpty ? nil : xs.reduce(0, +) / Double(xs.count) }

    var body: some View {
        let planned = avg(category.weeks.compactMap(\.plannedPct))
        let actual = avg(category.weeks.filter { $0.hasUsableActualTime == true }.compactMap(\.actualPct))
        Card {
            HStack(alignment: .firstTextBaseline) {
                Text(category.skillCategoryName ?? "Category").font(.condensed(20, .bold)).foregroundStyle(ROP.ink)
                Spacer()
                if let t = category.targetPct { Text("Goal \(GoalRules.fmt(t))%").font(.barlow(13)).foregroundStyle(ROP.textMuted) }
            }
            HStack(spacing: 18) {
                stat("Avg planned", planned.map { "\(GoalRules.fmt($0))%" } ?? "—")
                stat("Avg actual", actual.map { "\(GoalRules.fmt($0))%" } ?? "—")
                if let a = actual, let t = category.targetPct {
                    let v = GoalRules.round1(a - t)
                    stat("Vs goal", "\(v > 0 ? "+" : "")\(GoalRules.fmt(v)) pts")
                }
            }
            chart
            Text(GoalRules.trendSummary(category)).font(.barlow(14)).foregroundStyle(ROP.inkSoft)
            Button(showWeeks ? "Hide weeks" : "Show weeks") { withAnimation { showWeeks.toggle() } }
                .font(.barlow(14, .semibold)).foregroundStyle(ROP.field)
            if showWeeks {
                ForEach(category.weeks, id: \.weekStartLocal) { w in
                    HStack {
                        Text("Week of \(shortDay(w.weekStartLocal))").font(.barlow(13)).foregroundStyle(ROP.inkSoft)
                        Spacer()
                        Text("P \(w.plannedPct.map { GoalRules.fmt($0) + "%" } ?? "—") · A \(w.hasUsableActualTime == true ? (w.actualPct.map { GoalRules.fmt($0) + "%" } ?? "—") : "—")")
                            .font(.mono(12)).foregroundStyle(ROP.textMuted)
                    }
                }
            }
        }
    }

    private var chart: some View {
        Chart {
            ForEach(category.weeks, id: \.weekStartLocal) { w in
                if let p = w.plannedPct {
                    LineMark(x: .value("Week", shortDay(w.weekStartLocal)), y: .value("Percent", p), series: .value("Series", "Planned"))
                        .foregroundStyle(ROP.fieldTintBorder)
                        .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 4]))
                }
                if w.hasUsableActualTime == true, let a = w.actualPct {
                    LineMark(x: .value("Week", shortDay(w.weekStartLocal)), y: .value("Percent", a), series: .value("Series", "Actual"))
                        .foregroundStyle(ROP.field)
                        .lineStyle(StrokeStyle(lineWidth: 3))
                    PointMark(x: .value("Week", shortDay(w.weekStartLocal)), y: .value("Percent", a))
                        .foregroundStyle(ROP.field)
                }
            }
            if let t = category.targetPct {
                RuleMark(y: .value("Goal", t))
                    .foregroundStyle(ROP.ink.opacity(0.7))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [2, 3]))
            }
        }
        .chartXScale(domain: category.weeks.map { shortDay($0.weekStartLocal) })
        .chartYScale(domain: 0...max(100.0, (category.targetPct ?? 0)))
        .chartYAxis { AxisMarks(values: [0, 25, 50, 75, 100]) { v in AxisGridLine(); AxisValueLabel { Text("\(v.as(Int.self) ?? 0)%") } } }
        .frame(height: 150)
        .accessibilityLabel("Weekly planned and actual percent for \(category.skillCategoryName ?? "this category")")
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            SectionLabel(label)
            Text(value).font(.condensed(19, .bold)).foregroundStyle(ROP.ink)
        }
    }

    private func shortDay(_ ymd: String) -> String {
        let p = ymd.split(separator: "-")
        guard p.count == 3, let m = Int(p[1]), let d = Int(p[2]) else { return ymd }
        return "\(m)/\(d)"
    }
}

// MARK: - History

private struct HistoryRowView: View {
    let session: SessionHistoryRow
    let showDot: Bool

    var body: some View {
        let s = session
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if showDot { Circle().fill(ROP.danger).frame(width: 8, height: 8).accessibilityLabel("Has a note you haven't reviewed") }
                    Text(Timestamp.parse(s.endedAt).map { $0.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) } ?? "In progress")
                        .font(.condensed(19, .bold)).foregroundStyle(ROP.ink)
                }
                Text("\(GoalRules.fmt(s.wallMinutes))min · \(s.attendanceCount ?? 0) attended").font(.barlow(13)).foregroundStyle(ROP.textDim)
                let skills = (s.topSkills ?? []).compactMap(\.name).prefix(3)
                if !skills.isEmpty {
                    HStack(spacing: 4) { ForEach(Array(skills), id: \.self) { goalBadge($0, ROP.textMuted, ROP.surfaceSoft) } }
                }
                if s.status == "abandoned" || s.excluded == true || s.adjusted == true {
                    HStack(spacing: 4) {
                        if s.status == "abandoned" { goalBadge("Abandoned", ROP.caution, ROP.cautionTint) }
                        if s.excluded == true { goalBadge("Excluded", ROP.textMuted, ROP.surfaceSoft) }
                        if s.adjusted == true { goalBadge("Adjusted", ROP.field, ROP.fieldTint) }
                    }
                }
            }
            Spacer()
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(ROP.textDim)
        }
        .padding(12)
        .background(ROP.surface, in: RoundedRectangle(cornerRadius: ROP.radiusLarge))
        .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).stroke(ROP.border, lineWidth: 1))
        .opacity(s.excluded == true || s.status == "abandoned" ? 0.6 : 1)
        .contentShape(Rectangle())
    }
}

private func goalBadge(_ text: String, _ fg: Color, _ bg: Color) -> some View {
    Text(text).font(.barlow(11, .bold)).foregroundStyle(fg)
        .padding(.horizontal, 7).padding(.vertical, 2)
        .background(bg, in: Capsule())
}

struct SessionHistoryDetailView: View {
    @ObservedObject var store: AppStore
    let team: Team
    @ObservedObject var model: GoalsModel
    let session: SessionHistoryRow
    @State private var scorecard: ExecutionScorecard?
    @State private var notes: [PracticeNote] = []
    @State private var excluded: Bool
    @State private var busy = false

    init(store: AppStore, team: Team, model: GoalsModel, session: SessionHistoryRow) {
        self.store = store; self.team = team; self.model = model; self.session = session
        _excluded = State(initialValue: session.excluded == true)
    }

    private var canManage: Bool { store.canManage(teamId: team.id) }
    private var scorecardLocked: Bool { model.locked.contains("goals.execution_scorecard") }
    private var practice: Practice? { store.data.practices.first { $0.id == session.practiceId } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Card {
                    Text(Timestamp.parse(session.endedAt).map { $0.formatted(date: .complete, time: .shortened) } ?? "In progress")
                        .font(.condensed(22, .black)).foregroundStyle(ROP.ink)
                    if let p = practice { Text(PracticeFormat.title(p)).font(.barlow(15)).foregroundStyle(ROP.textMuted) }
                    Text("\(GoalRules.fmt(session.wallMinutes)) min · \(session.attendanceCount ?? 0) attended").font(.barlow(14)).foregroundStyle(ROP.textDim)
                    if canManage {
                        Toggle(isOn: Binding(get: { excluded }, set: { setExcluded($0) })) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Exclude from Goals & Insights").font(.barlow(15, .semibold)).foregroundStyle(ROP.ink)
                                Text("Use for a practice that doesn't represent normal training.").font(.barlow(12)).foregroundStyle(ROP.textDim)
                            }
                        }
                        .tint(ROP.field)
                        .disabled(busy)
                    }
                }
                if !scorecardLocked {
                    if let scorecard { ScorecardCard(scorecard: scorecard) }
                    else { ProgressView().frame(maxWidth: .infinity).padding(20) }
                }
                SectionLabel("Notes").padding(.top, 4)
                if notes.isEmpty {
                    Card { Text("No notes from this practice.").font(.barlow(15)).foregroundStyle(ROP.textDim) }
                }
                ForEach(notes) { n in
                    Card {
                        Text(n.text ?? "").font(.barlow(15)).foregroundStyle(ROP.ink)
                        let tagged = (n.notePlayerTags ?? []).compactMap { t in store.players(of: team.id).first { $0.id == t.playerId } }
                            .map { p in [p.firstName, p.lastName.flatMap { $0.first.map { "\($0)." } }].compactMap { $0 }.joined(separator: " ") }
                        if !tagged.isEmpty { Text(tagged.joined(separator: ", ")).font(.barlow(13, .semibold)).foregroundStyle(ROP.fieldAccent) }
                        HStack(spacing: 4) {
                            Text(NoteAuthor.name(kind: n.authorKind, label: n.authorLabel, by: n.createdBy, staff: store.staff(of: team.id)))
                            if let d = Timestamp.parse(n.createdAt) { Text("· " + d.formatted(date: .omitted, time: .shortened)) }
                        }
                        .font(.barlow(12)).foregroundStyle(ROP.textDim)
                    }
                }
            }
            .padding(16)
            .readableWidth()
        }
        .background(ROP.canvas)
        .navigationTitle("Practice")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        guard let api = try? await store.api() else { return }
        if !scorecardLocked {
            scorecard = try? await api.rpc("get_session_execution_scorecard", ["p_session_id": session.sessionId])
        }
        if let pid = session.practiceId {
            notes = (try? await api.select("notes", ["select": "id,text,created_at,created_by,author_kind,author_label,note_player_tags(player_id)",
                                                       "practice_id": "eq.\(pid)", "archived_at": "is.null", "order": "created_at"])) ?? []
            if canManage && session.hasUnviewedNotes == true {
                try? await api.patch("notes", filter: ["practice_id": "eq.\(pid)", "viewed_at": "is.null", "archived_at": "is.null"],
                                     values: ["viewed_at": ISO8601DateFormatter().string(from: .now)])
                await model.loadHistory(store)
            }
        }
    }

    private func setExcluded(_ on: Bool) {
        busy = true
        excluded = on
        Task {
            do {
                try await store.api().call("set_session_exclusion", ["p_session_id": session.sessionId, "p_excluded": on])
                await model.load(store)
                await model.loadHistory(store)
                if !scorecardLocked, let api = try? await store.api() {
                    scorecard = try? await api.rpc("get_session_execution_scorecard", ["p_session_id": session.sessionId])
                }
            } catch { excluded = !on }
            busy = false
        }
    }
}

private struct ScorecardCard: View {
    let scorecard: ExecutionScorecard

    private enum Group: String, CaseIterable {
        case extended = "Extended", shortened = "Shortened", onPlan = "On Plan", skipped = "Skipped / Not Logged", manual = "Logged but Not Originally Captured"
    }

    private func group(_ a: ExecutionScorecard.Activity) -> Group {
        guard let actual = a.actualSeconds else { return .skipped }
        if a.loggedButNotCaptured == true { return .manual }
        let diff = actual - (a.plannedSeconds ?? 0)
        if abs(diff) <= GoalRules.onPlanToleranceSeconds { return .onPlan }
        return diff > 0 ? .extended : .shortened
    }

    var body: some View {
        let s = scorecard
        let acts = s.activities ?? []
        Card {
            SectionLabel("Practice Execution")
            if s.excluded == true {
                Text("This session is excluded from rolling Goals & Insights, but the scorecard below still reflects what actually happened.")
                    .font(.barlow(13)).foregroundStyle(ROP.textDim)
            }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 10) {
                tile("Planned duration", s.plannedDurationMinutes.map { "\(GoalRules.fmt($0))m" } ?? "Not set")
                tile("Actual duration", "\(GoalRules.fmt(s.actualWallMinutes))m")
                tile("Planned activity", "\(GoalRules.fmt(s.plannedActivityMinutes))m")
                tile("Logged activity", "\(GoalRules.fmt(s.loggedActivityMinutes))m")
                tile("Plan completion", "\(s.planCompletionCount ?? 0) of \(s.planTotalCount ?? 0) logged")
                tile("Attendance", "\(s.attendancePresentCount ?? 0) of \(s.rosterCount ?? 0)")
            }
            if let planned = s.plannedActivityMinutes, planned > 0 {
                Text("\(Int(((s.loggedActivityMinutes ?? 0) / planned * 100).rounded()))% of planned activity minutes captured · ~\(GoalRules.fmt(s.otherTransitionMinutes))m other/transition time")
                    .font(.barlow(13)).foregroundStyle(ROP.textDim)
            }
            if acts.allSatisfy({ $0.actualSeconds == nil }) {
                Text("No actual activity timing was captured for this practice.").font(.barlow(13)).foregroundStyle(ROP.textDim)
            } else {
                ForEach(Group.allCases, id: \.self) { g in
                    let items = acts.filter { group($0) == g }
                    if !items.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            SectionLabel("\(g.rawValue) (\(items.count))", color: ROP.fieldAccent)
                            ForEach(items) { a in
                                HStack(alignment: .firstTextBaseline) {
                                    Text(a.name ?? "Activity").font(.barlow(14)).foregroundStyle(ROP.ink)
                                    if let c = a.categoryNames, !c.isEmpty { Text("· " + c.joined(separator: ", ")).font(.barlow(12)).foregroundStyle(ROP.textDim) }
                                    Spacer()
                                    Text(timing(a)).font(.mono(12)).foregroundStyle(ROP.textMuted)
                                }
                            }
                        }
                        .padding(.top, 4)
                    }
                }
            }
            if let comp = s.categoryComparison, !comp.isEmpty {
                Divider()
                SectionLabel("Planned vs. Actual, This Practice")
                ForEach(comp.prefix(3)) { c in
                    Text("\(c.name ?? "Category"): planned \(GoalRules.fmt(c.plannedPct))%, actual \(GoalRules.fmt(c.actualPct))%")
                        .font(.barlow(13)).foregroundStyle(ROP.inkSoft)
                }
            }
        }
    }

    private func timing(_ a: ExecutionScorecard.Activity) -> String {
        let p = GoalRules.fmt((a.plannedSeconds ?? 0) / 60)
        guard let act = a.actualSeconds else { return "\(p)m planned · not logged" }
        return "\(p)m · \(GoalRules.fmt(act / 60))m actual"
    }

    private func tile(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            SectionLabel(label)
            Text(value).font(.condensed(18, .bold)).foregroundStyle(ROP.ink)
        }
    }
}
