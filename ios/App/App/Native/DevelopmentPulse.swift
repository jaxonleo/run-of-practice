import SwiftUI

// Development Pulse: the website's Home insight card (DevelopmentPulseCard
// + resolveDevelopmentPulseState in constants.js), ported rule for rule so a
// coach sees the same verdict on both. One team at a time: the next
// practice's team when I head-coach it, else my first head-coach team.

enum PulseRules {
    static let minCompletedSessions = 2
    static let materialGapPts = 3.0
    static let balancedTolerancePts = 3.0
    static let materialImprovementPts = 2.0
    static let maxUntaggedPct = 25.0
    static let minActionMinutes = 3.0
    static let goalProximityPts = 3.0
    static let trendFlatPct = 2.0
}

/// get_team_goal_report, the fields the pulse reads.
struct PulseReport: Decodable {
    struct Skill: Decodable {
        let skillCategoryId: String?
        let name: String?
        let targetPct: Double?
        let actualPct: Double?
        let actualMinutes: Double?
    }
    struct Practices: Decodable { let usableActualSessionCount: Int? }
    struct Denominators: Decodable {
        let actualMinutesTotal: Double?
        let plannedMinutesTotal: Double?
    }
    struct Untagged: Decodable { let actualPct: Double? }
    let skills: [Skill]?
    let practices: Practices?
    let denominators: Denominators?
    let untagged: Untagged?
}

/// The next practice's saved activities, only what category minutes need.
struct PulseActivity: Decodable {
    struct Scrimmage: Decodable { let skillTagIds: [String]? }
    struct Block: Decodable {
        struct Station: Decodable { let libraryActivityId: String?; let archivedAt: String? }
        let stationDurationSeconds: Int?
        let stations: [Station]?
    }
    let type: String
    let durationMinutes: Int?
    let libraryActivityId: String?
    let scrimmageConfig: Scrimmage?
    let stationBlocks: Block?

    static let select = "type,duration_minutes,library_activity_id,scrimmage_config,"
        + "station_blocks(station_duration_seconds,stations(library_activity_id,archived_at))"

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(String.self, forKey: .type)
        durationMinutes = try c.decodeIfPresent(Int.self, forKey: .durationMinutes)
        libraryActivityId = try c.decodeIfPresent(String.self, forKey: .libraryActivityId)
        scrimmageConfig = try? c.decodeIfPresent(Scrimmage.self, forKey: .scrimmageConfig)
        stationBlocks = try? c.decodeIfPresent(Block.self, forKey: .stationBlocks)
    }
    enum CodingKeys: String, CodingKey { case type, durationMinutes, libraryActivityId, scrimmageConfig, stationBlocks }
}

struct PulseCategory {
    let id: String
    let name: String
    let targetPct: Double
    let currentPct: Double
    let currentMinutes: Double
}

/// resolveDevelopmentPulseState's result: facts, not copy.
struct PulseResult {
    enum State { case noCategories, goalsNotConfigured, insufficientHistory, dataQuality, missingFromNextPlan, planImprovesGap, meaningfulGap, aligned }
    var state: State
    var teamName: String
    var remaining = 0
    var hasPlannedFallback = false
    var nextPracticePlanned = false
    var practiceId: String?
    var untaggedPct = 0.0
    var categoryId: String?
    var categoryName: String?
    var currentPct: Double?
    var targetPct: Double?
    var projectedPct: Double?
    var gapPct: Double?
    var goalMixMinutes: Int?
    var suggestedMinutes: Int?
    var closable: Bool?
    var practiceDurationMinutes: Int?
    var goalMix: [(name: String, pct: Double)] = []
    var varianceCategory: PulseCategory?
}

enum PulseEngine {
    /// categoryMinutesForPracticeActivities.
    static func categoryMinutes(_ acts: [PulseActivity], drills: [String: Drill], tags: [String: SkillTag]) -> (byCategory: [String: Double], total: Double) {
        var by: [String: Double] = [:]
        var total = 0.0
        func credit(_ libraryId: String?, _ minutes: Double) {
            guard let libraryId, minutes > 0, let drill = drills[libraryId], !drill.skillTagIds.isEmpty else { return }
            let per = minutes / Double(drill.skillTagIds.count)
            for t in drill.skillTagIds { if let cat = tags[t]?.categoryId { by[cat, default: 0] += per } }
        }
        for a in acts {
            if a.type == "break" || a.type == "checklist" { continue }
            if a.type == "station_block" {
                let secs = a.stationBlocks?.stationDurationSeconds ?? 0
                let dur = Double(secs == 0 ? 10 : Int((Double(secs) / 60).rounded()))
                for st in (a.stationBlocks?.stations ?? []) where st.archivedAt == nil {
                    total += dur
                    credit(st.libraryActivityId, dur)
                }
                continue
            }
            let dur = Double(a.durationMinutes ?? 0)
            total += dur
            if a.type == "scrimmage" {
                let ids = a.scrimmageConfig?.skillTagIds ?? []
                if !ids.isEmpty {
                    for t in ids { if let cat = tags[t]?.categoryId { by[cat, default: 0] += dur / Double(ids.count) } }
                }
                continue
            }
            credit(a.libraryActivityId, dur)
        }
        return (by, total)
    }

    /// calculateProjectedGoalImpact for one category: (current, projected, verdict).
    static func impact(_ c: PulseCategory, historicalTotal: Double, draft: (byCategory: [String: Double], total: Double)) -> (current: Double, projected: Double, result: String) {
        let projectedTotal = historicalTotal + draft.total
        let current = historicalTotal > 0 ? c.currentMinutes / historicalTotal * 100 : 0
        let projected = projectedTotal > 0 ? (c.currentMinutes + (draft.byCategory[c.id] ?? 0)) / projectedTotal * 100 : 0
        let result: String
        if abs(projected - c.targetPct) < PulseRules.goalProximityPts { result = "At goal" }
        else if abs(projected - current) < PulseRules.trendFlatPct { result = "No change" }
        else if abs(projected - c.targetPct) < abs(current - c.targetPct) { result = "Closer to goal" }
        else { result = "Farther from goal" }
        return ((current * 10).rounded() / 10, (projected * 10).rounded() / 10, result)
    }

    static func resolve(team: Team, report: PulseReport, nextPractice: Practice?, nextActivities: [PulseActivity],
                        hasCategories: Bool, allDrillsTagged: Bool, drills: [String: Drill], tags: [String: SkillTag]) -> PulseResult {
        var r = PulseResult(state: .aligned, teamName: team.name)
        guard hasCategories else { r.state = .noCategories; return r }
        let configured = (report.skills ?? []).filter { $0.targetPct != nil && $0.skillCategoryId != nil }
        guard !configured.isEmpty else { r.state = .goalsNotConfigured; return r }
        r.goalMix = configured.map { ($0.name ?? "", $0.targetPct ?? 0) }

        let usable = report.practices?.usableActualSessionCount ?? 0
        if usable < PulseRules.minCompletedSessions {
            r.state = .insufficientHistory
            r.remaining = PulseRules.minCompletedSessions - usable
            r.hasPlannedFallback = (report.denominators?.plannedMinutesTotal ?? 0) > 0
            r.nextPracticePlanned = nextPractice != nil && !nextActivities.isEmpty
            r.practiceId = nextPractice?.id
            return r
        }
        let untagged = report.untagged?.actualPct ?? 0
        if untagged >= PulseRules.maxUntaggedPct && !allDrillsTagged {
            r.state = .dataQuality
            r.untaggedPct = untagged
            return r
        }

        let historical = report.denominators?.actualMinutesTotal ?? 0
        let cats = configured.map {
            PulseCategory(id: $0.skillCategoryId!, name: $0.name ?? "", targetPct: $0.targetPct ?? 0,
                          currentPct: $0.actualPct ?? 0, currentMinutes: $0.actualMinutes ?? 0)
        }
        let draft = nextPractice != nil && !nextActivities.isEmpty ? categoryMinutes(nextActivities, drills: drills, tags: tags) : nil
        let draftHasMinutes = (draft?.total ?? 0) > 0
        let duration = nextPractice?.scheduledDurationMinutes

        // calculateGoalGapGuidance.
        struct Gap { let cat: PulseCategory; let gap: Double; let mix: Int?; let needed: Int?; let closable: Bool? }
        let gaps: [Gap] = cats.map { c in
            let gap = ((c.targetPct - c.currentPct) * 10).rounded() / 10
            let mix = duration.map { Int((Double($0) * c.targetPct / 100).rounded()) }
            var needed: Int?, closable: Bool?
            if gap > 0, let duration {
                let raw = c.targetPct / 100 * (historical + Double(duration)) - c.currentMinutes
                needed = max(0, Int(raw.rounded()))
                closable = needed! <= duration
            }
            return Gap(cat: c, gap: gap, mix: mix, needed: needed, closable: closable)
        }
        let below = gaps.enumerated().filter { $0.element.gap > 0 && $0.element.gap >= PulseRules.materialGapPts }
            .sorted { $0.element.gap != $1.element.gap ? $0.element.gap > $1.element.gap : $0.offset < $1.offset }.map(\.element)
        let aligned = cats.allSatisfy { abs($0.currentPct - $0.targetPct) < PulseRules.balancedTolerancePts }

        var movingAway: (cat: PulseCategory, current: Double, projected: Double)?
        if aligned, draftHasMinutes, let draft {
            for c in cats {
                let i = impact(c, historicalTotal: historical, draft: draft)
                if i.result == "Farther from goal" && abs(i.projected - i.current) >= PulseRules.materialImprovementPts {
                    movingAway = (c, i.current, i.projected); break
                }
            }
        }
        if (aligned && movingAway == nil) || (below.isEmpty && movingAway == nil) {
            r.state = .aligned
            r.varianceCategory = cats.max { abs($0.currentPct - $0.targetPct) < abs($1.currentPct - $1.targetPct) }
            return r
        }

        let top = below.first
        r.categoryId = top?.cat.id ?? movingAway?.cat.id
        r.categoryName = top?.cat.name ?? movingAway?.cat.name
        r.currentPct = top?.cat.currentPct
        r.targetPct = top?.cat.targetPct
        r.gapPct = top?.gap
        r.goalMixMinutes = top?.mix
        r.suggestedMinutes = top?.needed
        r.closable = top?.closable
        r.practiceId = nextPractice?.id
        r.practiceDurationMinutes = duration
        let topPlanned = draft.map { $0.byCategory[r.categoryId ?? ""] ?? 0 } ?? 0

        if let top, nextPractice != nil, draftHasMinutes, topPlanned == 0 { _ = top; r.state = .missingFromNextPlan; return r }
        if let top, nextPractice != nil, draftHasMinutes, let draft {
            let i = impact(top.cat, historicalTotal: historical, draft: draft)
            if i.result == "Closer to goal" && abs(i.projected - i.current) >= PulseRules.materialImprovementPts {
                r.state = .planImprovesGap
                r.projectedPct = i.projected
                return r
            }
        }
        if let m = movingAway, top == nil {
            r.categoryId = m.cat.id; r.categoryName = m.cat.name
            r.currentPct = m.cat.currentPct; r.targetPct = m.cat.targetPct; r.projectedPct = m.projected
        }
        r.state = .meaningfulGap
        return r
    }
}

/// The card's copy, per presentState in DevelopmentPulseCard.jsx.
struct PulseCopy {
    enum Action { case planPractice(String), goals }
    let headline: String
    let body: String?
    let note: String?
    let actionLabel: String?
    let action: Action?
    let positive: Bool
    let lowEmphasis: Bool

    init(_ r: PulseResult, canManage: Bool) {
        func pts(_ v: Double?) -> String { "\(Int(abs(v ?? 0).rounded()))" }
        func pct(_ v: Double?) -> String { "\(Int((v ?? 0).rounded()))%" }
        var positive = false, low = false, note: String? = nil
        var label: String?, action: Action?
        let headline: String, body: String?
        func planAction(_ fallback: String) {
            if let id = r.practiceId {
                if let m = r.suggestedMinutes, Double(m) >= PulseRules.minActionMinutes, r.closable != false {
                    label = "Plan \(m) minutes"
                } else { label = fallback }
                action = .planPractice(id)
            }
        }
        switch r.state {
        case .noCategories:
            headline = "Goals & Insights isn't available for this sport yet"; body = nil; low = true
        case .goalsNotConfigured:
            headline = "Give every practice a purpose"
            body = "Set development targets and compare them with what you plan and run."
            label = canManage ? "Set team goals" : "View Goals & Insights"; action = .goals
        case .insufficientHistory:
            headline = "Your development goals are ready"
            body = r.remaining == 1 ? "Run 1 more practice live to unlock development trends and recommendations."
                                    : "Run \(r.remaining) practices live to unlock development trends and recommendations."
            if r.hasPlannedFallback { note = "Based on planned practice time until actual timing is available." }
            if r.hasPlannedFallback, r.nextPracticePlanned, let id = r.practiceId { label = "Review the plan"; action = .planPractice(id) }
            else { label = canManage ? "Review team goals" : "View Goals & Insights"; action = .goals }
        case .dataQuality:
            headline = "Some practice time is hiding your trends"
            body = "\(pct(r.untaggedPct)) of recent activity time is untagged. Add skill tags to your drills in the Library to improve goal guidance."
            label = canManage ? "Review untagged time" : "View untagged time"; action = .goals
        case .missingFromNextPlan:
            headline = "Your largest gap is not in the plan yet"
            if r.closable == false { body = "This gap will take more than one practice to close." }
            else { body = "\(r.categoryName ?? "") is \(pts(r.gapPct)) points below goal, but the next practice currently includes no \(r.categoryName ?? "") activities." }
            planAction("Adjust the plan")
        case .planImprovesGap:
            headline = "Your next practice moves the needle"
            body = "The current plan is projected to move \(r.categoryName ?? "") from \(pct(r.currentPct)) to \(pct(r.projectedPct)) against a \(pct(r.targetPct)) goal."
            if let id = r.practiceId { label = "Review the plan"; action = .planPractice(id) }
        case .meaningfulGap:
            headline = "\(r.categoryName ?? "A skill") needs more attention"
            if r.closable == false { body = "This gap will take more than one practice to close." }
            else {
                var b = "Recent actual time is \(pct(r.currentPct)) against a \(pct(r.targetPct)) goal."
                if let d = r.practiceDurationMinutes, let m = r.goalMixMinutes { b += " A goal-balanced \(d)-minute practice would include about \(m) minutes." }
                body = b
            }
            planAction("Plan the next practice")
            if action == nil { label = canManage ? "View recommended focus" : "View Goals & Insights"; action = .goals }
        case .aligned:
            headline = "Your practice balance is on track"
            body = "Every skill category is within a few points of \(r.teamName)'s current goals."
            positive = true
            label = "View Goals & Insights"; action = .goals
        }
        self.headline = headline; self.body = body; self.note = note
        self.actionLabel = label; self.action = action; self.positive = positive; self.lowEmphasis = low
    }
}

struct DevelopmentPulseCard: View {
    let team: Team
    let result: PulseResult?
    let canManage: Bool
    let isLiveNow: Bool
    var onPlan: (String) -> Void
    var onGoals: () -> Void
    @AppStorage("devPulseCollapsed") private var collapsed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("Development Pulse")
            HStack(spacing: 0) {
                Rectangle().fill(Color(hexString: team.colorPrimary) ?? ROP.field).frame(width: 4)
                VStack(alignment: .leading, spacing: 8) {
                    Button { withAnimation(.snappy) { collapsed.toggle() } } label: {
                        HStack {
                            Text(team.name).font(.barlow(13, .semibold)).foregroundStyle(ROP.ink).lineLimit(1)
                            Spacer()
                            Image(systemName: collapsed ? "chevron.down" : "chevron.up").font(.footnote.weight(.semibold)).foregroundStyle(ROP.textDim)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(collapsed ? "Expand Development Pulse" : "Collapse Development Pulse")
                    if !collapsed {
                        if let result { content(result) } else { ProgressView().frame(maxWidth: .infinity, minHeight: 60) }
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
            }
            .background(ROP.surface, in: RoundedRectangle(cornerRadius: ROP.radiusLarge))
            .clipShape(RoundedRectangle(cornerRadius: ROP.radiusLarge))
            .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).stroke(ROP.border, lineWidth: 1))
        }
    }

    @ViewBuilder private func content(_ r: PulseResult) -> some View {
        let copy = PulseCopy(r, canManage: canManage)
        Text(copy.headline).font(.condensed(19, .black)).foregroundStyle(copy.lowEmphasis ? ROP.textDim : ROP.ink)
        if let b = copy.body { Text(b).font(.barlow(14)).foregroundStyle(ROP.textMuted) }
        if let n = copy.note { Text(n).font(.barlow(12)).foregroundStyle(ROP.caution) }
        graphic(r)
        if isLiveNow { Text("Insights will update after the practice is completed.").font(.barlow(12)).foregroundStyle(ROP.textDim) }
        if let label = copy.actionLabel, let action = copy.action {
            Button(label) {
                switch action {
                case .planPractice(let id): onPlan(id)
                case .goals: onGoals()
                }
            }
            .buttonStyle(ROPButtonStyle(kind: .primary, size: .small)).padding(.top, 4)
        }
    }

    @ViewBuilder private func graphic(_ r: PulseResult) -> some View {
        let color = Color(hexString: team.colorPrimary) ?? ROP.field
        switch r.state {
        case .insufficientHistory:
            GoalMixStrip(mix: r.goalMix)
        case .dataQuality:
            CompletenessBar(untaggedPct: r.untaggedPct)
        case .missingFromNextPlan, .meaningfulGap, .planImprovesGap:
            if let t = r.targetPct {
                BulletBar(current: r.currentPct ?? 0, projected: r.state == .planImprovesGap ? r.projectedPct : nil, target: t, color: color)
            }
        case .aligned:
            if let v = r.varianceCategory { BulletBar(current: v.currentPct, projected: nil, target: v.targetPct, color: color) }
        default:
            EmptyView()
        }
    }
}

private struct BulletBar: View {
    let current: Double
    let projected: Double?
    let target: Double
    let color: Color

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { g in
                let w = g.size.width
                let x = { (p: Double) in CGFloat(max(0, min(100, p)) / 100) * w }
                ZStack(alignment: .leading) {
                    Capsule().fill(ROP.surfaceSoft).frame(height: 14)
                    if let projected, abs(projected - current) >= 0.5 {
                        Capsule().fill(color.opacity(0.35)).frame(width: x(max(projected, current)), height: 14)
                    }
                    Capsule().fill(color).frame(width: x(current), height: 14)
                    Rectangle().fill(ROP.ink).frame(width: 2.5, height: 22).offset(x: x(target) - 1.25)
                }
                .frame(height: 22)
            }
            .frame(height: 22)
            HStack {
                Text("Actual \(Int(current.rounded()))%")
                Spacer()
                if let projected, abs(projected - current) >= 0.5 { Text("Projected \(Int(projected.rounded()))%"); Spacer() }
                Text("Goal \(Int(target.rounded()))%").foregroundStyle(ROP.ink)
            }
            .font(.mono(10)).foregroundStyle(ROP.textDim)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Actual \(Int(current.rounded())) percent, goal \(Int(target.rounded())) percent")
    }
}

private struct GoalMixStrip: View {
    let mix: [(name: String, pct: Double)]
    var body: some View {
        let total = max(1, mix.reduce(0) { $0 + $1.pct })
        GeometryReader { g in
            HStack(spacing: 1) {
                ForEach(Array(mix.enumerated()), id: \.offset) { i, m in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(i % 2 == 0 ? ROP.fieldTintBorder : ROP.surfaceSoft)
                        .frame(width: max(0, g.size.width * m.pct / total - 1))
                }
            }
        }
        .frame(height: 16)
        .accessibilityLabel("Team goal mix: " + mix.map { "\($0.name) \(Int($0.pct))%" }.joined(separator: ", "))
    }
}

private struct CompletenessBar: View {
    let untaggedPct: Double
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { g in
                HStack(spacing: 0) {
                    Rectangle().fill(ROP.field)
                    Rectangle().fill(ROP.caution).frame(width: g.size.width * untaggedPct / 100)
                }
                .clipShape(RoundedRectangle(cornerRadius: 2))
            }
            .frame(height: 16)
            Text("\(Int((100 - untaggedPct).rounded()))% tagged · \(Int(untaggedPct.rounded()))% untagged").font(.barlow(11)).foregroundStyle(ROP.textDim)
        }
    }
}
