import SwiftUI

// Practice Setup, native: the screen between "Start Practice" and the live
// screen, same as the website's PracticeSetupScreen. Coaches mark who's here
// (shared on the session row, so every coach's screen shows the same
// marks), check the plan, and the controlling coach taps Run Practice
// (live_session_start does the rest on the server).

struct SetupSessionRow: Decodable, Equatable {
    let id: String
    let status: String
    let version: Int
    let controllerUserId: String?
    let setupConfirmedAt: String?
    let setupPresentPlayerIds: [String]
    let setupPresentCoachIds: [String]
}

private struct StartResult: Decodable {
    let status: String
}

@MainActor
final class SetupStore: ObservableObject {
    let sessionId: String
    let practice: Practice
    let team: Team?
    let players: [Player]
    let staff: [StaffMember]
    let userId: String
    /// May change the plan, so may also change who leads what.
    let canPlan: Bool

    @Published private(set) var warmup: String?
    @Published private(set) var row: SetupSessionRow?
    @Published private(set) var plan: [PlanActivity]?
    @Published private(set) var now = Date()
    @Published private(set) var starting = false
    @Published var errorMessage: String?
    /// Taps not yet confirmed by the server, so a poll can't flicker them back.
    @Published private var pending: [String: Bool] = [:]

    var onStarted: (() -> Void)?
    var onClose: (() -> Void)?

    private var poll: Task<Void, Never>?
    private var ticker: Timer?
    private var handedOff = false

    init(sessionId: String, practice: Practice, team: Team?, players: [Player], staff: [StaffMember], userId: String, canPlan: Bool) {
        self.sessionId = sessionId
        self.practice = practice
        self.team = team
        self.players = players
        self.staff = staff
        self.userId = userId
        self.canPlan = canPlan
        warmup = practice.prePracticeNotes
    }

    func start() {
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.now = Date() }
        }
        poll = Task { [weak self] in
            var round = 0
            while !Task.isCancelled {
                guard let self else { return }
                if round % 15 == 0 { await self.loadPlan() }
                await self.loadSession()
                round += 1
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    func stop() {
        poll?.cancel(); poll = nil
        ticker?.invalidate(); ticker = nil
    }

    private func api() async throws -> LiveAPI {
        LiveAPI(baseURL: AppConfig.supabaseURL, anonKey: AppConfig.anonKey, accessToken: try await AuthModel.shared.accessToken())
    }

    // MARK: Reading

    private func loadSession() async {
        guard let rows: [SetupSessionRow] = try? await api().select("practice_live_sessions", [
            "select": "id,status,version,controller_user_id,setup_confirmed_at,setup_present_player_ids,setup_present_coach_ids",
            "id": "eq.\(sessionId)",
        ]), let r = rows.first else { return }
        apply(r)
    }

    /// Who said they'd be out, late or leaving early.
    @Published private(set) var said: [String: PlannedStatus] = [:]

    private func loadPlan() async {
        if let acts: [PlanActivity] = try? await api().select("practice_activities", [
            "select": PlanActivity.selectColumns, "practice_id": "eq.\(practice.id)", "archived_at": "is.null", "order": "position",
        ]) { plan = acts }
        struct Notes: Decodable { let prePracticeNotes: String? }
        if let rows: [Notes] = try? await api().select("practices", ["select": "pre_practice_notes", "id": "eq.\(practice.id)"]),
           let r = rows.first { warmup = r.prePracticeNotes }
        if let api = try? await api() { said = await PlannedStatus.byPlayer(api, practiceId: practice.id) ?? said }
    }

    /// Who's leading what, picked from the coaches marked here.
    var changer: LeadChanger? {
        guard canPlan, row != nil else { return nil }
        let coaches = staff.filter { ["head_coach", "assistant_coach"].contains($0.role ?? "") }
        return LeadChanger(coaches: coaches, away: Set(coaches.map(\.id).filter { !isPresent(coach: $0) })) { [weak self] target, staffId, helper in
            guard let self, let api = try? await self.api() else { return "You're offline. Connect to change this." }
            let problem = await LeadChanger.write(api, target, staffId: staffId, helper: helper)
            await self.loadPlan()
            return problem
        }
    }

    private func apply(_ r: SetupSessionRow) {
        if let current = row, r.version < current.version { return }
        row = r
        guard !handedOff else { return }
        if r.status != "active" {
            handedOff = true
            onClose?()
        } else if r.setupConfirmedAt != nil {
            // Started, here or by another coach: on to the live screen.
            handedOff = true
            onStarted?()
        }
    }

    // MARK: Derived

    var isController: Bool { row?.controllerUserId?.lowercased() == userId }
    var controllerName: String? {
        guard let id = row?.controllerUserId?.lowercased() else { return nil }
        return staff.first { $0.userId?.lowercased() == id }?.name
    }
    func isPresent(player id: String) -> Bool {
        pending["p:\(id)"] ?? (row?.setupPresentPlayerIds.contains(id) ?? false)
    }
    func isPresent(coach id: String) -> Bool {
        pending["c:\(id)"] ?? (row?.setupPresentCoachIds.contains(id) ?? false)
    }
    var presentCount: Int { players.filter { isPresent(player: $0.id) }.count }

    // MARK: Attendance

    func toggle(player id: String) { toggle(kind: "player", key: "p:\(id)", id: id, to: !isPresent(player: id)) }
    func toggle(coach id: String) { toggle(kind: "coach", key: "c:\(id)", id: id, to: !isPresent(coach: id)) }

    func setAllPlayers(_ present: Bool) {
        for p in players where isPresent(player: p.id) != present { toggle(player: p.id) }
    }

    // toggle_setup_presence flips one id atomically on the server (two
    // coaches marking different players at once can't overwrite each
    // other), so only send a tap when it actually changes that id.
    private func toggle(kind: String, key: String, id: String, to value: Bool) {
        // The server flips whatever it holds, so a tap before the list has
        // loaded could mark someone the wrong way round.
        guard row != nil else { return }
        pending[key] = value
        Task {
            do {
                let r: SetupSessionRow = try await api().rpc("toggle_setup_presence",
                    ["p_session_id": sessionId, "p_kind": kind, "p_target_id": id])
                pending[key] = nil
                apply(r)
            } catch {
                pending[key] = nil
                errorMessage = "Couldn't save that. Check your connection."
            }
        }
    }

    // MARK: Control

    func takeControl() {
        guard let current = row else { return }
        Task {
            do {
                let rows: [SetupSessionRow] = try await api().update("practice_live_sessions",
                    filter: ["id": "eq.\(sessionId)", "version": "eq.\(current.version)",
                             "select": "id,status,version,controller_user_id,setup_confirmed_at,setup_present_player_ids,setup_present_coach_ids"],
                    values: ["controller_user_id": userId, "version": current.version + 1])
                if let r = rows.first { apply(r) } else { await loadSession() }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func runPractice() {
        guard !starting else { return }
        starting = true
        let operation = UUID().uuidString.lowercased()
        Task {
            defer { starting = false }
            do {
                // Let any attendance taps still in flight land first.
                for _ in 0..<20 where !pending.isEmpty { try? await Task.sleep(nanoseconds: 150_000_000) }
                await loadSession()
                await ScrimmageSetup.prepare(try await api(), sessionId: sessionId, practiceId: practice.id,
                                             present: players.filter { isPresent(player: $0.id) }, userId: userId)
                for attempt in 0..<2 {
                    await loadSession()
                    let result: StartResult = try await api().rpc("live_session_start", [
                        "p_session_id": sessionId, "p_expected_version": row.map { $0.version as Any } ?? NSNull(), "p_operation_id": operation,
                    ])
                    if result.status == "stale" && attempt == 0 { continue }
                    if result.status == "noop" { errorMessage = "This practice has already ended." }
                    break
                }
                await loadSession()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func abort() {
        guard let current = row else { return }
        Task {
            do {
                let _: CommandResult = try await api().rpc("live_session_command", [
                    "p_session_id": sessionId, "p_expected_version": current.version,
                    "p_operation_id": UUID().uuidString.lowercased(), "p_command": "end", "p_args": ["status": "abandoned"],
                ])
                handedOff = true
                onClose?()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Screen

struct PracticeSetupView: View {
    @ObservedObject var store: SetupStore
    @State private var confirmAbort = false
    @State private var width: CGFloat = 0
    private var wide: Bool { Pad.isPad && width >= 820 }

    private var tz: TimeZone { store.team?.timeZone ?? .current }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if wide {
                    header
                    if store.row != nil, !store.isController { controlBanner }
                    HStack(alignment: .top, spacing: 28) {
                        VStack(alignment: .leading, spacing: 18) { countdown; warmup; planSection }
                            .frame(width: width * 0.36)
                        VStack(alignment: .leading, spacing: 18) {
                            attendance
                            if !store.staff.isEmpty { coaches }
                        }
                    }
                } else {
                    header
                    countdown
                    warmup
                    if store.row != nil, !store.isController { controlBanner }
                    attendance
                    if !store.staff.isEmpty { coaches }
                    planSection
                }
            }
            .padding(.horizontal, wide ? 32 : 20)
            .padding(.bottom, 24)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .background(ROP.canvas.ignoresSafeArea())
        .safeAreaInset(edge: .bottom) { runBar }
        .overlay(alignment: .top) {
            if store.row == nil { ProgressView().padding(.top, 120) }
        }
        .alert("Something went wrong", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(store.errorMessage ?? "") }
        .ropConfirm("Abort this practice?", isPresented: $confirmAbort) {
            Button("Abort Practice", role: .destructive) { store.abort() }
        } message: {
            Text("Nothing is recorded. You can start it again later.")
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button { store.onClose?() } label: {
                    Image(systemName: "chevron.down").font(.system(size: 17, weight: .semibold))
                        .frame(width: 40, height: 40)
                }
                .accessibilityLabel("Leave Practice Setup")
                Spacer()
                if store.isController {
                    Menu {
                        Button("Abort Practice", systemImage: "xmark.octagon", role: .destructive) { confirmAbort = true }
                    } label: {
                        Image(systemName: "ellipsis").font(.system(size: 17, weight: .semibold)).frame(width: 40, height: 40)
                    }
                    .accessibilityLabel("Practice options")
                }
            }
            .foregroundStyle(ROP.textMuted)
            .clearOfWindowButtons()
            .padding(.horizontal, -8)
            HStack(spacing: 8) {
                Circle().fill(ROP.field).frame(width: 8, height: 8)
                Text("PRACTICE SETUP").font(.condensed(13, .bold)).tracking(1.3).foregroundStyle(ROP.field)
                if let place = store.practice.locationNameSnapshot, !place.isEmpty {
                    Text("· \(place)").font(.barlow(13)).foregroundStyle(ROP.textDim).lineLimit(1)
                }
            }
            Text(store.team?.name ?? "Practice").font(.condensed(32, .black)).foregroundStyle(ROP.ink)
            if let name = store.practice.name, !name.isEmpty {
                Text(name).font(.barlow(16)).foregroundStyle(ROP.textMuted)
            }
        }
    }

    private var countdown: some View {
        Card(padding: 18) {
            if let start = store.practice.date {
                let secs = Int(start.timeIntervalSince(store.now))
                let late = secs <= 0
                VStack(spacing: 6) {
                    Text(late ? "PRACTICE SHOULD HAVE STARTED" : "STARTS IN")
                        .font(.condensed(13, .bold)).tracking(1.2)
                        .foregroundStyle(late ? ROP.caution : ROP.field)
                    Text(Self.clock(abs(secs)))
                        .font(.mono(52, .medium)).monospacedDigit()
                        .foregroundStyle(late ? ROP.caution : ROP.ink)
                        .contentTransition(.numericText())
                    Text("Scheduled \(PracticeFormat.time(start, in: tz))").font(.barlow(14)).foregroundStyle(ROP.textMuted)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
            } else {
                Text("No start time scheduled").font(.barlow(15)).foregroundStyle(ROP.textMuted).frame(maxWidth: .infinity)
            }
        }
    }

    /// Before attendance: it's for whoever is already there.
    @ViewBuilder private var warmup: some View {
        if let text = store.warmup?.nilIfBlank { WarmupCard(text: text) }
    }

    private var controlBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.crop.circle.badge.checkmark").foregroundStyle(ROP.caution)
            Text("\(store.controllerName ?? "Another coach") is running this practice.")
                .font(.barlow(14, .medium)).foregroundStyle(ROP.ink)
            Spacer()
            Button("Take control") { store.takeControl() }
                .font(.condensed(15, .bold)).tint(ROP.field)
        }
        .padding(12)
        .background(ROP.cautionTint, in: RoundedRectangle(cornerRadius: ROP.radiusMedium))
    }

    // MARK: Attendance

    private var attendance: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(store.presentCount)/\(store.players.count)").font(.mono(26, .medium)).foregroundStyle(ROP.ink)
                Text("players present").font(.barlow(15)).foregroundStyle(ROP.textMuted)
                Spacer()
            }
            .accessibilityElement(children: .combine)
            HStack {
                SectionLabel("Players")
                Spacer()
                Button("All here") { store.setAllPlayers(true) }
                Button("Clear") { store.setAllPlayers(false) }
            }
            .font(.condensed(15, .bold)).tint(ROP.field).buttonStyle(.borderless)
            if store.players.isEmpty {
                Text("No players on this team yet.").font(.barlow(14)).foregroundStyle(ROP.textMuted)
            }
            LazyVGrid(columns: chipColumns, spacing: 8) {
                ForEach(store.players) { p in
                    PresenceChip(title: p.firstName ?? p.name, subtitle: p.jerseyNumber.map { "#\($0)" }, said: store.said[p.id],
                                 on: store.isPresent(player: p.id)) { store.toggle(player: p.id) }
                }
            }
        }
    }

    private var chipColumns: [GridItem] {
        Pad.isPad ? [GridItem(.adaptive(minimum: 170), spacing: 8)]
            : [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
    }

    private var coaches: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("Coaches")
            LazyVGrid(columns: Pad.isPad ? chipColumns : [GridItem(.flexible())], spacing: 8) {
                ForEach(store.staff) { c in
                    PresenceChip(title: c.name.isEmpty ? "Coach" : c.name, subtitle: c.roleLabel,
                                 on: store.isPresent(coach: c.id)) { store.toggle(coach: c.id) }
                }
            }
        }
    }

    // MARK: Plan

    private var planSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("Run of Practice")
            if store.plan?.isEmpty == false {
                Text(store.canPlan ? "Tap a drill to see it and choose who leads it." : "Tap a drill to see it.")
                    .font(.barlow(13)).foregroundStyle(ROP.textMuted)
            }
            if let plan = store.plan {
                if plan.isEmpty {
                    Text("Nothing planned yet.").font(.barlow(14)).foregroundStyle(ROP.textMuted)
                }
                ForEach(Array(Self.timeline(plan, start: store.practice.date).enumerated()), id: \.element.activity.id) { i, item in
                    PlanRow(number: i + 1, activity: item.activity, start: item.start, timeZone: tz, changer: store.changer)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: Run

    private var runBar: some View {
        VStack(spacing: 6) {
            if store.isController {
                Button(store.starting ? "Starting…" : "Run Practice") { store.runPractice() }
                    .buttonStyle(.ropPrimary)
                    .disabled(store.starting || store.row == nil)
            } else if store.row != nil {
                Text("Only the coach running the practice can start it.")
                    .font(.barlow(13)).foregroundStyle(ROP.textMuted).frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .background(.bar)
    }

    static func timeline(_ plan: [PlanActivity], start: Date?) -> [(activity: PlanActivity, start: Date?)] {
        var t = start
        return plan.map { a in
            defer { t = t?.addingTimeInterval(TimeInterval(PracticeDetailView.seconds(a))) }
            return (a, t)
        }
    }

    static func clock(_ secs: Int) -> String {
        let h = secs / 3600, m = (secs % 3600) / 60, s = secs % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }
}

private struct PresenceChip: View {
    let title: String
    let subtitle: String?
    /// What the coach was told ahead of time.
    var said: PlannedStatus?
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(on ? ROP.field : ROP.textDim)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.barlow(16, .semibold)).foregroundStyle(on ? ROP.ink : ROP.textMuted).lineLimit(1)
                    if let said { Text(said.label).font(.barlow(12, .semibold)).foregroundStyle(said.color).lineLimit(1) }
                    else if let subtitle { Text(subtitle).font(.barlow(12)).foregroundStyle(ROP.textDim).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 52)
            .background(on ? ROP.fieldTint : ROP.surface, in: RoundedRectangle(cornerRadius: ROP.radiusMedium))
            .overlay(RoundedRectangle(cornerRadius: ROP.radiusMedium).stroke(on ? ROP.fieldTintBorder : ROP.border))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue([on ? "Here" : "Not here", said?.label].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(on ? .isSelected : [])
        .sensoryFeedback(.selection, trigger: on)
    }
}

/// A line of the plan that opens to what the drill is and who leads it.
private struct PlanRow: View {
    let number: Int
    let activity: PlanActivity
    let start: Date?
    let timeZone: TimeZone
    let changer: LeadChanger?
    @State private var open = false

    private var unled: Int { activity.liveStations.filter { $0.leader?.nilIfBlank == nil }.count }
    private var hasMore: Bool {
        activity.isBlock || changer != nil || activity.description?.nilIfBlank != nil || activity.coachingPoints?.nilIfBlank != nil
            || !activity.checklistItems.isEmpty || !activity.equipmentNames.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { withAnimation(.snappy) { open.toggle() } } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\(number)").font(.mono(13, .medium)).foregroundStyle(ROP.textDim).frame(width: 18, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(activity.name?.nilIfBlank ?? (activity.isBlock ? "Stations" : "Activity"))
                            .font(.condensed(19, .bold)).foregroundStyle(ROP.ink).multilineTextAlignment(.leading)
                        HStack(spacing: 6) {
                            if let start { Text(PracticeFormat.time(start, in: timeZone)).monospacedDigit() }
                            if activity.isBlock { Text("· \(activity.liveStations.count) stations") }
                            if let leader = activity.leader, !leader.isEmpty { Text("· \(leader)").lineLimit(1) }
                            if let area = activity.sublocations?.name?.nilIfBlank { Text("· \(area)").lineLimit(1) }
                        }
                        .font(.barlow(13)).foregroundStyle(ROP.textMuted)
                        if unled > 0 {
                            Text("\(unled) station\(unled == 1 ? " has" : "s have") no one assigned")
                                .font(.barlow(13, .semibold)).foregroundStyle(ROP.caution)
                        }
                    }
                    Spacer(minLength: 0)
                    Text(PracticeFormat.minutes(PracticeDetailView.seconds(activity) / 60)).font(.mono(13, .medium)).foregroundStyle(ROP.field)
                    if hasMore { OpenChevron(open: open) }
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .allowsHitTesting(hasMore)
            .accessibilityValue(hasMore ? (open ? "Open" : "Closed") : "")
            if open {
                VStack(alignment: .leading, spacing: 10) {
                    PlanWords(description: activity.description, focus: activity.coachingPoints)
                    PlanSteps(items: activity.checklistItems)
                    if !activity.equipmentNames.isEmpty { TagChips(names: activity.equipmentNames) }
                    if activity.isBlock {
                        ForEach(Array(activity.liveStations.enumerated()), id: \.element.id) { i, st in
                            PlanStationRow(station: st, number: i + 1, changer: changer)
                        }
                    } else {
                        LeadControl(name: activity.leader?.nilIfBlank, target: .activity(activity.id), changer: changer, needed: false)
                    }
                }
                .padding(.leading, 28)
            }
        }
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) { Rectangle().fill(ROP.border).frame(height: 0.5) }
    }
}
