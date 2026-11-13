import SwiftUI

// Library > Benchmarks: the website's benchmark library (NewLibraryScreen's
// BenchmarkLibrary / BenchmarkForm / detail). Saved protocols are versioned
// by the server; a setup change makes a new version, wording fixes don't.

enum BenchmarkMeta {
    struct Metric { let key: String; let label: String; let units: [String]; let rules: [String]; let direction: String }
    static let metrics: [Metric] = [
        Metric(key: "time", label: "Time", units: ["seconds", "minutes:seconds"], rules: ["single", "best", "average", "total"], direction: "lower"),
        Metric(key: "count", label: "Count", units: ["reps", "makes", "count"], rules: ["single", "best", "average", "total"], direction: "higher"),
        Metric(key: "distance", label: "Distance", units: ["meters", "centimeters", "feet/inches"], rules: ["single", "best", "average", "total"], direction: "higher"),
        Metric(key: "speed", label: "Speed", units: ["mph", "km/h"], rules: ["single", "best", "average"], direction: "higher"),
        Metric(key: "success_rate", label: "Success rate", units: ["x / y"], rules: ["single", "pooled"], direction: "higher"),
        Metric(key: "score_numeric", label: "Score (number)", units: ["points"], rules: ["single", "best", "average"], direction: "higher"),
        Metric(key: "score_rubric", label: "Score (rubric)", units: ["level"], rules: ["single"], direction: "higher"),
    ]
    static func metric(_ k: String) -> Metric { metrics.first { $0.key == k } ?? metrics[0] }

    static let ruleLabel = ["single": "the one attempt", "best": "the best valid attempt", "average": "the average of the valid attempts",
                            "total": "the total of the valid attempts", "pooled": "pooled successes over pooled opportunities"]

    static func rules(_ m: String, attempts: Int, direction: String) -> [String] {
        metric(m).rules.filter { r in
            switch r {
            case "single": return attempts == 1 || m == "success_rate" || m == "score_rubric"
            case "pooled": return m == "success_rate"
            case "best": return attempts > 1 && direction != "track"
            default: return attempts > 1
            }
        }
    }

    static func summary(_ v: BenchmarkDef.Version?) -> String {
        guard let v else { return "" }
        let dir = v.direction == "track" ? "track only" : v.direction == "lower" ? "lower is better" : "higher is better"
        let n = v.scoredAttempts ?? 1
        let attempts = v.metricType == "success_rate"
            ? "\(n) set\(n == 1 ? "" : "s") of \(v.opportunitiesPerSet ?? 0)"
            : "\(n) attempt\(n == 1 ? "" : "s")"
        let rule = n > 1 || v.resultRule == "pooled" ? ", \(ruleLabel[v.resultRule ?? ""] ?? v.resultRule ?? "")" : ""
        return "\(metric(v.metricType).label) · \(attempts)\(rule) · \(dir)"
    }

    struct Starter { let title, hint, metric, subject, unit, rule, instructions: String; let attempts: Int; var opps = 10 }
    static let starters = [
        Starter(title: "Home-to-first sprint", hint: "fastest of two, seconds", metric: "time", subject: "individual", unit: "seconds",
                rule: "best", instructions: "From a standing start in the batter's box, sprint through first base. Time each attempt from first movement to foot touching the base; record the faster of two attempts.", attempts: 2),
        Starter(title: "Free throws made", hint: "makes out of 10", metric: "success_rate", subject: "individual", unit: "x / y",
                rule: "single", instructions: "Shoot 10 free throws from the line in one set. Record makes out of 10 attempts.", attempts: 1),
        Starter(title: "Consecutive team passes", hint: "whole-team challenge", metric: "count", subject: "team", unit: "reps",
                rule: "single", instructions: "As a team, count the highest number of consecutive completed passes in one attempt, ending on a drop, turnover, or the time limit.", attempts: 1),
    ]
}

@MainActor
final class BenchmarksModel: ObservableObject {
    @Published var list: [BenchmarkDef]?
    @Published var error: String?

    func load(_ store: AppStore) async {
        do { list = try await store.loadBenchmarks(); error = nil } catch { self.error = libraryErrorMessage(error) }
    }
}

struct BenchmarkRoute: Hashable { let id: String }

/// What the create form opens with.
enum BenchmarkEditorMode: Identifiable {
    case create(BenchmarkMeta.Starter?)
    case fromDrill(Drill)
    case newVersion(BenchmarkDef)
    var id: String {
        switch self {
        case .create(let s): return "create|\(s?.title ?? "")"
        case .fromDrill(let d): return "drill|\(d.id)"
        case .newVersion(let b): return "version|\(b.id)"
        }
    }
}

struct BenchmarksView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var model: BenchmarksModel
    let query: String
    @AppStorage("benchmarks.sport") private var sportFilter = ""
    @State private var showArchived = false
    @State private var editor: BenchmarkEditorMode?

    private var locked: Bool { store.data.library.lockedFeatures.contains("benchmarks.access") }

    private var shown: [BenchmarkDef] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return (model.list ?? []).filter { b in
            (showArchived || b.archivedAt == nil) && (sportFilter.isEmpty || b.sport == sportFilter)
                && (q.isEmpty || b.title.localizedCaseInsensitiveContains(q))
        }
    }
    private var sports: [String] { Array(Set((model.list ?? []).compactMap(\.sport))).sorted() }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                controls
                if locked {
                    Card {
                        Text("Creating benchmarks isn't included in your current plan. Benchmarks you already have stay readable.")
                            .font(.barlow(15)).foregroundStyle(ROP.inkSoft)
                    }
                }
                if let e = model.error { Card { Text(e).font(.barlow(15)).foregroundStyle(ROP.danger) } }
                if model.list == nil && model.error == nil {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                } else if shown.isEmpty {
                    Card {
                        EmptyState(icon: "stopwatch", title: (model.list ?? []).isEmpty ? "No benchmarks yet" : "No matches",
                                   message: (model.list ?? []).isEmpty ? "A benchmark is a repeatable test you measure over the season."
                                       : "No benchmarks match.")
                        if !locked && (model.list ?? []).isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Start from an example").font(.condensed(15, .bold)).foregroundStyle(ROP.ink)
                                ForEach(BenchmarkMeta.starters, id: \.title) { s in
                                    Button { editor = .create(s) } label: {
                                        Text("\(s.title) ").foregroundStyle(ROP.field) + Text("(\(s.hint))").foregroundStyle(ROP.textDim)
                                    }
                                    .font(.barlow(15))
                                }
                            }
                        }
                    }
                }
                ForEach(shown) { b in
                    NavigationLink(value: BenchmarkRoute(id: b.id)) { row(b) }.buttonStyle(.plain)
                }
            }
            .padding(16)
        }
        .refreshable { await model.load(store) }
        .task { if model.list == nil { await model.load(store) } }
        .sheet(item: $editor) { mode in
            BenchmarkEditor(store: store, mode: mode) { Task { await model.load(store) } }
        }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Menu {
                Button { sportFilter = "" } label: { if sportFilter.isEmpty { Label("All sports", systemImage: "checkmark") } else { Text("All sports") } }
                ForEach(sports, id: \.self) { s in
                    Button { sportFilter = s } label: { if sportFilter == s { Label(s, systemImage: "checkmark") } else { Text(s) } }
                }
                Divider()
                Toggle("Show archived", isOn: $showArchived)
            } label: {
                Label(sportFilter.isEmpty ? "All sports" : sportFilter, systemImage: "line.3.horizontal.decrease")
                    .font(.condensed(15, .bold))
            }
            Spacer()
            if !locked {
                Menu {
                    Button { editor = .create(nil) } label: { Label("From scratch", systemImage: "square.and.pencil") }
                    Section("Start from an example") {
                        ForEach(BenchmarkMeta.starters, id: \.title) { s in Button("\(s.title) (\(s.hint))") { editor = .create(s) } }
                    }
                } label: { Label("Create", systemImage: "plus").font(.condensed(16, .bold)) }
            }
        }
    }

    private func row(_ b: BenchmarkDef) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(b.title).font(.condensed(19, .bold)).foregroundStyle(ROP.ink)
                if b.archivedAt != nil { Text("ARCHIVED").font(.condensed(11, .bold)).foregroundStyle(ROP.textDim) }
                Spacer()
                if let v = b.latest { Text("v\(v.versionNumber)").font(.mono(12)).foregroundStyle(ROP.textDim) }
            }
            Text("\(b.sport ?? "General") · \(b.isTeam ? "Whole team" : "Individual")").font(.barlow(13)).foregroundStyle(ROP.textDim)
            Text(BenchmarkMeta.summary(b.latest)).font(.barlow(14)).foregroundStyle(ROP.inkSoft)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ROP.surface, in: RoundedRectangle(cornerRadius: ROP.radiusLarge))
        .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).stroke(ROP.border, lineWidth: 1))
        .opacity(b.archivedAt == nil ? 1 : 0.6)
        .contentShape(Rectangle())
    }
}

// MARK: - Detail

struct BenchmarkDetailView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var model: BenchmarksModel
    let benchmarkId: String
    @AppStorage("benchmarks.team") private var teamId = ""
    @State private var assessments: [BenchmarkAssessmentRow]?
    @State private var editor: BenchmarkEditorMode?
    @State private var wording: BenchmarkDef.Version?
    @State private var message: String?
    @State private var busy = false
    @State private var recording: StandaloneRecording?

    private var bench: BenchmarkDef? { model.list?.first { $0.id == benchmarkId } }
    private var canManage: Bool { bench?.ownerUserId?.lowercased() == store.userId }
    private var team: Team? { store.data.teams.first { $0.id == teamId } }

    var body: some View {
        ScrollView {
            if let b = bench, let v = b.latest {
                VStack(alignment: .leading, spacing: 12) {
                    Text(b.title).font(.condensed(30, .black)).foregroundStyle(ROP.ink)
                    Text("\(b.sport ?? "General") · \(b.isTeam ? "Whole team" : "Individual")\(b.archivedAt != nil ? " · Archived" : "")")
                        .font(.barlow(15)).foregroundStyle(ROP.textMuted)
                    if let message { Text(message).font(.barlow(14)).foregroundStyle(ROP.fieldAccent) }
                    protocolCard(b, v)
                    if b.versions.count > 1 { historyCard(b) }
                    teamCard(b, v)
                }
                .padding(16)
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
            }
        }
        .background(ROP.canvas)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if canManage, let b = bench {
                Menu {
                    if b.archivedAt == nil {
                        Button { editor = .newVersion(b) } label: { Label("New version (setup change)", systemImage: "square.stack") }
                        Button { wording = b.latest } label: { Label("Clarify wording", systemImage: "text.cursor") }
                        Button(role: .destructive) { setArchived(true) } label: { Label("Archive", systemImage: "archivebox") }
                    } else {
                        Button { setArchived(false) } label: { Label("Restore", systemImage: "arrow.uturn.backward") }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .task(id: teamId) { await loadAssessments() }
        .onAppear { if team == nil { teamId = store.data.teams.first?.id ?? "" } }
        .sheet(item: $editor) { mode in BenchmarkEditor(store: store, mode: mode) { Task { await model.load(store) } } }
        .sheet(item: $wording) { v in WordingForm(store: store, version: v) { Task { await model.load(store) } } }
        .sheet(item: $recording, onDismiss: { Task { await loadAssessments() } }) { r in
            StandaloneRecorderSheet(store: store, recording: r)
        }
    }

    private func protocolCard(_ b: BenchmarkDef, _ v: BenchmarkDef.Version) -> some View {
        Card {
            SectionLabel("How it's measured · v\(v.versionNumber)")
            Text(BenchmarkMeta.summary(v)).font(.condensed(17, .bold)).foregroundStyle(ROP.ink)
            if let i = v.instructions, !i.isEmpty { Text(i).font(.barlow(16)).foregroundStyle(ROP.inkSoft) }
            if let levels = v.rubricLevels, !levels.isEmpty {
                Text("Levels: " + levels.sorted { ($0.order ?? 0) < ($1.order ?? 0) }.map(\.label).joined(separator: " → "))
                    .font(.barlow(14)).foregroundStyle(ROP.textMuted)
            }
            if v.metricType == "score_numeric", let lo = v.scoreMin, let hi = v.scoreMax {
                Text("Score \(fmt(lo)) to \(fmt(hi)), step \(fmt(v.scoreIncrement ?? 1))").font(.barlow(14)).foregroundStyle(ROP.textMuted)
            }
            if let c = v.protocolConditions {
                VStack(alignment: .leading, spacing: 2) {
                    if let s = c.distance, !s.isEmpty { Text("Distance / layout: \(s)") }
                    if let s = c.timedWindowSeconds { Text("Timed window: \(fmt(s))s") }
                    if let s = c.surfaceSetup, !s.isEmpty { Text("Setup: \(s)") }
                    if let s = c.scoringCriteria, !s.isEmpty { Text("Scoring: \(s)") }
                }
                .font(.barlow(14)).foregroundStyle(ROP.textMuted)
            }
            if let tags = v.tagSnapshot, !tags.isEmpty { TagChips(names: tags) }
            if let g = v.invalidGuidance, !g.isEmpty {
                Text("Invalid attempts: \(g)").font(.barlow(14)).foregroundStyle(ROP.textMuted)
            }
            if let m = v.plannedMinutes { Text("About \(m) min").font(.barlow(14)).foregroundStyle(ROP.textMuted) }
        }
    }

    private func historyCard(_ b: BenchmarkDef) -> some View {
        Card {
            SectionLabel("Version history")
            ForEach(b.versions) { ver in
                (Text("v\(ver.versionNumber) ").bold() + Text(BenchmarkMeta.summary(ver))
                    + Text(ver.firstUsedAt != nil ? " · in use" : " · not yet used").foregroundColor(ROP.textDim))
                    .font(.barlow(14)).foregroundStyle(ROP.inkSoft)
            }
        }
    }

    private func teamCard(_ b: BenchmarkDef, _ v: BenchmarkDef.Version) -> some View {
        Card {
            SectionLabel("Team results")
            if store.data.teams.isEmpty {
                Text("You're not on any team yet.").font(.barlow(15)).foregroundStyle(ROP.textDim)
            } else {
                Picker("Team", selection: $teamId) {
                    ForEach(store.data.teams) { Text($0.name).tag($0.id) }
                }
                .pickerStyle(.menu)
                .tint(ROP.field)
                HStack(spacing: 8) {
                    Button { adopt(b, v) } label: { Text("Add to \(team?.name ?? "team")").lineLimit(1) }
                        .buttonStyle(.bordered).tint(ROP.field).disabled(busy)
                    if b.archivedAt == nil {
                        Button { measure(b, v) } label: { Text("Measure again") }
                            .buttonStyle(.borderedProminent).tint(ROP.buttonFill).disabled(busy || team == nil)
                    }
                }
                .font(.condensed(16, .bold))
                if let list = assessments {
                    if list.isEmpty {
                        Text("No measurements for \(team?.name ?? "this team") yet. Add it to a practice, or use Measure Again to record now.")
                            .font(.barlow(14)).foregroundStyle(ROP.textDim)
                    }
                    ForEach(list) { a in
                        HStack(spacing: 6) {
                            Text(a.measuredLocalDate ?? "").font(.mono(13, .medium)).foregroundStyle(ROP.ink)
                            if let l = a.label, !l.isEmpty { Text(l).font(.barlow(14)).foregroundStyle(ROP.inkSoft) }
                            Spacer()
                            Text(a.state + (a.underCorrection == true ? " (under correction)" : ""))
                                .font(.barlow(12, .medium)).foregroundStyle(ROP.field)
                                .padding(.horizontal, 7).padding(.vertical, 2).background(ROP.fieldTint, in: Capsule())
                            if a.excludedFromComparisons == true {
                                Text("excluded").font(.barlow(12)).foregroundStyle(ROP.textDim)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                } else if team != nil {
                    ProgressView()
                }
            }
        }
    }

    private func fmt(_ d: Double) -> String { d == d.rounded() ? String(Int(d)) : String(d) }

    private func loadAssessments() async {
        guard team != nil else { assessments = nil; return }
        assessments = nil
        assessments = (try? await store.benchmarkAssessments(teamId: teamId, benchmarkId: benchmarkId)) ?? []
    }

    private func adopt(_ b: BenchmarkDef, _ v: BenchmarkDef.Version) {
        busy = true
        Task {
            do { try await store.adoptBenchmark(b.id, teamId: teamId, versionId: v.id); message = "Added to \(team?.name ?? "the team")." }
            catch { message = libraryErrorMessage(error) }
            busy = false
        }
    }

    private func measure(_ b: BenchmarkDef, _ v: BenchmarkDef.Version) {
        busy = true
        Task {
            do {
                let id = try await store.startStandaloneAssessment(benchmarkId: b.id, versionId: v.id, teamId: teamId)
                recording = StandaloneRecording(assessmentId: id, benchmarkId: b.id, versionId: v.id, title: b.title, teamId: teamId)
            } catch {
                message = error.localizedDescription.contains("ENTITLEMENT") ? "Recording isn't available for this team."
                    : libraryErrorMessage(error)
            }
            busy = false
        }
    }

    private func setArchived(_ archived: Bool) {
        Task {
            do { try await store.setBenchmarkArchived(benchmarkId, archived); await model.load(store) }
            catch { message = libraryErrorMessage(error) }
        }
    }
}

struct StandaloneRecording: Identifiable {
    let assessmentId: String
    let benchmarkId: String
    let versionId: String
    let title: String
    let teamId: String
    var id: String { assessmentId }
}

/// Measure Again: the live recorder, on its own, for one team's players.
struct StandaloneRecorderSheet: View {
    @ObservedObject var store: AppStore
    @StateObject private var model: BenchmarkRecorderModel
    private let teamId: String

    init(store: AppStore, recording r: StandaloneRecording) {
        self.store = store
        self.teamId = r.teamId
        _model = StateObject(wrappedValue: BenchmarkRecorderModel(
            target: BenchmarkTarget(targetId: r.assessmentId, stationId: nil, benchmarkId: r.benchmarkId,
                                    versionId: r.versionId, occurrenceKey: "", title: r.title),
            teamId: r.teamId, practiceId: nil, practiceActivityId: nil, sessionId: nil, assessmentId: r.assessmentId))
    }

    private var players: [Player] { store.data.players.filter { $0.teamId == teamId } }

    var body: some View {
        BenchmarkRecorderView(model: model, candidates: players.map(\.id),
                              playerName: { id in players.first { $0.id == id }?.name ?? "Player" })
    }
}

// MARK: - Create / new version

struct BenchmarkEditor: View {
    @ObservedObject var store: AppStore
    let mode: BenchmarkEditorMode
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var sport = "General"
    @State private var subject = "individual"
    @State private var metric = "time"
    @State private var unit = "seconds"
    @State private var direction = "lower"
    @State private var attempts = 1
    @State private var rule = "single"
    @State private var instructions = ""
    @State private var opps = 10
    @State private var scoreMin = 1.0
    @State private var scoreMax = 5.0
    @State private var scoreStep = 1.0
    @State private var levels: [EditableLevel] = ["Developing", "Consistent", "Independent"].map { EditableLevel(label: $0) }
    @State private var tagIds: [String] = []
    @State private var plannedMinutes = ""
    @State private var pcDistance = ""
    @State private var pcWindow = ""
    @State private var pcSetup = ""
    @State private var pcScoring = ""
    @State private var invalidGuidance = ""
    @State private var saving = false
    @State private var error: String?
    @State private var seeded = false

    struct EditableLevel: Identifiable { var id = UUID().uuidString.lowercased(); var label: String; var description = "" }

    private var versioning: Bool { if case .newVersion = mode { return true } else { return false } }
    private var ruleChoices: [String] { BenchmarkMeta.rules(metric, attempts: attempts, direction: direction) }

    var body: some View {
        NavigationStack {
            Form {
                if !versioning {
                    Section {
                        TextField("Benchmark name", text: $title).font(.condensed(20, .bold))
                        Picker("Sport", selection: $sport) {
                            ForEach(Sports.ordered(teams: store.data.teams), id: \.self) { Text($0).tag($0) }
                        }
                        Picker("Who's measured", selection: $subject) {
                            Text("Each player").tag("individual")
                            Text("Whole team").tag("team")
                        }
                        .pickerStyle(.segmented)
                    }
                }
                Section("Measurement") {
                    Picker("Metric", selection: Binding(get: { metric }, set: pickMetric)) {
                        ForEach(BenchmarkMeta.metrics, id: \.key) { Text($0.label).tag($0.key) }
                    }
                    if BenchmarkMeta.metric(metric).units.count > 1 {
                        Picker("Unit", selection: $unit) {
                            ForEach(BenchmarkMeta.metric(metric).units, id: \.self) { Text($0).tag($0) }
                        }
                    }
                    Picker("Better is", selection: $direction) {
                        Text("Higher").tag("higher")
                        Text("Lower").tag("lower")
                        Text("Track only").tag("track")
                    }
                    Stepper("\(attempts) \(metric == "success_rate" ? "set" : "attempt")\(attempts == 1 ? "" : "s")", value: $attempts, in: 1...20)
                    if metric == "success_rate" {
                        Stepper("\(opps) opportunities per set", value: $opps, in: 1...200)
                    }
                    if ruleChoices.count > 1 {
                        Picker("Result", selection: $rule) {
                            ForEach(ruleChoices, id: \.self) { Text(BenchmarkMeta.ruleLabel[$0] ?? $0).tag($0) }
                        }
                    }
                }
                if metric == "score_numeric" {
                    Section("Score range") {
                        number("Minimum", $scoreMin)
                        number("Maximum", $scoreMax)
                        number("Step", $scoreStep)
                    }
                }
                if metric == "score_rubric" {
                    Section("Levels (lowest first)") {
                        ForEach($levels) { $l in TextField("Level label", text: $l.label) }
                            .onDelete { levels.remove(atOffsets: $0) }
                            .onMove { levels.move(fromOffsets: $0, toOffset: $1) }
                        Button { levels.append(EditableLevel(label: "")) } label: { Label("Add a level", systemImage: "plus") }
                    }
                }
                Section("Instructions") {
                    TextField("How to run it, so anyone runs it the same way", text: $instructions, axis: .vertical).lineLimit(3...10)
                }
                Section("Conditions (optional)") {
                    TextField("Distance / layout", text: $pcDistance)
                    TextField("Timed window (seconds)", text: $pcWindow).keyboardType(.decimalPad)
                    TextField("Setup", text: $pcSetup)
                    TextField("Scoring criteria", text: $pcScoring)
                    TextField("What makes an attempt invalid", text: $invalidGuidance, axis: .vertical)
                    TextField("Planned minutes", text: $plannedMinutes).keyboardType(.numberPad)
                }
                Section("Skill tags") {
                    NavigationLink {
                        SkillTagPicker(store: store, sport: sport, selected: $tagIds)
                    } label: {
                        let names = tagIds.compactMap { id in store.data.library.tags.first { $0.id == id }?.name }
                        Text(names.isEmpty ? "None" : names.joined(separator: ", ")).foregroundStyle(names.isEmpty ? ROP.textDim : ROP.field)
                    }
                }
                if let error { Section { Text(error).foregroundStyle(ROP.danger) } }
            }
            .scrollContentBackground(.hidden)
            .background(ROP.canvas)
            .navigationTitle(versioning ? "New version" : "Create benchmark")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView() } else { Button("Save") { save() }.fontWeight(.semibold) }
                }
            }
            .onChange(of: ruleChoices) { _, choices in if !choices.contains(rule) { rule = choices.first ?? "single" } }
            .onAppear(perform: seed)
        }
        .interactiveDismissDisabled(saving)
    }

    private func number(_ label: String, _ value: Binding<Double>) -> some View {
        HStack {
            Text(label)
            Spacer()
            TextField(label, value: value, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 90)
        }
    }

    private func pickMetric(_ k: String) {
        metric = k
        let m = BenchmarkMeta.metric(k)
        unit = m.units[0]
        direction = m.direction
        attempts = 1
        rule = "single"
    }

    private func seed() {
        guard !seeded else { return }
        seeded = true
        sport = store.data.teams.first?.sport ?? "General"
        switch mode {
        case .create(let s):
            guard let s else { return }
            title = s.title; metric = s.metric; subject = s.subject; unit = s.unit; attempts = s.attempts
            rule = s.rule; instructions = s.instructions; opps = s.opps
            direction = BenchmarkMeta.metric(s.metric).direction
        case .fromDrill(let d):
            title = d.name; sport = d.sport
            instructions = [d.description, d.coachingPoints].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
            tagIds = d.skillTagIds
        case .newVersion(let b):
            sport = b.sport ?? sport
            guard let v = b.latest else { return }
            metric = v.metricType; unit = v.displayUnit ?? BenchmarkMeta.metric(v.metricType).units[0]
            direction = v.direction ?? BenchmarkMeta.metric(v.metricType).direction
            attempts = v.scoredAttempts ?? 1; rule = v.resultRule ?? "single"; instructions = v.instructions ?? ""
            opps = v.opportunitiesPerSet ?? 10
            scoreMin = v.scoreMin ?? 1; scoreMax = v.scoreMax ?? 5; scoreStep = v.scoreIncrement ?? 1
            if let lv = v.rubricLevels, !lv.isEmpty {
                levels = lv.sorted { ($0.order ?? 0) < ($1.order ?? 0) }.map { EditableLevel(id: $0.id, label: $0.label) }
            }
            tagIds = v.skillTagIds ?? []
            plannedMinutes = v.plannedMinutes.map(String.init) ?? ""
            pcDistance = v.protocolConditions?.distance ?? ""
            pcWindow = v.protocolConditions?.timedWindowSeconds.map { String(Int($0)) } ?? ""
            pcSetup = v.protocolConditions?.surfaceSetup ?? ""
            pcScoring = v.protocolConditions?.scoringCriteria ?? ""
            invalidGuidance = v.invalidGuidance ?? ""
        }
    }

    private func validate() -> String? {
        if !versioning && title.trimmingCharacters(in: .whitespaces).isEmpty { return "Give the benchmark a name." }
        if instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Add test instructions so anyone can run it the same way." }
        if metric == "score_numeric" {
            if !(scoreMax > scoreMin) { return "The score maximum must be above the minimum." }
            if !(scoreStep > 0) { return "The score step must be greater than zero." }
        }
        if metric == "score_rubric" {
            if levels.count < 2 { return "A rubric needs at least two levels." }
            if levels.contains(where: { $0.label.trimmingCharacters(in: .whitespaces).isEmpty }) { return "Every rubric level needs a label." }
        }
        if !ruleChoices.contains(rule) { return "That result rule isn't valid for this metric." }
        return nil
    }

    private var protocolBody: [String: Any] {
        let null = NSNull()
        let hasConditions = !(pcDistance.isEmpty && pcWindow.isEmpty && pcSetup.isEmpty && pcScoring.isEmpty)
        let tags = store.data.library.tags
        return [
            "metric_type": metric, "direction": direction, "result_rule": rule, "scored_attempts": attempts,
            "opportunities_per_set": metric == "success_rate" ? opps : null,
            "rubric_levels": metric == "score_rubric"
                ? levels.enumerated().map { i, l in ["id": l.id, "order": i + 1, "label": l.label.trimmingCharacters(in: .whitespaces), "description": l.description] as [String: Any] }
                : null,
            "score_min": metric == "score_numeric" ? scoreMin : null,
            "score_max": metric == "score_numeric" ? scoreMax : null,
            "score_increment": metric == "score_numeric" ? scoreStep : null,
            "display_unit": unit,
            "instructions": instructions.trimmingCharacters(in: .whitespacesAndNewlines),
            "protocol_conditions": hasConditions ? [
                "distance": pcDistance.isEmpty ? null : pcDistance,
                "timedWindowSeconds": Double(pcWindow).map { $0 as Any } ?? null,
                "surfaceSetup": pcSetup.isEmpty ? null : pcSetup,
                "scoringCriteria": pcScoring.isEmpty ? null : pcScoring,
            ] as [String: Any] : null,
            "invalid_guidance": invalidGuidance.trimmingCharacters(in: .whitespaces).isEmpty ? null : invalidGuidance,
            "planned_minutes": Int(plannedMinutes).map { $0 as Any } ?? null,
            "skill_tag_ids": tagIds,
            "tag_snapshot": tagIds.compactMap { id in tags.first { $0.id == id }?.name },
            "equipment_snapshot": [Any](),
        ]
    }

    private func save() {
        if let e = validate() { error = e; return }
        error = nil; saving = true
        Task {
            do {
                switch mode {
                case .newVersion(let b):
                    try await store.createBenchmarkVersion(b.id, protocolBody: protocolBody)
                case .create:
                    _ = try await store.createBenchmark(sport: sport, title: title.trimmingCharacters(in: .whitespaces),
                                                        subjectMode: subject, protocolBody: protocolBody, sourceDrillId: nil)
                case .fromDrill(let d):
                    _ = try await store.createBenchmark(sport: sport, title: title.trimmingCharacters(in: .whitespaces),
                                                        subjectMode: subject, protocolBody: protocolBody, sourceDrillId: d.id)
                }
                onSaved()
                dismiss()
            } catch {
                self.error = error.localizedDescription.contains("ENTITLEMENT")
                    ? "Creating benchmarks isn't included in your current plan." : libraryErrorMessage(error)
            }
            saving = false
        }
    }
}

/// Clarify wording: fix the instructions without making a new version.
struct WordingForm: View {
    @ObservedObject var store: AppStore
    let version: BenchmarkDef.Version
    let onSaved: () -> Void
    @State private var instructions = ""
    @State private var note = ""
    @State private var saving = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Instructions", text: $instructions, axis: .vertical).lineLimit(4...12)
                } footer: {
                    Text("For wording only. If how the test is run changes, make a new version instead so results stay comparable.")
                }
                Section("Note (optional)") { TextField("What you clarified", text: $note) }
                if let error { Section { Text(error).foregroundStyle(ROP.danger) } }
            }
            .scrollContentBackground(.hidden)
            .background(ROP.canvas)
            .navigationTitle("Clarify wording")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView() } else {
                        Button("Save") { save() }.fontWeight(.semibold)
                            .disabled(instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .onAppear { if instructions.isEmpty { instructions = version.instructions ?? "" } }
        }
    }

    private func save() {
        saving = true
        Task {
            do {
                try await store.correctBenchmarkWording(versionId: version.id, instructions: instructions.trimmingCharacters(in: .whitespacesAndNewlines),
                                                        note: note.isEmpty ? nil : note)
                onSaved(); dismiss()
            } catch { self.error = libraryErrorMessage(error) }
            saving = false
        }
    }
}
