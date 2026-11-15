import SwiftUI

// Benchmark scoring for reporting: a faithful port of the parts of
// src/benchmarks.js the player profile uses (officialResult, personalBest,
// classifyAgainstPersonalBest, matchedImprovement, formatMeasurement) and
// BenchmarkReport.jsx's fmtResult / fmtChange / PlayerBenchmarks. Official
// numbers are computed from the canonical attempts the
// get_player_benchmark_report RPC returns, never re-derived another way.

struct BMProtocol {
    var metricType: String
    var direction: String?
    var resultRule: String?
    var scoredAttempts: Int?
    var opportunitiesPerSet: Int?
    var rubricLevels: [BenchmarkPayload.Level]
    var scoreMin: Double?
    var scoreIncrement: Double?
    var displayUnit: String?
}

struct BMAttempt {
    var slot: Int
    var valid: Bool
    var value: Double?
    var successes: Int?
    var opportunities: Int?
    var levelId: String?
}

struct BMOfficial: Equatable {
    var metricType: String
    var value: Double? = nil
    var successes: Int? = nil
    var opportunities: Int? = nil
    var proportion: Double? = nil
    var levelId: String? = nil
    var levelOrder: Int? = nil
    var levelLabel: String? = nil

    /// officialScalar: what ordering and better-than compare.
    var scalar: Double {
        switch metricType {
        case "success_rate": return proportion ?? 0
        case "score_rubric": return Double(levelOrder ?? 0)
        default: return value ?? 0
        }
    }
}

enum BMResult {
    case official(BMOfficial)
    case partial(filled: Int, required: Int)
    case none
    case invalid(String)

    var official: BMOfficial? { if case .official(let o) = self { return o }; return nil }
}

enum BMScoring {
    static let metaDecimals: [String: Int] = ["time": 2, "count": 0, "distance": 1, "speed": 1, "success_rate": 1, "score_numeric": 1, "score_rubric": 0]

    static func isRatioMetric(_ t: String) -> Bool { ["time", "count", "distance", "speed"].contains(t) }

    static func incrementDecimals(_ inc: Double?) -> Int {
        guard let inc, inc.isFinite, inc > 0 else { return 1 }
        let s = jsString(inc)
        guard let dot = s.firstIndex(of: ".") else { return 0 }
        return min(3, s.distance(from: dot, to: s.endIndex) - 1)
    }

    static func displayDecimals(_ p: BMProtocol) -> Int {
        if p.metricType == "score_numeric" { return incrementDecimals(p.scoreIncrement) }
        return metaDecimals[p.metricType] ?? 2
    }

    static func changeDecimals(_ p: BMProtocol) -> Int {
        switch p.metricType {
        case "success_rate": return 1
        case "count": return p.resultRule == "average" ? 2 : 0
        case "score_numeric": return incrementDecimals(p.scoreIncrement)
        default: return metaDecimals[p.metricType] ?? 2
        }
    }

    /// Round half away from zero, then normalise -0 to 0.
    static func roundTo(_ v: Double, _ dp: Int) -> Double {
        guard v.isFinite else { return v }
        let f = pow(10, Double(dp))
        let r = (v < 0 ? -1 : 1) * (abs(v) * f).rounded() / f
        return r == 0 ? 0 : r
    }

    /// JavaScript's Number -> String for the values these screens show.
    static func jsString(_ v: Double) -> String {
        if v == v.rounded(), abs(v) < 1e15 { return String(Int(v)) }
        var s = String(format: "%.10f", v)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    static func isBetter(_ a: Double, _ b: Double, _ dir: String?) -> Bool {
        dir == "higher" ? a > b : dir == "lower" ? a < b : false
    }

    static func changeVerb(_ t: String, _ dir: String?, _ signed: Double) -> String {
        if signed == 0 { return "unchanged" }
        let better = signed > 0
        if t == "time" {
            if dir == "lower" { return better ? "faster" : "slower" }
            if dir == "higher" { return better ? "longer" : "shorter" }
        }
        return better ? "higher" : "lower"
    }

    static func officialResult(_ p: BMProtocol, _ attempts: [BMAttempt]) -> BMResult {
        let n = max(1, p.scoredAttempts ?? 0)
        var bySlot: [Int: BMAttempt] = [:]
        for a in attempts where a.valid && a.slot >= 0 && a.slot < n { bySlot[a.slot] = a }
        let valid = bySlot.keys.sorted().map { bySlot[$0]! }

        if p.metricType == "success_rate" {
            let opp = p.opportunitiesPerSet ?? 0
            if opp <= 0 { return .invalid("opportunities_per_set_required") }
            for a in valid {
                guard let s = a.successes, let o = a.opportunities else { return .invalid("non_integer_success_rate") }
                if o != opp { return .invalid("opportunity_count_mismatch") }
                if s < 0 || s > o { return .invalid("successes_out_of_range") }
            }
            if valid.isEmpty { return .none }
            if valid.count < n { return .partial(filled: valid.count, required: n) }
            let s = valid.reduce(0) { $0 + ($1.successes ?? 0) }, o = valid.reduce(0) { $0 + ($1.opportunities ?? 0) }
            return .official(BMOfficial(metricType: "success_rate", successes: s, opportunities: o, proportion: Double(s) / Double(o)))
        }

        if p.metricType == "score_rubric" {
            guard let a = valid.first else { return .none }
            guard let lvl = p.rubricLevels.first(where: { $0.id == a.levelId }) else { return .invalid("unknown_rubric_level") }
            return .official(BMOfficial(metricType: "score_rubric", levelId: lvl.id, levelOrder: lvl.order, levelLabel: lvl.label))
        }

        for a in valid {
            guard let v = a.value, v.isFinite else { return .invalid("non_finite_value") }
            if v < 0 && !(p.metricType == "score_numeric" && (p.scoreMin ?? 0) < 0) { return .invalid("negative_value") }
            if p.metricType == "count" && v != v.rounded() { return .invalid("non_integer_count") }
        }
        if valid.isEmpty { return .none }
        if valid.count < n { return .partial(filled: valid.count, required: n) }
        let vals = valid.compactMap(\.value)
        let value: Double
        switch p.resultRule {
        case "single": value = vals[0]
        case "best": value = (p.direction == "lower" ? vals.min() : vals.max())!
        case "average": value = vals.reduce(0, +) / Double(vals.count)
        case "total": value = vals.reduce(0, +)
        default: return .invalid("unsupported_result_rule")
        }
        return .official(BMOfficial(metricType: p.metricType, value: value))
    }

    static func personalBest(_ p: BMProtocol, _ officials: [BMOfficial]) -> BMOfficial? {
        guard p.direction != "track", var best = officials.first else { return nil }
        for r in officials.dropFirst() where isBetter(r.scalar, best.scalar, p.direction) { best = r }
        return best
    }

    enum PBStatus { case none, first, matched, new, below }

    static func classifyAgainstPersonalBest(_ p: BMProtocol, prior: [BMOfficial], latest: BMOfficial?) -> PBStatus {
        guard p.direction != "track", let latest else { return .none }
        guard let best = personalBest(p, prior) else { return .first }
        let dp = displayDecimals(p)
        let a = roundTo(latest.scalar, dp), b = roundTo(best.scalar, dp)
        if a == b { return .matched }
        return isBetter(a, b, p.direction) ? .new : .below
    }

    /// matchedImprovement for one subject, reduced to what fmtChange shows.
    static func change(_ p: BMProtocol, from prev: BMOfficial, to curr: BMOfficial) -> String {
        let dir = p.direction
        if p.metricType == "score_rubric" {
            let a = prev.levelOrder ?? 0, b = curr.levelOrder ?? 0
            return "\(b > a ? 1 : 0) up · \(b == a ? 1 : 0) same · \(b < a ? 1 : 0) down"
        }
        let pm = p.metricType == "success_rate" ? (prev.proportion ?? 0) : (prev.value ?? 0)
        let cm = p.metricType == "success_rate" ? (curr.proportion ?? 0) : (curr.value ?? 0)
        var signed = dir == "lower" ? pm - cm : cm - pm
        var relative: Double?
        if p.metricType == "success_rate" {
            signed = 100 * (cm - pm) * (dir == "lower" ? -1 : 1)
        } else if isRatioMetric(p.metricType) && dir != "track" && pm > 0 {
            relative = 100 * signed / pm
        }
        let verb = changeVerb(p.metricType, dir, signed)
        let s = roundTo(displayMagnitude(p, signed), 2)
        let rel = relative.map { " (\(jsString(roundTo(abs($0), 1)))%)" } ?? ""
        return (s > 0 ? "+" : "") + jsString(s) + " " + verb + rel
    }

    static func displayMagnitude(_ p: BMProtocol, _ v: Double) -> Double {
        guard v.isFinite else { return v }
        let u = p.displayUnit ?? ""
        if p.metricType == "distance" && u == "centimeters" { return v * 100 }
        if p.metricType == "speed" { return u == "km/h" ? v * 3.6 : v / 0.44704 }
        return v
    }

    static func formatMeasurement(_ p: BMProtocol, _ v: Double) -> String {
        guard v.isFinite else { return "" }
        let u = p.displayUnit ?? ""
        let dp = displayDecimals(p)
        if p.metricType == "time" && u == "minutes:seconds" {
            let a = abs(v), m = floor(a / 60)
            let s = jsString(roundTo(a - m * 60, dp))
            return (v < 0 ? "-" : "") + "\(Int(m)):" + (s.count < 2 ? "0" + s : s)
        }
        if p.metricType == "distance" && u == "feet/inches" {
            let totalIn = abs(v) / 0.0254
            let ft = floor(totalIn / 12), inches = totalIn - ft * 12
            return (v < 0 ? "-" : "") + "\(Int(ft))' \(jsString(roundTo(inches, 1)))\""
        }
        let n = roundTo(displayMagnitude(p, v), dp)
        return jsString(n) + (u.isEmpty ? "" : " \(u)")
    }

    /// A measured_local_date ("yyyy-MM-dd") as a calendar day.
    static func day(_ ymd: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: ymd)
    }

    static func fmtResult(_ p: BMProtocol, _ r: BMOfficial) -> String {
        switch r.metricType {
        case "success_rate":
            return "\(r.successes ?? 0)/\(r.opportunities ?? 0) (\(jsString(roundTo((r.proportion ?? 0) * 100, 1)))%)"
        case "score_rubric":
            return p.rubricLevels.first { $0.id == r.levelId }?.label ?? "level \(r.levelOrder ?? 0)"
        default: return formatMeasurement(p, r.value ?? 0)
        }
    }
}

// MARK: - Player report

struct PlayerBenchmarkReport: Decodable {
    struct Attempt: Decodable {
        let slotIndex: Int?
        let valid: Bool?
        let valueNumeric: Double?
        let successes: Int?
        let opportunities: Int?
        let rubricLevelId: String?
    }
    struct Observation: Decodable {
        let state: String?
        let status: String?
        let underCorrection: Bool?
        let excludedFromComparisons: Bool?
        let measuredLocalDate: String?
        let protocolVersionId: String?
        let attempts: [Attempt]?
    }
    struct Version: Decodable {
        let id: String
        let metricType: String
        let direction: String?
        let resultRule: String?
        let scoredAttempts: Int?
        let opportunitiesPerSet: Int?
        let rubricLevels: [BenchmarkPayload.Level]?
        let scoreMin: Double?
        let scoreIncrement: Double?
        let displayUnit: String?

        var proto: BMProtocol {
            BMProtocol(metricType: metricType, direction: direction, resultRule: resultRule, scoredAttempts: scoredAttempts,
                       opportunitiesPerSet: opportunitiesPerSet, rubricLevels: rubricLevels ?? [], scoreMin: scoreMin,
                       scoreIncrement: scoreIncrement, displayUnit: displayUnit)
        }
    }
    struct Bench: Decodable { let id: String; let title: String }
    struct Entry: Decodable {
        let benchmark: Bench
        let versions: [Version]?
        let observations: [Observation]?
    }
    let benchmarks: [Entry]?

    /// One card per benchmark and protocol version the player has results under.
    struct Card: Identifiable {
        let id: String
        let title: String
        let latestText: String?
        let latestDate: String?
        let changeText: String
        let badge: String?
        let bestText: String?
        let count: Int
    }

    var cards: [Card] {
        var out: [Card] = []
        for b in benchmarks ?? [] {
            let obs = b.observations ?? []
            guard !obs.isEmpty else { continue }
            var order: [String] = []
            var byVersion: [String: [Observation]] = [:]
            for o in obs {
                let vid = o.protocolVersionId ?? ""
                if byVersion[vid] == nil { order.append(vid) }
                byVersion[vid, default: []].append(o)
            }
            for vid in order {
                guard let v = (b.versions ?? []).first(where: { $0.id == vid }) ?? b.versions?.first else { continue }
                let p = v.proto
                let officials: [(date: String?, result: BMOfficial)] = byVersion[vid]!.filter {
                    $0.state == "finalized" && $0.underCorrection != true && $0.excludedFromComparisons != true && $0.status == "complete"
                }.compactMap { o in
                    let attempts = (o.attempts ?? []).map {
                        BMAttempt(slot: $0.slotIndex ?? 0, valid: $0.valid != false, value: $0.valueNumeric,
                                  successes: $0.successes, opportunities: $0.opportunities, levelId: $0.rubricLevelId)
                    }
                    return BMScoring.officialResult(p, attempts).official.map { (o.measuredLocalDate, $0) }
                }
                let results = officials.map(\.result)
                let latest = officials.last
                var change = ""
                var badge: String?
                var best: String?
                if let latest {
                    if officials.count == 1 { change = "First measurement" }
                    else {
                        change = "vs previous: " + BMScoring.change(p, from: results[results.count - 2], to: latest.result)
                        change += "  ·  since first: " + BMScoring.change(p, from: results[0], to: latest.result)
                    }
                    switch BMScoring.classifyAgainstPersonalBest(p, prior: Array(results.dropLast()), latest: latest.result) {
                    case .new: badge = "New personal best"
                    case .matched: badge = "Matched personal best"
                    case .first: badge = "First measurement"
                    case .below: best = BMScoring.personalBest(p, results).map { "PB " + BMScoring.fmtResult(p, $0) }
                    case .none: break
                    }
                }
                out.append(Card(id: b.benchmark.id + vid, title: b.benchmark.title,
                                latestText: latest.map { BMScoring.fmtResult(p, $0.result) }, latestDate: latest?.date,
                                changeText: change, badge: badge, bestText: best, count: officials.count))
            }
        }
        return out
    }
}

struct PlayerBenchmarksSection: View {
    let cards: [PlayerBenchmarkReport.Card]

    var body: some View {
        if cards.isEmpty {
            Card(padding: 14) {
                Text("No benchmark results for this player yet.").font(.barlow(14)).foregroundStyle(ROP.textDim)
            }
        } else {
            ForEach(cards) { c in
                Card(padding: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(c.title).font(.condensed(18, .bold)).foregroundStyle(ROP.ink)
                        if let latest = c.latestText {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(latest).font(.mono(17, .medium)).foregroundStyle(ROP.field)
                                if let d = c.latestDate, let date = BMScoring.day(d) {
                                    Text("· " + date.formatted(.dateTime.month(.abbreviated).day().year())).font(.barlow(13)).foregroundStyle(ROP.textDim)
                                }
                            }
                            if !c.changeText.isEmpty && c.changeText != c.badge {
                                Text(c.changeText).font(.barlow(13)).foregroundStyle(ROP.textMuted)
                            }
                            if let badge = c.badge {
                                Text(badge).font(.barlow(12, .bold)).foregroundStyle(ROP.field)
                                    .padding(.horizontal, 8).padding(.vertical, 2).background(ROP.fieldTint, in: Capsule())
                            } else if let best = c.bestText {
                                Text(best).font(.barlow(13)).foregroundStyle(ROP.textDim)
                            }
                            Text("\(c.count) finalized result\(c.count == 1 ? "" : "s")").font(.barlow(12)).foregroundStyle(ROP.textDim)
                        } else {
                            Text("Pending. No complete finalized result yet.").font(.barlow(13)).foregroundStyle(ROP.textDim)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}
