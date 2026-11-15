import SwiftUI

// Schedule: every practice across my teams, upcoming or past, with a team
// filter when there's more than one team.
struct ScheduleView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var live: LivePresenter
    @State private var teamFilter: String?
    @State private var showPast = false
    @State private var builder: BuilderRoute?

    private var practices: [Practice] {
        (showPast ? store.past : store.upcoming).filter { teamFilter == nil || $0.teamId == teamFilter }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                OfflineBanner(store: store)
                Picker("Show", selection: $showPast) {
                    Text("Upcoming").tag(false)
                    Text("History").tag(true)
                }
                .pickerStyle(.segmented)
                if store.data.teams.count > 1 { teamChips }
                if practices.isEmpty {
                    Card { EmptyState(icon: "calendar", title: showPast ? "No past practices" : "Nothing scheduled") }
                }
                ForEach(groupedByDay, id: \.title) { group in
                    SectionLabel(group.title).padding(.top, 6)
                    VStack(spacing: 8) {
                        ForEach(group.items) { p in
                            NavigationLink(value: p) { PracticeRow(store: store, practice: p, showPlanStatus: !showPast) }
                                .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(ROP.canvas)
        .navigationTitle("Schedule")
        .toolbar {
            if store.data.teams.contains(where: { store.canPlan(teamId: $0.id) }) {
                ToolbarItem(placement: .primaryAction) {
                    Button { builder = BuilderRoute(teamId: teamFilter) } label: { Label("New practice", systemImage: "plus") }
                }
            }
        }
        .fullScreenCover(item: $builder) { BuilderView(store: store, route: $0) }
        .navigationDestination(for: Practice.self) { PracticeDetailView(store: store, live: live, practice: $0) }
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
                .background(selected ? ROP.buttonFill : ROP.surface, in: Capsule())
                .overlay(Capsule().stroke(selected ? .clear : ROP.border, lineWidth: 1))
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
    let practice: Practice
    @State private var plan: [PlanActivity]?
    @State private var loadFailed = false
    @State private var opening = false
    @State private var startError: String?
    @State private var builder: BuilderRoute?

    var body: some View {
        let team = store.team(practice.teamId)
        let tz = team?.timeZone ?? .current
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
                } else if !practice.isCompleted, store.canRun(teamId: practice.teamId) {
                    Button(opening ? "Starting…" : "Start Practice") {
                        opening = true
                        Task {
                            do { try await live.start(practice: practice, store: store) }
                            catch { startError = error.localizedDescription }
                            opening = false
                        }
                    }
                    .buttonStyle(.ropPrimary)
                    .disabled(opening)
                }
                SectionLabel("Plan").padding(.top, 4)
                if let plan {
                    if plan.isEmpty {
                        Card { EmptyState(icon: "list.bullet.clipboard", title: "Not planned yet") }
                    }
                    ForEach(Array(timeline(plan, start: practice.date).enumerated()), id: \.element.activity.id) { i, item in
                        ActivityCard(number: i + 1, activity: item.activity, startsAt: item.start, timeZone: tz)
                    }
                } else if loadFailed {
                    Card { EmptyState(icon: "wifi.exclamationmark", title: "Couldn't load the plan", message: "Pull to try again.") }
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(30)
                }
            }
            .padding(16)
        }
        .background(ROP.canvas)
        .navigationTitle(PracticeFormat.title(practice))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !practice.isCompleted, store.canPlan(teamId: practice.teamId) {
                ToolbarItem(placement: .primaryAction) {
                    Button(plan?.isEmpty == false ? "Edit" : "Plan") { builder = BuilderRoute(practiceId: practice.id) }
                }
            }
        }
        .fullScreenCover(item: $builder, onDismiss: { Task { await loadPlan() } }) { BuilderView(store: store, route: $0) }
        .task { await loadPlan() }
        .refreshable { await loadPlan() }
        .alert("Couldn't start the practice", isPresented: Binding(get: { startError != nil }, set: { if !$0 { startError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(startError ?? "") }
        // Live sync reloaded the store (someone edited something): reload the plan too.
        .onChange(of: store.data.loadedAt) { _, _ in Task { await loadPlan() } }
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

    private var kind: String {
        switch activity.type {
        case "station_block": return "Stations"
        case "scrimmage": return "Scrimmage"
        case "checklist": return "Checklist"
        case "break": return "Break"
        default: return "Drill"
        }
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
                    Text(leader).font(.barlow(13)).foregroundStyle(ROP.textMuted).lineLimit(1)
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
            if activity.isBlock {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(activity.liveStations) { st in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "circle.grid.2x2").font(.caption).foregroundStyle(ROP.fieldAccent)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(st.name ?? "Station").font(.barlow(15, .semibold)).foregroundStyle(ROP.ink)
                                let who = st.coach?.full.isEmpty == false ? st.coach!.full : st.helperName
                                if let who, !who.isEmpty { Text(who).font(.barlow(13)).foregroundStyle(ROP.textMuted) }
                            }
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
    }
}
