import SwiftUI

// Schedule: every practice across my teams, upcoming or past, with a team
// filter when there's more than one team.
struct ScheduleView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var live: LivePresenter

    var body: some View {
        ScheduleList(store: store, live: live)
            .navigationTitle("Schedule")
            .screenHeader { ScreenHeader(title: "Schedule") { EmptyView() } }
            .navigationDestination(for: Practice.self) { PracticeDetailView(store: store, live: live, practice: $0) }
    }
}

/// The list itself: the Schedule tab shows every team, a team's Schedule tab
/// just its own (teamId).
struct ScheduleList: View {
    @ObservedObject var store: AppStore
    @ObservedObject var live: LivePresenter
    var teamId: String?
    @State private var teamFilter: String?
    private enum Show { case upcoming, month, history }
    @State private var show = Show.upcoming
    @State private var day: DayKey?
    @State private var openPractice: Practice?
    private var showPast: Bool { show == .history }
    @State private var builder: BuilderRoute?
    @State private var settingUpSeries = false

    private var team: String? { teamId ?? teamFilter }
    private var canPlan: Bool {
        if let teamId { return store.canPlan(teamId: teamId) }
        return store.data.teams.contains { store.canPlan(teamId: $0.id) }
    }
    private var practices: [Practice] {
        (showPast ? store.past : store.upcoming).filter { team == nil || $0.teamId == team }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                OfflineBanner(store: store)
                if canPlan {
                    HStack(spacing: 8) {
                        Button("+ Practice") { builder = BuilderRoute(teamId: team) }.buttonStyle(.ropPrimary)
                        Button("+ Series") { settingUpSeries = true }.buttonStyle(.ropOutline)
                    }
                }
                ROPSegmented(items: [(.upcoming, "Upcoming"), (.month, "Month"), (.history, "History")], selection: $show)
                if teamId == nil && store.data.teams.count > 1 { teamChips }
                if show == .month {
                    MonthCalendar(store: store, teamId: team) { day = DayKey(date: $0) }
                } else if practices.isEmpty {
                    Card {
                        EmptyState(icon: "calendar", title: showPast ? "No past practices" : "Nothing scheduled",
                                   message: !showPast && canPlan ? "Plan a practice so your team knows when and where to show up." : nil)
                    }
                }
                if show != .month { ForEach(groupedByDay, id: \.title) { group in
                    SectionLabel(group.title).padding(.top, 6)
                    VStack(spacing: 8) {
                        ForEach(group.items) { p in
                            NavigationLink(value: p) { PracticeRow(store: store, practice: p, inTeam: teamId != nil) }
                                .buttonStyle(.plain)
                                .openRow(.practice, teamId == nil ? p.id : "")
                        }
                    }
                } }
            }
            .padding(16)
        }
        .background(ROP.canvas)
        .fullScreenCover(item: $builder) { PlanScreen(store: store, route: $0) }
        .sheet(item: $day) { key in
            DaySheet(store: store, day: key.date, practices: store.practicesByDay(teamId: team)[AppStore.dayKey(key.date, .current)] ?? []) { p in
                day = nil
                openPractice = p
            }
            .presentationDetents([.medium, .large])
        }
        .navigationDestination(item: $openPractice) { PracticeDetailView(store: store, live: live, practice: $0) }
        .sheet(isPresented: $settingUpSeries) { SeriesWizard(store: store, presetTeamId: team) }
        .refreshable { await store.refresh() }
    }

    private var teamChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("All teams", selected: teamFilter == nil) { teamFilter = nil }
                ForEach(store.data.teams) { t in
                    chip(t.name, selected: teamFilter == t.id) { teamFilter = t.id }
                }
            }
        }
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.condensed(15, .bold))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .foregroundStyle(selected ? .white : ROP.inkSoft)
                .background(selected ? ROP.buttonFill : ROP.surface, in: RoundedRectangle(cornerRadius: ROP.radiusMedium))
                .overlay(RoundedRectangle(cornerRadius: ROP.radiusMedium).stroke(selected ? .clear : ROP.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Month headings ("November 2026"); upcoming soonest first, history newest first.
    private var groupedByDay: [(title: String, items: [Practice])] {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMMMyyyy")
        var order: [String] = []
        var groups: [String: [Practice]] = [:]
        for p in practices {
            let tz = store.team(p.teamId)?.timeZone ?? .current
            f.timeZone = tz
            let key = p.date.map { f.string(from: $0) } ?? "No date"
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(p)
        }
        return order.map { ($0, groups[$0]!) }
    }
}

// One practice: when and where, then the plan, read-only for now (editing
// arrives with planning, phase 4). Start Practice opens Practice Setup.
struct PracticeDetailView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var live: LivePresenter
    private let opened: Practice
    @State private var plan: [PlanActivity]?
    @State private var loadFailed = false
    @State private var opening = false
    @State private var startError: String?
    @State private var builder: BuilderRoute?
    @State private var out = KnownAbsences()
    @State private var markingOut: AbsenceMode?
    @State private var confirmCancel = false
    @State private var actionError: String?
    @State private var hasMyStation = false
    @Environment(\.dismiss) private var dismiss

    init(store: AppStore, live: LivePresenter, practice: Practice) {
        self.store = store
        self.live = live
        opened = practice
    }

    /// The store's copy, so an edit, cancel or restore shows right away.
    private var practice: Practice { store.data.practices.first { $0.id == opened.id } ?? opened }

    var body: some View {
        let team = store.team(practice.teamId)
        let tz = team?.timeZone ?? .current
        let standing = store.standing(practice)
        let past = standing == .notRun || standing == .nothing
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Card(padding: 16) {
                    HStack(spacing: 12) {
                        if let team { TeamBadge(team: team, size: 44) }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(team?.name ?? "Team").font(.condensed(22, .black)).foregroundStyle(ROP.ink)
                            if let date = practice.date {
                                Text("\(PracticeFormat.day(date, in: tz)) · \(PracticeFormat.time(date, in: tz))")
                                    .font(.barlow(15)).foregroundStyle(ROP.textMuted)
                            }
                        }
                    }
                    if let place = practice.locationNameSnapshot, !place.isEmpty {
                        Label(place, systemImage: "mappin.and.ellipse").font(.barlow(14)).foregroundStyle(ROP.textMuted)
                    }
                    if let plan, !plan.isEmpty {
                        let total = plan.reduce(0) { $0 + Self.seconds($1) } / 60
                        Label("\(plan.count) \(plan.count == 1 ? "activity" : "activities") · \(PracticeFormat.minutes(total))", systemImage: "clock")
                            .font(.barlow(14, .medium)).foregroundStyle(ROP.field)
                    }
                }
                if let session = store.liveSession(for: practice.id) {
                    Button(opening ? "Opening…" : (session.inSetup ? "Continue Practice Setup" : "Open live screen")) {
                        opening = true
                        Task {
                            await live.open(session: session, practice: practice, store: store)
                            opening = false
                        }
                    }
                    .buttonStyle(.ropPrimary)
                    .disabled(opening)
                } else if !practice.isCompleted, !practice.isCancelled, store.canRun(teamId: practice.teamId) {
                    Button(opening ? "Starting…" : "Start Practice") {
                        opening = true
                        Task {
                            do { try await live.start(practice: practice, store: store) }
                            catch { startError = error.localizedDescription }
                            opening = false
                        }
                    }
                    .buttonStyle(ROPButtonStyle(kind: past ? .outline : .primary))
                    .disabled(opening)
                }
                switch standing {
                case .completed: Label("Completed", systemImage: "checkmark.circle.fill").font(.barlow(15, .semibold)).foregroundStyle(ROP.field)
                case .notRun: Label("Planned, but it wasn\u{2019}t run", systemImage: "minus.circle").font(.barlow(15, .semibold)).foregroundStyle(ROP.textMuted)
                case .nothing: Label("This practice wasn\u{2019}t planned or run", systemImage: "circle.dashed").font(.barlow(15, .semibold)).foregroundStyle(ROP.textMuted)
                default: EmptyView()
                }
                if practice.isCancelled {
                    Label("Cancelled", systemImage: "xmark.circle").font(.barlow(15, .semibold)).foregroundStyle(ROP.danger)
                }
                if ahead {
                    Card {
                        AttendanceSummary(store: store, teamId: practice.teamId, out: out, free: freeCoaches,
                                          unstaffed: (plan ?? []).flatMap(\.liveStations).filter { $0.leader?.nilIfBlank == nil }.count) {
                            markingOut = .forPractice(practice)
                        }
                    }
                }
                if store.canManage(teamId: practice.teamId) && team?.isPaused != true && !practice.isCompleted && store.liveSession(for: practice.id) == nil {
                    if practice.isCancelled {
                        Button("Restore practice") {
                            Task {
                                do { try await store.restorePractice(practice) } catch { actionError = error.localizedDescription }
                            }
                        }
                        .buttonStyle(.ropOutline)
                    } else {
                        Button { confirmCancel = true } label: {
                            Text("Cancel practice").font(.condensed(17, .bold)).tracking(0.9).textCase(.uppercase)
                                .foregroundStyle(ROP.danger).frame(maxWidth: .infinity, minHeight: 44)
                        }
                    }
                }
                SectionLabel("Plan").padding(.top, 4)
                if let plan {
                    if plan.isEmpty {
                        Card { EmptyState(icon: "list.bullet.clipboard", title: past ? "No plan was made" : "Not planned yet") }
                    }
                    let gear = gearByArea(plan)
                    if !gear.isEmpty {
                        Card {
                            SectionLabel("Equipment needed", color: ROP.caution)
                            ForEach(gear, id: \.area) { g in
                                // Nothing has an area: the heading already says it all.
                                if gear.count > 1 || g.area != nil {
                                    Label(g.area ?? "No area set", systemImage: "mappin.and.ellipse")
                                        .font(.condensed(16, .bold)).foregroundStyle(g.area == nil ? ROP.textMuted : ROP.ink).padding(.top, 2)
                                }
                                TagChips(names: g.names)
                            }
                        }
                    }
                    ForEach(Array(timeline(plan, start: practice.date).enumerated()), id: \.element.activity.id) { i, item in
                        ActivityCard(number: i + 1, activity: item.activity, startsAt: item.start, timeZone: tz, ahead: ahead, away: awayNames)
                    }
                } else if loadFailed {
                    Card { EmptyState(icon: "wifi.exclamationmark", title: "Couldn't load the plan", message: "Pull to try again.") }
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(30)
                }
            }
            .padding(16)
            .readableWidth()
        }
        .background(ROP.canvas)
        .ropInlineTitle(PracticeFormat.title(practice))
        .openDetail(.practice, opened.id)
        .toolbar {
            if !practice.isCompleted, !practice.isCancelled, store.canPlan(teamId: practice.teamId) {
                ToolbarItem(placement: .primaryAction) {
                    Button(hasMyStation ? "Build My Station" : (plan?.isEmpty == false ? "Edit" : "Plan")) { builder = BuilderRoute(practiceId: practice.id) }
                }
            }
        }
        .fullScreenCover(item: $builder, onDismiss: { Task { await loadPlan() } }) { PlanScreen(store: store, route: $0) }
        .alert("Couldn't do that", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(actionError ?? "") }
        .ropConfirm("Cancel this practice?", isPresented: $confirmCancel, ownCancel: true) {
            Button(practice.seriesId != nil ? "Cancel this practice" : "Cancel practice", role: .destructive) { cancel(future: false) }
            if practice.seriesId != nil { Button("Cancel this & future", role: .destructive) { cancel(future: true) } }
            Button("Never mind", role: .cancel) {}
        } message: { Text("This marks the slot as cancelled. The plan stays saved.") }
        .sheet(item: $markingOut) { AbsencePicker(store: store, mode: $0) { Task { await loadOut() } } }
        .task { await loadPlan(); await loadOut() }
        .refreshable { await loadPlan(); await loadOut() }
        .alert("Couldn't start the practice", isPresented: Binding(get: { startError != nil }, set: { if !$0 { startError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(startError ?? "") }
        // Live sync reloaded the store (someone edited something): reload the plan too.
        .onChange(of: store.data.loadedAt) { _, _ in Task { await loadPlan() } }
    }

    private func cancel(future: Bool) {
        Task {
            do { try await store.cancelPractice(practice, future: future); dismiss() }
            catch { actionError = error.localizedDescription }
        }
    }

    private func loadOut() async { out = await store.knownAbsences(practiceId: practice.id) }

    /// Still to come, so what's missing can still be fixed.
    private var ahead: Bool {
        let s = store.standing(practice)
        return s != .notRun && s != .nothing && !practice.isCompleted && !practice.isCancelled && store.liveSession(for: practice.id) == nil
    }
    private var awayNames: Set<String> {
        Set(store.coaches(of: practice.teamId).filter { out.coaches?.contains($0.id) == true }.map(\.name))
    }
    /// Coming, and leading nothing yet. Only worth saying when something needs leading.
    private var freeCoaches: [StaffMember] {
        guard let plan, plan.contains(where: \.isBlock) else { return [] }
        let leading = Set(plan.flatMap { [$0.leader] + $0.liveStations.map(\.leader) }.compactMap { $0 })
        return store.coaches(of: practice.teamId).filter { out.coaches?.contains($0.id) != true && !leading.contains($0.name) }
    }

    private func loadPlan() async {
        do {
            let api = try await store.api()
            plan = try await api.select("practice_activities", [
                "select": PlanActivity.selectColumns, "practice_id": "eq.\(practice.id)", "archived_at": "is.null", "order": "position",
            ])
            loadFailed = false
        } catch {
            if plan == nil { loadFailed = true }
        }
        if let mine = try? await store.myStations(practiceId: practice.id) { hasMyStation = !mine.isEmpty }
    }

    static func seconds(_ a: PlanActivity) -> Int {
        if a.isBlock {
            let n = a.liveStations.count
            return n * a.stationSeconds + (a.rotates ? max(0, n - 1) * a.transitionSeconds : 0)
        }
        return (a.durationMinutes ?? 10) * 60
    }

    private func timeline(_ plan: [PlanActivity], start: Date?) -> [(activity: PlanActivity, start: Date?)] {
        var t = start
        return plan.map { a in
            defer { t = t?.addingTimeInterval(TimeInterval(Self.seconds(a))) }
            return (a, t)
        }
    }
}

private struct ActivityCard: View {
    let number: Int
    let activity: PlanActivity
    let startsAt: Date?
    let timeZone: TimeZone
    let ahead: Bool
    /// Coaches who have said they can't make it.
    let away: Set<String>

    private var kind: String {
        switch activity.type {
        case "station_block": return "Stations"
        case "scrimmage": return "Scrimmage"
        case "checklist": return "Checklist"
        case "benchmark": return "Benchmark"
        case "break": return "Break"
        default: return "Drill"
        }
    }

    private func equipmentLine(_ names: [String], size: CGFloat = 14) -> some View {
        (Text("Equipment: ").foregroundStyle(ROP.textDim) + Text(names.joined(separator: ", ")).foregroundStyle(ROP.inkSoft))
            .font(.barlow(size))
    }

    var body: some View {
        Card {
            HStack(alignment: .firstTextBaseline) {
                Text("\(number)").font(.mono(14, .medium)).foregroundStyle(ROP.textDim)
                Text(activity.name ?? kind).font(.condensed(20, .bold)).foregroundStyle(ROP.ink)
                Spacer()
                Text(PracticeFormat.minutes(PracticeDetailView.seconds(activity) / 60)).font(.mono(14, .medium)).foregroundStyle(ROP.field)
            }
            HStack(spacing: 6) {
                SectionLabel(kind, color: ROP.fieldAccent)
                if let startsAt {
                    Text("·").foregroundStyle(ROP.textDim)
                    Text(PracticeFormat.time(startsAt, in: timeZone)).font(.barlow(13, .medium)).monospacedDigit().foregroundStyle(ROP.textDim)
                }
                if let leader = activity.leader, !leader.isEmpty {
                    Text("·").foregroundStyle(ROP.textDim)
                    Text(away.contains(leader) ? "\(leader) is out" : leader)
                        .font(.barlow(13, away.contains(leader) ? .semibold : .regular)).foregroundStyle(away.contains(leader) ? ROP.caution : ROP.textMuted).lineLimit(1)
                }
                if let area = activity.sublocations?.name, !area.isEmpty {
                    Text("·").foregroundStyle(ROP.textDim)
                    Text(area).font(.barlow(13, .semibold)).foregroundStyle(ROP.fieldAccent).lineLimit(1)
                }
            }
            if let d = activity.description, !d.isEmpty {
                Text(d).font(.barlow(15)).foregroundStyle(ROP.inkSoft)
            }
            if let cp = activity.coachingPoints, !cp.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    SectionLabel("Coaching focus")
                    Text(cp).font(.barlow(15)).foregroundStyle(ROP.inkSoft)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(ROP.fieldTint, in: RoundedRectangle(cornerRadius: ROP.radiusMedium))
            }
            if !activity.checklistItems.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(activity.checklistItems.enumerated()), id: \.offset) { _, item in
                        Label(item, systemImage: "circle").font(.barlow(15)).foregroundStyle(ROP.inkSoft)
                            .labelStyle(ChecklistLabelStyle())
                    }
                }
            }
            if !activity.equipmentNames.isEmpty {
                equipmentLine(activity.equipmentNames)
            }
            if activity.isBlock {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(activity.liveStations) { st in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "circle.grid.2x2").font(.caption).foregroundStyle(ROP.fieldAccent)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(st.name ?? "Station").font(.barlow(15, .semibold)).foregroundStyle(ROP.ink)
                                let who = st.coach?.full.isEmpty == false ? st.coach!.full : st.helperName
                                let area = st.sublocations?.name ?? ""
                                if !area.isEmpty { Text(area).font(.barlow(13, .semibold)).foregroundStyle(ROP.fieldAccent) }
                                if ahead || who?.isEmpty == false { LeadLine(name: who?.nilIfBlank, size: 13, out: who.map(away.contains) ?? false) }
                                if !st.equipmentNames.isEmpty { equipmentLine(st.equipmentNames, size: 13) }
                            }
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
    }
}

/// A checklist step: a small hollow circle, then the text.
struct ChecklistLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            configuration.icon.font(.system(size: 9)).foregroundStyle(ROP.textDim)
            configuration.title
        }
    }
}
