import SwiftUI

// Recording a benchmark from the live screen: the native BenchmarkLivePanel +
// BenchmarkRecorder. Same server calls as the website, so a coach on the web
// and one on the phone recording the same station land on one assessment
// (the occurrence key comes from live_session_detail), and the server does
// all the authorizing and the official math. What's computed here is only
// the labelled provisional result, as on the web.
//
// Capture never needs Take Control: any signed-in coach on the team can
// record. Finalize shows only when the server says this coach can.

// MARK: - Payload (get_benchmark_assessment)

struct BenchmarkPayload: Decodable {
    struct Assessment: Decodable {
        let id: String
        let state: String
        let underCorrection: Bool?
    }
    struct Bench: Decodable {
        let title: String?
        let subjectMode: String?
    }
    struct Level: Decodable, Hashable, Identifiable {
        let id: String
        let order: Int?
        let label: String
        enum CodingKeys: String, CodingKey { case id, order, label }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.lenientString(.id) ?? UUID().uuidString
            order = try? c.decodeIfPresent(Int.self, forKey: .order)
            label = try c.lenientString(.label) ?? "Level"
        }
    }
    struct Version: Decodable {
        let metricType: String
        let direction: String?
        let resultRule: String?
        let scoredAttempts: Int?
        let opportunitiesPerSet: Int?
        let rubricLevels: [Level]?
        let scoreMin: Double?
        let scoreMax: Double?
        let scoreIncrement: Double?
        let displayUnit: String?
        let instructions: String?
    }
    struct Attempt: Decodable, Equatable {
        let slotIndex: Int
        let valueNumeric: Double?
        let successes: Int?
        let opportunities: Int?
        let rubricLevelId: String?
        let valid: Bool?
        let rowVersion: Int?
        enum CodingKeys: String, CodingKey { case slotIndex, valueNumeric, successes, opportunities, rubricLevelId, valid, rowVersion }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            slotIndex = try c.decode(Int.self, forKey: .slotIndex)
            valueNumeric = try? c.decodeIfPresent(Double.self, forKey: .valueNumeric)
            successes = try? c.decodeIfPresent(Int.self, forKey: .successes)
            opportunities = try? c.decodeIfPresent(Int.self, forKey: .opportunities)
            rubricLevelId = try c.lenientString(.rubricLevelId)
            valid = try? c.decodeIfPresent(Bool.self, forKey: .valid)
            rowVersion = try? c.decodeIfPresent(Int.self, forKey: .rowVersion)
        }
    }
    struct Participant: Decodable, Identifiable {
        let participantId: String
        let playerId: String?
        let isTeamSubject: Bool?
        let name: String?
        let jersey: String?
        let status: String?
        let reservedLabel: String?
        let reservedExpiresAt: String?
        let reservedByMe: Bool?
        let attempts: [Attempt]
        var id: String { participantId }
        enum CodingKeys: String, CodingKey {
            case participantId, playerId, isTeamSubject, name, jersey, status, reservedLabel, reservedExpiresAt, reservedByMe, attempts
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            participantId = try c.decode(String.self, forKey: .participantId)
            playerId = try? c.decodeIfPresent(String.self, forKey: .playerId)
            isTeamSubject = try? c.decodeIfPresent(Bool.self, forKey: .isTeamSubject)
            name = try c.lenientString(.name)
            jersey = try c.lenientString(.jersey)
            status = try? c.decodeIfPresent(String.self, forKey: .status)
            reservedLabel = try? c.decodeIfPresent(String.self, forKey: .reservedLabel)
            reservedExpiresAt = try? c.decodeIfPresent(String.self, forKey: .reservedExpiresAt)
            reservedByMe = try? c.decodeIfPresent(Bool.self, forKey: .reservedByMe)
            attempts = (try? c.decodeIfPresent([Attempt].self, forKey: .attempts)) ?? []
        }
        var display: String {
            let n = name ?? "Player"
            guard let j = jersey, !j.isEmpty else { return n }
            return "\(n)  #\(j)"
        }
        func attempt(_ slot: Int) -> Attempt? { attempts.first { $0.slotIndex == slot } }
        /// Someone else holding this player right now ("Being recorded by").
        var heldBy: String? {
            guard let label = reservedLabel, reservedByMe != true,
                  let exp = Timestamp.parse(reservedExpiresAt), exp > Date() else { return nil }
            return label
        }
    }
    let assessment: Assessment?
    let benchmark: Bench?
    let version: Version?
    let canFinalize: Bool?
    let canManage: Bool?
    let participants: [Participant]?
    let error: String?
}

private extension KeyedDecodingContainer {
    /// A string, or a number written as one (jerseys, rubric level ids).
    func lenientString(_ key: Key) throws -> String? {
        if let s = try? decodeIfPresent(String.self, forKey: key) { return s }
        if let i = try? decodeIfPresent(Int.self, forKey: key) { return String(i) }
        if let d = try? decodeIfPresent(Double.self, forKey: key) { return String(d) }
        return nil
    }
}

// MARK: - Units and the provisional result (benchmarks.js)

enum BenchmarkMath {
    static func decimals(_ v: BenchmarkPayload.Version) -> Int {
        switch v.metricType {
        case "time": return 2
        case "count", "score_rubric": return 0
        case "score_numeric":
            guard let inc = v.scoreIncrement, inc > 0 else { return 1 }
            let s = String(inc)
            guard let dot = s.firstIndex(of: ".") else { return 0 }
            let frac = s[s.index(after: dot)...]
            return frac == "0" ? 0 : min(3, frac.count)
        default: return 1
        }
    }

    static func roundTo(_ x: Double, _ dp: Int) -> Double {
        let f = pow(10, Double(dp))
        let r = (x < 0 ? -1 : 1) * (abs(x) * f).rounded() / f
        return r == 0 ? 0 : r
    }

    static func number(_ x: Double, _ dp: Int) -> String {
        let f = NumberFormatter()
        f.minimumFractionDigits = 0
        f.maximumFractionDigits = dp
        f.usesGroupingSeparator = false
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: NSNumber(value: roundTo(x, dp))) ?? String(x)
    }

    /// Typed text in the display unit -> the canonical number stored.
    static func parse(_ v: BenchmarkPayload.Version, _ raw: String) -> Double? {
        let raw = raw.trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty else { return nil }
        let unit = v.displayUnit ?? ""
        switch v.metricType {
        case "time":
            if raw.contains(":") {
                let p = raw.split(separator: ":", omittingEmptySubsequences: false)
                return (Double(p[0]) ?? 0) * 60 + (Double(p.count > 1 ? p[1] : "0") ?? 0)
            }
            return Double(raw)
        case "distance":
            if unit == "feet/inches" {
                let parts = raw.replacingOccurrences(of: "'", with: " ").replacingOccurrences(of: "\"", with: " ")
                    .split(separator: " ").map { Double($0) ?? 0 }
                guard !parts.isEmpty else { return nil }
                return (parts[0] * 12 + (parts.count > 1 ? parts[1] : 0)) * 0.0254
            }
            if unit == "centimeters" { return Double(raw).map { $0 / 100 } }
            return Double(raw)
        case "speed":
            guard let n = Double(raw) else { return nil }
            return unit == "km/h" ? n / 3.6 : n * 0.44704
        default:
            return Double(raw)
        }
    }

    /// Canonical -> the text an attempt field shows (no unit label).
    static func editText(_ v: BenchmarkPayload.Version, _ x: Double) -> String {
        let unit = v.displayUnit ?? ""
        let dp = decimals(v)
        switch (v.metricType, unit) {
        case ("distance", "feet/inches"):
            let total = x / 0.0254
            let ft = floor(total / 12)
            return "\(Int(ft))' \(number(total - ft * 12, 1))\""
        case ("distance", "centimeters"): return number(x * 100, dp)
        case ("speed", _): return number(unit == "km/h" ? x * 3.6 : x / 0.44704, dp)
        case ("time", "minutes:seconds"):
            let m = floor(x / 60)
            let s = number(x - m * 60, dp)
            return "\(Int(m)):" + (s.count < 2 || s.firstIndex(of: ".") == s.index(after: s.startIndex) ? "0" + s : s)
        default: return number(x, dp)
        }
    }

    /// formatMeasurement: canonical -> display, with the unit.
    static func format(_ v: BenchmarkPayload.Version, _ x: Double) -> String {
        let unit = v.displayUnit ?? ""
        if unit == "minutes:seconds" || unit == "feet/inches" { return editText(v, x) }
        return editText(v, x) + (unit.isEmpty ? "" : " \(unit)")
    }

    static func placeholder(_ v: BenchmarkPayload.Version) -> String {
        switch v.metricType {
        case "success_rate": return "made"
        case "time": return v.displayUnit == "minutes:seconds" ? "m:ss" : "0.00"
        case "distance": return v.displayUnit == "feet/inches" ? "ft in" : "0.0"
        case "count": return "0"
        default: return "0.0"   // the unit shows beside the field
        }
    }

    static func keyboard(_ v: BenchmarkPayload.Version) -> UIKeyboardType {
        switch v.metricType {
        case "count", "success_rate": return .numberPad
        case "time" where v.displayUnit == "minutes:seconds": return .numbersAndPunctuation
        case "distance" where v.displayUnit == "feet/inches": return .numbersAndPunctuation
        default: return .decimalPad
        }
    }

    /// officialResult, reduced to the text the recorder shows.
    static func provisional(_ v: BenchmarkPayload.Version, _ p: BenchmarkPayload.Participant) -> String {
        let n = max(1, v.scoredAttempts ?? 1)
        let valid = p.attempts.filter { $0.valid != false && $0.slotIndex >= 0 && $0.slotIndex < n }
            .sorted { $0.slotIndex < $1.slotIndex }
        if v.metricType == "score_rubric" {
            guard let a = valid.first else { return "Not started" }
            return v.rubricLevels?.first { $0.id == a.rubricLevelId }?.label ?? "Check entry"
        }
        if valid.isEmpty { return "Not started" }
        if valid.count < n { return "\(valid.count) of \(n)" }
        if v.metricType == "success_rate" {
            let s = valid.reduce(0) { $0 + ($1.successes ?? 0) }
            let o = valid.reduce(0) { $0 + ($1.opportunities ?? 0) }
            guard o > 0 else { return "Check entry" }
            return "\(s) / \(o)  (\(number(Double(s) / Double(o) * 100, 1))%)"
        }
        let vals = valid.compactMap(\.valueNumeric)
        guard vals.count == valid.count else { return "Check entry" }
        let value: Double
        switch v.resultRule ?? "single" {
        case "best": value = (v.direction == "lower" ? vals.min() : vals.max()) ?? 0
        case "average": value = vals.reduce(0, +) / Double(vals.count)
        case "total": value = vals.reduce(0, +)
        default: value = vals[0]
        }
        return format(v, value)
    }

    static func statusLabel(_ s: String?) -> String {
        switch s {
        case "partial": return "Partial"
        case "complete": return "Complete"
        case "skipped": return "Skipped"
        case "unable": return "Unable"
        default: return "Waiting"
        }
    }
}

// MARK: - Model

@MainActor
final class BenchmarkRecorderModel: ObservableObject {
    let target: BenchmarkTarget
    let teamId: String
    let practiceId: String?
    let practiceActivityId: String?
    let sessionId: String?
    /// Standalone (Measure Again): the assessment is already resolved.
    private let presetAssessmentId: String?

    @Published private(set) var payload: BenchmarkPayload?
    @Published private(set) var loading = true
    @Published private(set) var fatal: String?
    @Published private(set) var locked = false
    @Published var actionError: String?
    @Published var selected = 0
    @Published var drafts: [Int: String] = [:]
    @Published private(set) var cellState: [Int: String] = [:]   // saving / saved / retry / conflict
    @Published private(set) var conflicts: [Int: BenchmarkPayload.Attempt] = [:]
    @Published var heldBy: String?
    @Published var confirmCounts: [String: Int]?
    @Published private(set) var adding: String?

    private var assessmentId: String?
    private var poll: Task<Void, Never>?
    private var heartbeat: Task<Void, Never>?
    private var reservedId: String?
    private var unsent: [Int: (payload: [String: Any], expected: Int?)] = [:]

    init(target: BenchmarkTarget, teamId: String, practiceId: String?, practiceActivityId: String?, sessionId: String?,
         assessmentId: String? = nil) {
        self.presetAssessmentId = assessmentId
        self.target = target
        self.teamId = teamId
        self.practiceId = practiceId
        self.practiceActivityId = practiceActivityId
        self.sessionId = sessionId
    }

    private func api() async throws -> LiveAPI {
        LiveAPI(baseURL: AppConfig.supabaseURL, anonKey: AppConfig.anonKey, accessToken: try await AuthModel.shared.accessToken())
    }

    var version: BenchmarkPayload.Version? { payload?.version }
    var isTeam: Bool { payload?.benchmark?.subjectMode == "team" }
    var recording: Bool { payload?.assessment?.state == "recording" }
    var roster: [BenchmarkPayload.Participant] {
        let all = payload?.participants ?? []
        return isTeam ? Array(all.filter { $0.isTeamSubject == true }.prefix(1)).ifEmpty(Array(all.prefix(1)))
                      : all.filter { $0.isTeamSubject != true }
    }
    var current: BenchmarkPayload.Participant? {
        let r = roster
        return r.isEmpty ? nil : r[min(selected, r.count - 1)]
    }
    var slots: Int { max(1, version?.scoredAttempts ?? 1) }

    func start() {
        guard poll == nil else { return }
        poll = Task { [weak self] in
            guard let self else { return }
            await self.resolve()
            while !Task.isCancelled, self.assessmentId != nil {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                await self.refresh()
            }
        }
    }

    func stop() {
        poll?.cancel(); poll = nil
        heartbeat?.cancel(); heartbeat = nil
        if let id = reservedId { release(id) }
        reservedId = nil
    }

    private func resolve() async {
        loading = true
        if let preset = presetAssessmentId {
            assessmentId = preset
            await refresh()
            if payload == nil { fatal = "Couldn't open this assessment." } else { reserveCurrent() }
            loading = false
            return
        }
        do {
            let r: ResolveResult = try await api().rpc("resolve_benchmark_assessment", [
                "p_team_id": teamId, "p_benchmark_id": target.benchmarkId,
                "p_version_id": target.versionId ?? NSNull(), "p_occurrence_key": target.occurrenceKey,
                "p_practice_id": practiceId ?? NSNull(),
                "p_practice_activity_id": target.stationId == nil ? (practiceActivityId ?? NSNull()) : NSNull(),
                "p_station_id": target.stationId ?? NSNull(),
                "p_live_session_id": sessionId ?? NSNull(), "p_label": NSNull(),
                "p_measured_at": ISO8601DateFormatter().string(from: Date()), "p_measured_local_date": NSNull(),
                "p_timezone": NSNull(), "p_join_assessment_id": NSNull(), "p_standalone": false,
            ])
            guard let id = r.assessmentId else { throw LiveAPI.Failure(message: "no assessment") }
            assessmentId = id
            await refresh()
            reserveCurrent()
        } catch {
            if error.localizedDescription.contains("ENTITLEMENT_LOCKED") { locked = true }
            else { fatal = "Couldn't start recording for this benchmark." }
        }
        loading = false
    }

    func refresh() async {
        guard let assessmentId else { return }
        guard let p: BenchmarkPayload = try? await api().rpc("get_benchmark_assessment", ["p_assessment_id": assessmentId]),
              p.error == nil else { return }
        payload = p
    }

    // MARK: Attempts

    func displayText(_ slot: Int) -> String {
        if let d = drafts[slot] { return d }
        guard let v = version, let a = current?.attempt(slot) else { return "" }
        if v.metricType == "success_rate" { return a.successes.map(String.init) ?? "" }
        if let x = a.valueNumeric { return BenchmarkMath.editText(v, x) }
        return ""
    }

    /// Save the draft in one attempt slot (on leaving the field, or a rubric pick).
    func commit(_ slot: Int) {
        guard recording, let v = version, let p = current, let draft = drafts[slot] else { return }
        let text = draft.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { drafts[slot] = nil; return }
        var values: [String: Any] = ["p_value_numeric": NSNull(), "p_successes": NSNull(), "p_opportunities": NSNull(), "p_rubric_level_id": NSNull()]
        switch v.metricType {
        case "success_rate":
            let opp = v.opportunitiesPerSet ?? 0
            guard let s = Int(text), s >= 0, s <= opp else { return mark(slot, "retry", "Enter 0 to \(opp).") }
            values["p_successes"] = s
            values["p_opportunities"] = opp
        case "score_rubric":
            values["p_rubric_level_id"] = text
        default:
            guard let x = BenchmarkMath.parse(v, text), x.isFinite else { return mark(slot, "retry", "That doesn't look like a number.") }
            if v.metricType == "count" && x != x.rounded() { return mark(slot, "retry", "Whole numbers only.") }
            values["p_value_numeric"] = x
        }
        if let a = p.attempt(slot), (a.valueNumeric.map { abs($0 - ((values["p_value_numeric"] as? Double) ?? .nan)) < 1e-9 } ?? false
            || (a.successes != nil && a.successes == values["p_successes"] as? Int)
            || (a.rubricLevelId != nil && a.rubricLevelId == values["p_rubric_level_id"] as? String)) {
            drafts[slot] = nil   // unchanged
            return
        }
        save(participantId: p.participantId, slot: slot, values: values, expected: p.attempt(slot)?.rowVersion)
    }

    private func mark(_ slot: Int, _ state: String, _ message: String? = nil) {
        cellState[slot] = state
        if let message { actionError = message }
    }

    private func save(participantId: String, slot: Int, values: [String: Any], expected: Int?) {
        guard let assessmentId else { return }
        cellState[slot] = "saving"
        unsent[slot] = (values, expected)
        Task {
            var params = values
            params["p_assessment_id"] = assessmentId
            params["p_participant_id"] = participantId
            params["p_slot_index"] = slot
            params["p_valid"] = true
            params["p_invalid_reason"] = NSNull()
            params["p_client_operation_id"] = UUID().uuidString.lowercased()
            params["p_expected_row_version"] = expected ?? NSNull()
            do {
                let r: SaveResult = try await api().rpc("save_benchmark_attempt", params)
                guard current?.participantId == participantId else { return }
                if r.conflict == true, let server = r.server {
                    conflicts[slot] = server
                    cellState[slot] = "conflict"
                    return
                }
                unsent[slot] = nil
                cellState[slot] = "saved"
                await refresh()
                drafts[slot] = nil
            } catch {
                if current?.participantId == participantId { cellState[slot] = "retry" }
            }
        }
    }

    func retry(_ slot: Int) {
        guard let p = current, let u = unsent[slot] else { return commit(slot) }
        save(participantId: p.participantId, slot: slot, values: u.payload, expected: u.expected)
    }

    func keepMine(_ slot: Int) {
        guard let p = current, let u = unsent[slot], let server = conflicts[slot] else { return }
        conflicts[slot] = nil
        save(participantId: p.participantId, slot: slot, values: u.payload, expected: server.rowVersion)
    }

    func useTheirs(_ slot: Int) {
        conflicts[slot] = nil; unsent[slot] = nil; cellState[slot] = nil; drafts[slot] = nil
        Task { await refresh() }
    }

    // MARK: Participants

    func select(_ i: Int) {
        guard i != selected else { return }
        if let id = reservedId { release(id) }
        reservedId = nil
        selected = i
        drafts = [:]; cellState = [:]; conflicts = [:]; unsent = [:]; heldBy = nil
        reserveCurrent()
    }

    func setStatus(_ status: String) {
        guard let p = current else { return }
        Task {
            do {
                let _: IgnoredValue = try await api().rpc("set_benchmark_participant_status",
                    ["p_participant_id": p.participantId, "p_status": status, "p_conditions_note": NSNull()])
                await refresh()
            } catch { actionError = "Couldn't change the status." }
        }
    }

    func add(playerId: String) {
        guard let assessmentId else { return }
        adding = playerId
        Task {
            do {
                let _: IgnoredValue = try await api().rpc("add_benchmark_participant", ["p_assessment_id": assessmentId, "p_player_id": playerId])
                await refresh()
            } catch { actionError = "Couldn't add that player." }
            adding = nil
        }
    }

    /// "Being recorded by": hold the open player while it's on screen,
    /// renewed every 30 seconds (the server lets a hold lapse after ~90).
    private func reserveCurrent(takeOver: Bool = false) {
        heartbeat?.cancel()
        guard !isTeam, recording, let id = current?.participantId else { return }
        reservedId = id
        heartbeat = Task { [weak self] in
            var first = true
            while !Task.isCancelled {
                guard let self else { return }
                if let r: ReserveResult = try? await self.api().rpc("reserve_benchmark_participant",
                        ["p_participant_id": id, "p_take_over": first && takeOver]) {
                    self.heldBy = r.reserved == false ? (r.heldBy ?? "another coach") : nil
                }
                first = false
                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
    }

    func takeOver() { reserveCurrent(takeOver: true) }

    private func release(_ id: String) {
        Task { let _: IgnoredValue? = try? await api().rpc("release_benchmark_participant", ["p_participant_id": id]) }
    }

    // MARK: Finalize

    func finalize(confirm: Bool) {
        guard let assessmentId else { return }
        actionError = nil
        Task {
            do {
                let r: FinalizeResult = try await api().rpc("finalize_benchmark_assessment",
                    ["p_assessment_id": assessmentId, "p_confirm_incomplete": confirm])
                if r.needsConfirmation == true { confirmCounts = r.counts ?? [:]; return }
                confirmCounts = nil
                if let e = r.error { actionError = r.message ?? e; return }
                heartbeat?.cancel()
                await refresh()
            } catch {
                confirmCounts = nil
                actionError = error.localizedDescription
            }
        }
    }

    private struct ResolveResult: Decodable { let assessmentId: String? }
    private struct SaveResult: Decodable {
        let ok: Bool?
        let conflict: Bool?
        let server: BenchmarkPayload.Attempt?
    }
    private struct ReserveResult: Decodable { let reserved: Bool?; let heldBy: String? }
    private struct FinalizeResult: Decodable {
        let needsConfirmation: Bool?
        let counts: [String: Int]?
        let error: String?
        let message: String?
    }
}

private extension Array {
    func ifEmpty(_ other: [Element]) -> [Element] { isEmpty ? other : self }
}

// MARK: - Sheet

/// The live screen's recorder: late arrivals come from today's attendance.
struct BenchmarkSheet: View {
    @ObservedObject var store: LiveStore
    @StateObject private var model: BenchmarkRecorderModel

    init(store: LiveStore, target: BenchmarkTarget, teamId: String) {
        self.store = store
        _model = StateObject(wrappedValue: BenchmarkRecorderModel(
            target: target, teamId: teamId, practiceId: store.practiceId,
            practiceActivityId: store.current?.id, sessionId: store.sessionId))
    }

    var body: some View {
        BenchmarkRecorderView(model: model,
                              candidates: store.roster.filter { store.status(of: $0) == "present" },
                              playerName: { store.playerName($0) },
                              onLocked: { store.benchmarksLocked = true })
    }
}

/// The recorder itself, live or standalone.
struct BenchmarkRecorderView: View {
    @ObservedObject var model: BenchmarkRecorderModel
    /// Players who could be added (here today, or on the team when standalone).
    let candidates: [String]
    let playerName: (String) -> String
    var onLocked: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Int?
    @State private var picking = false
    @State private var confirmTakeOver = false

    var body: some View {
        NavigationStack {
            Group {
                if model.locked {
                    message("Recording isn't available for this team.")
                } else if let f = model.fatal {
                    message(f)
                } else if model.loading || model.payload == nil {
                    ProgressView("Starting recording…").tint(Palette.accent).foregroundColor(Palette.muted)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    content
                }
            }
            .background(Palette.background)
            .navigationTitle(model.payload?.benchmark?.title ?? model.target.title ?? "Benchmark")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { focused = nil; dismiss() } }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Save") { focused = nil }.fontWeight(.semibold)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { model.start() }
        .onDisappear {
            if let f = focused { model.commit(f) }
            model.stop()
            if model.locked { onLocked() }
        }
        .onChange(of: focused) { old, _ in if let old { model.commit(old) } }
        .sheet(isPresented: $picking) { picker }
        .alert("Finalize with incomplete results?", isPresented: Binding(
            get: { model.confirmCounts != nil }, set: { if !$0 { model.confirmCounts = nil } })) {
            Button("Finalize anyway") { model.finalize(confirm: true) }
            Button("Keep recording", role: .cancel) {}
        } message: {
            let c = model.confirmCounts ?? [:]
            Text("\(c["complete"] ?? 0) complete · \(c["partial"] ?? 0) partial · \(c["missing"] ?? 0) waiting · \(c["skipped"] ?? 0) skipped · \(c["unable"] ?? 0) unable, of \(c["expected"] ?? 0). Incomplete players stay out of the official summary.")
        }
        .confirmationDialog("\(model.heldBy ?? "Someone") is recording this player.", isPresented: $confirmTakeOver, titleVisibility: .visible) {
            Button("Take over") { model.takeOver() }
        }
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.system(size: 16)).foregroundColor(Palette.muted).multilineTextAlignment(.center)
            .padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Content

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let v = model.version, let i = v.instructions, !i.isEmpty {
                    Text(i).font(.system(size: 15)).foregroundColor(Palette.muted)
                }
                if model.recording {
                    lateArrivals
                    if let p = model.current, let v = model.version {
                        if !model.isTeam { playerButton(p) }
                        participantCard(p, v)
                    } else {
                        Text("No players on this assessment yet.").foregroundColor(Palette.muted)
                    }
                } else {
                    let state = model.payload?.assessment?.state ?? ""
                    Label("This assessment is \(state). Results are locked.", systemImage: "lock.fill")
                        .font(.system(size: 15)).foregroundColor(Palette.muted)
                }
                if let e = model.actionError {
                    Text(e).font(.system(size: 14)).foregroundColor(Palette.danger)
                }
                if model.recording && model.payload?.canFinalize == true {
                    Button { focused = nil; model.finalize(confirm: false) } label: {
                        Text("Finalize").font(.system(size: 17, weight: .bold)).frame(maxWidth: .infinity).frame(height: 48)
                    }
                    .buttonStyle(.bordered).tint(.white)
                }
            }
            .padding(20)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    /// Present today, but not on the assessment (arrived after it started).
    @ViewBuilder private var lateArrivals: some View {
        let onIt = Set((model.payload?.participants ?? []).compactMap(\.playerId))
        let missing = model.isTeam ? [] : candidates.filter { !onIt.contains($0) }
        if !missing.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("HERE BUT NOT ON THIS BENCHMARK").font(.system(size: 11, weight: .heavy)).tracking(1.3).foregroundColor(Palette.caution)
                ForEach(missing, id: \.self) { id in
                    HStack {
                        Text(playerName(id)).font(.system(size: 16, weight: .medium)).foregroundColor(.white)
                        Spacer()
                        Button(model.adding == id ? "Adding…" : "Add") { model.add(playerId: id) }
                            .buttonStyle(.bordered).tint(Palette.accent).disabled(model.adding != nil)
                    }
                }
            }
            .padding(12)
            .background(Palette.card)
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    private func playerButton(_ p: BenchmarkPayload.Participant) -> some View {
        let r = model.roster
        let done = r.filter { $0.status == "complete" }.count
        return Button { focused = nil; picking = true } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Choose a player").font(.system(size: 12, weight: .semibold)).foregroundColor(Palette.muted)
                    Text("\(done) of \(r.count) complete").font(.system(size: 16, weight: .semibold)).foregroundColor(.white)
                }
                Spacer()
                Image(systemName: "chevron.up.chevron.down").foregroundColor(Palette.muted)
            }
            .padding(12)
            .background(Palette.card)
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .accessibilityLabel("Choose a player, \(done) of \(r.count) complete")
    }

    private func participantCard(_ p: BenchmarkPayload.Participant, _ v: BenchmarkPayload.Version) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(model.isTeam ? "Team result" : p.display).font(.system(size: 24, weight: .black)).foregroundColor(.white)
                Spacer()
                statusMenu(p)
            }
            if let held = model.heldBy {
                HStack {
                    Text("Being recorded by \(held)").font(.system(size: 14, weight: .semibold)).foregroundColor(Palette.caution)
                    Spacer()
                    Button("Take over") { confirmTakeOver = true }.buttonStyle(.bordered).tint(Palette.caution)
                }
            }
            ForEach(0..<model.slots, id: \.self) { slot in
                attemptRow(slot, v)
            }
            HStack {
                Text("Result").font(.system(size: 14, weight: .semibold)).foregroundColor(Palette.muted)
                Text(BenchmarkMath.provisional(v, p)).font(.system(size: 18, weight: .bold)).foregroundColor(.white)
                Spacer()
                Text("PROVISIONAL").font(.system(size: 10, weight: .heavy)).tracking(1.2).foregroundColor(Palette.muted)
            }
            if !model.isTeam {
                HStack(spacing: 12) {
                    Button { focused = nil; model.select(model.selected - 1) } label: {
                        Text("Previous").frame(maxWidth: .infinity).frame(height: 48)
                    }
                    .buttonStyle(.bordered).tint(.white).disabled(model.selected == 0)
                    Button { focused = nil; model.select(model.selected + 1) } label: {
                        Text("Next player").font(.system(size: 17, weight: .bold)).frame(maxWidth: .infinity).frame(height: 48)
                    }
                    .buttonStyle(.borderedProminent).tint(Palette.field).disabled(model.selected >= model.roster.count - 1)
                }
            }
        }
        .padding(16)
        .background(Palette.card)
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private func statusMenu(_ p: BenchmarkPayload.Participant) -> some View {
        Menu {
            ForEach(["not_measured", "partial", "complete", "unable", "skipped"], id: \.self) { s in
                Button(BenchmarkMath.statusLabel(s)) { model.setStatus(s) }
            }
        } label: {
            HStack(spacing: 4) {
                Text(BenchmarkMath.statusLabel(p.status))
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold))
            }
            .font(.system(size: 14, weight: .semibold))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(p.status == "complete" ? Palette.field : Palette.background)
            .clipShape(Capsule())
        }
        .foregroundColor(.white)
        .accessibilityLabel("Status: \(BenchmarkMath.statusLabel(p.status))")
    }

    @ViewBuilder private func attemptRow(_ slot: Int, _ v: BenchmarkPayload.Version) -> some View {
        let label = model.slots > 1 ? "Attempt \(slot + 1)" : (v.metricType == "score_rubric" ? "Level" : "Entry")
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(label).font(.system(size: 15, weight: .semibold)).foregroundColor(Palette.muted)
                    .frame(width: 92, alignment: .leading)
                if v.metricType == "score_rubric" {
                    Menu {
                        ForEach(v.rubricLevels ?? []) { l in
                            Button(l.label) { model.drafts[slot] = l.id; model.commit(slot) }
                        }
                    } label: {
                        let cur = model.drafts[slot] ?? model.current?.attempt(slot)?.rubricLevelId
                        Text(v.rubricLevels?.first { $0.id == cur }?.label ?? "Choose a level")
                            .font(.system(size: 18, weight: .semibold))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12).frame(height: 50)
                            .background(Palette.background)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .foregroundColor(.white)
                } else {
                    TextField(BenchmarkMath.placeholder(v), text: Binding(
                        get: { model.displayText(slot) }, set: { model.drafts[slot] = $0 }))
                        .keyboardType(BenchmarkMath.keyboard(v))
                        .font(.system(size: 22, weight: .bold).monospacedDigit())
                        .padding(.horizontal, 12).frame(height: 50)
                        .background(Palette.background)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .focused($focused, equals: slot)
                        .onSubmit { focused = nil }
                        .accessibilityLabel(label)
                    if v.metricType == "success_rate" {
                        Text("of \(v.opportunitiesPerSet ?? 0)").font(.system(size: 16, weight: .semibold)).foregroundColor(Palette.muted)
                    } else if let u = v.displayUnit, !u.isEmpty, u != "minutes:seconds", u != "feet/inches" {
                        Text(u).font(.system(size: 14)).foregroundColor(Palette.muted)
                    }
                }
                cellBadge(slot)
            }
            if let server = model.conflicts[slot] {
                HStack(spacing: 8) {
                    Text("Someone else saved \(conflictText(server, v)).").font(.system(size: 13)).foregroundColor(Palette.caution)
                    Spacer()
                    Button("Use theirs") { model.useTheirs(slot) }.font(.system(size: 13, weight: .semibold))
                    Button("Keep mine") { model.keepMine(slot) }.font(.system(size: 13, weight: .semibold))
                }
            }
        }
    }

    private func conflictText(_ a: BenchmarkPayload.Attempt, _ v: BenchmarkPayload.Version) -> String {
        if v.metricType == "success_rate" { return "\(a.successes ?? 0)/\(a.opportunities ?? 0)" }
        if v.metricType == "score_rubric" { return v.rubricLevels?.first { $0.id == a.rubricLevelId }?.label ?? "a level" }
        return a.valueNumeric.map { BenchmarkMath.format(v, $0) } ?? "a value"
    }

    @ViewBuilder private func cellBadge(_ slot: Int) -> some View {
        switch model.cellState[slot] {
        case "saving": ProgressView().tint(Palette.muted).frame(width: 28)
        case "saved": Image(systemName: "checkmark.circle.fill").foregroundColor(Palette.accent).frame(width: 28)
                .accessibilityLabel("Saved")
        case "retry":
            Button { model.retry(slot) } label: { Image(systemName: "arrow.clockwise.circle.fill") }
                .foregroundColor(Palette.caution).frame(width: 28).accessibilityLabel("Retry saving")
        case "conflict": Image(systemName: "exclamationmark.triangle.fill").foregroundColor(Palette.danger).frame(width: 28)
        default: Color.clear.frame(width: 28, height: 1)
        }
    }

    // MARK: Picker

    private var picker: some View {
        NavigationStack {
            List {
                ForEach(Array(model.roster.enumerated()), id: \.element.id) { i, p in
                    Button {
                        model.select(i)
                        picking = false
                    } label: {
                        HStack {
                            Text(p.display).font(.system(size: 17, weight: i == model.selected ? .bold : .regular)).foregroundColor(.white)
                            Spacer()
                            Text(p.heldBy.map { "Being recorded by \($0)" } ?? BenchmarkMath.statusLabel(p.status))
                                .font(.system(size: 13))
                                .foregroundColor(p.status == "complete" ? Palette.accent : Palette.muted)
                        }
                    }
                    .listRowBackground(i == model.selected ? Palette.field.opacity(0.35) : Palette.card)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.background)
            .navigationTitle("Choose a player")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Close") { picking = false } } }
        }
        .preferredColorScheme(.dark)
    }
}
