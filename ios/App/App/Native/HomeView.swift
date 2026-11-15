import SwiftUI

// Home, matching the website's: anything live, notices that need an answer,
// This Week at a glance, Up Next with what to do about it, Development
// Pulse, then the next few practices.

@MainActor
final class HomeModel: ObservableObject {
    @Published var notices: [AppNotice] = []
    @Published var absences: [String: Int] = [:]
    @Published var pulseTeam: Team?
    @Published var pulse: PulseResult?
    @Published var pulseCanManage = false
    @Published var busyNotice: String?
    @Published var noticeError: (id: String, message: String)?

    func load(_ store: AppStore, next: Practice?) async {
        async let n = store.loadNotices()
        async let a = loadAbsences(store)
        async let p: Void = loadPulse(store, next: next)
        notices = await n
        absences = await a
        _ = await p
    }

    private func loadAbsences(_ store: AppStore) async -> [String: Int] {
        let ids = store.upcoming.prefix(20).map(\.id)
        guard !ids.isEmpty, let api = try? await store.api() else { return [:] }
        struct Row: Decodable { let practiceId: String }
        let rows: [Row] = (try? await api.select("planned_absences", [
            "select": "practice_id", "practice_id": "in.(\(ids.joined(separator: ",")))"])) ?? []
        return rows.reduce(into: [:]) { $0[$1.practiceId, default: 0] += 1 }
    }

    private func loadPulse(_ store: AppStore, next: Practice?) async {
        let headTeams = store.data.teams.filter { store.isHeadCoach(teamId: $0.id) }
        let nextIsMine = next.map { store.isHeadCoach(teamId: $0.teamId) } ?? false
        guard let team = nextIsMine ? store.team(next!.teamId) : headTeams.first else {
            pulseTeam = nil; pulse = nil; return
        }
        if pulseTeam?.id != team.id { pulse = nil }
        pulseTeam = team
        pulseCanManage = true
        guard let api = try? await store.api(),
              let report: PulseReport = try? await api.rpc("get_team_goal_report", ["p_team_id": team.id]) else { return }
        let practice = nextIsMine ? next : nil
        var acts: [PulseActivity] = []
        if let practice, store.liveSession(for: practice.id) == nil {
            acts = (try? await api.select("practice_activities", [
                "select": PulseActivity.select, "practice_id": "eq.\(practice.id)", "archived_at": "is.null"])) ?? []
        }
        let lib = store.data.library
        let sport = team.sport ?? "General"
        let hasCats = lib.categories.contains { $0.sport == team.sport }
        let allTagged = !lib.drills.contains { $0.sport == sport && $0.skillTagIds.isEmpty }
        pulse = PulseEngine.resolve(team: team, report: report,
                                    nextPractice: store.liveSession(for: practice?.id ?? "") == nil ? practice : nil,
                                    nextActivities: acts, hasCategories: hasCats, allDrillsTagged: allTagged,
                                    drills: Dictionary(lib.drills.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }),
                                    tags: Dictionary(lib.tags.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }))
    }

    func respond(_ notice: AppNotice, primary: Bool, store: AppStore) async -> NoticeTarget? {
        busyNotice = notice.id
        defer { busyNotice = nil }
        do {
            try await store.respond(to: notice, primary: primary)
            notices.removeAll { $0.id == notice.id }
            return primary ? notice.primaryTarget : notice.secondaryTarget
        } catch {
            noticeError = (notice.id, noticeErrorMessage(error))
            return nil
        }
    }
}

extension AppStore {
    /// Owner or head coach: the website's isHeadCoach.
    func isHeadCoach(teamId: String) -> Bool {
        if team(teamId)?.ownerUserId?.lowercased() == userId { return true }
        return staff(of: teamId).contains { $0.userId?.lowercased() == userId && $0.role == "head_coach" }
    }

    /// Upcoming, minus anything live right now (that has its own card).
    var upcomingNotLive: [Practice] { upcoming.filter { liveSession(for: $0.id) == nil } }
}

struct HomeView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var live: LivePresenter
    @Binding var tab: AppTab
    @StateObject private var model = HomeModel()
    @State private var openPractice: Practice?
    @State private var glanceDay: Date?
    @State private var builder: BuilderRoute?
    @State private var markingOut = false

    var body: some View {
        let agenda = Array(store.upcomingNotLive.prefix(4))
        let next = agenda.first
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(greeting)
                    .font(.condensed(26, .black))
                    .foregroundStyle(ROP.ink)
                OfflineBanner(store: store)
                ForEach(store.liveNow, id: \.session.id) { item in
                    LiveNowCard(store: store, live: live, session: item.session, practice: item.practice)
                }
                ForEach(model.notices) { notice in
                    NoticeCard(notice: notice, busy: model.busyNotice == notice.id,
                               error: model.noticeError?.id == notice.id ? model.noticeError?.message : nil) { primary in
                        Task {
                            if let target = await model.respond(notice, primary: primary, store: store) { go(target) }
                        }
                    }
                }
                if !store.data.teams.isEmpty {
                    WeekGlance(store: store) { glanceDay = $0 }
                }
                if let next {
                    UpNextCard(store: store, live: live, practice: next, out: model.absences[next.id] ?? 0,
                               onOpen: { openPractice = $0 }, onPlan: { builder = BuilderRoute(practiceId: $0.id) })
                } else if store.data.loadedAt != nil, store.liveNow.isEmpty {
                    Card {
                        EmptyState(icon: "calendar.badge.clock", title: store.data.teams.isEmpty ? "Set up your practice schedule" : "Nothing on the schedule",
                                   message: store.data.teams.isEmpty ? "You're not on a team yet. When a head coach adds you, their team shows up here."
                                                                     : "Practices you schedule show up here.")
                    }
                }
                if let team = model.pulseTeam {
                    DevelopmentPulseCard(team: team, result: model.pulse, canManage: model.pulseCanManage,
                                         isLiveNow: store.liveNow.contains { $0.practice.teamId == team.id }) { id in
                        builder = BuilderRoute(practiceId: id)
                    }
                }
                if agenda.count > 1 {
                    HStack {
                        SectionLabel("Upcoming practices")
                        Spacer()
                        Button("My schedule") { tab = .schedule }
                            .font(.condensed(14, .bold)).tint(ROP.field)
                    }
                    .padding(.top, 4)
                    VStack(spacing: 8) {
                        ForEach(agenda.dropFirst()) { p in
                            NavigationLink(value: p) { PracticeRow(store: store, practice: p, out: model.absences[p.id] ?? 0) }.buttonStyle(.plain)
                        }
                    }
                }
                if !store.data.teams.isEmpty {
                    HStack(spacing: 8) {
                        if store.data.teams.contains(where: { store.canPlan(teamId: $0.id) }) {
                            Button { builder = BuilderRoute() } label: { Label("Practice", systemImage: "plus") }
                                .buttonStyle(.ropOutline)
                        }
                        Button("Player Out") { markingOut = true }
                            .buttonStyle(ROPButtonStyle(kind: .ghost))
                    }
                    .padding(.top, 6)
                }
                if let error = store.errorMessage, store.data.loadedAt == nil {
                    Card { EmptyState(icon: "wifi.exclamationmark", title: "Can't load", message: error) }
                }
            }
            .padding(16)
        }
        .background(ROP.canvas)
        .navigationTitle("Home")
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(for: Practice.self) { PracticeDetailView(store: store, live: live, practice: $0) }
        .navigationDestination(item: $openPractice) { PracticeDetailView(store: store, live: live, practice: $0) }
        .sheet(item: Binding(get: { glanceDay.map(DayKey.init) }, set: { glanceDay = $0?.date })) { key in
            DaySheet(store: store, day: key.date) { p in
                glanceDay = nil
                openPractice = p
            }
            .presentationDetents([.medium, .large])
        }
        .fullScreenCover(item: $builder) { BuilderView(store: store, route: $0) }
        .sheet(isPresented: $markingOut) {
            AbsencePicker(store: store, mode: .forPlayer(nil)) { Task { await model.load(store, next: store.upcomingNotLive.first) } }
        }
        .refreshable {
            await store.refresh()
            await model.load(store, next: store.upcomingNotLive.first)
        }
        .task(id: store.data.loadedAt) { await model.load(store, next: store.upcomingNotLive.first) }
        .onReceive(PushRouter.shared.$pending.compactMap { $0 }) { route in
            switch route {
            case .practice(let id):
                PushRouter.shared.pending = nil
                Task {
                    if store.data.practices.first(where: { $0.id == id }) == nil { await store.refresh() }
                    if let p = store.data.practices.first(where: { $0.id == id }) { openPractice = p }
                }
            case .plan(let id):
                PushRouter.shared.pending = nil
                builder = BuilderRoute(practiceId: id)
            default: break
            }
        }
        .overlay { if store.data.loadedAt == nil && store.isLoading { ProgressView() } }
    }

    private func go(_ target: NoticeTarget) {
        switch target {
        case .practice(let id):
            if let p = store.data.practices.first(where: { $0.id == id }) { openPractice = p }
        case .planStation(let id, _):
            builder = BuilderRoute(practiceId: id)
        case .team:
            tab = .teams
        }
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        let part = hour < 12 ? "Good morning" : (hour < 17 ? "Good afternoon" : "Good evening")
        if let first = store.data.profile?.firstName, !first.isEmpty { return "\(part), \(first)" }
        return part
    }
}

private struct DayKey: Identifiable {
    let date: Date
    var id: Date { date }
}

// MARK: - Notices

private struct NoticeCard: View {
    let notice: AppNotice
    let busy: Bool
    let error: String?
    var onTap: (Bool) -> Void

    var body: some View {
        Card {
            Text(notice.message).font(.barlow(15)).foregroundStyle(ROP.ink).fixedSize(horizontal: false, vertical: true)
            if let error { Text(error).font(.barlow(13)).foregroundStyle(ROP.caution) }
            HStack(spacing: 8) {
                Button(busy ? "…" : notice.primary) { onTap(true) }.buttonStyle(ROPButtonStyle(kind: .primary))
                if let s = notice.secondary {
                    Button(s) { onTap(false) }.buttonStyle(ROPButtonStyle(kind: .ghost))
                }
            }
            .disabled(busy)
        }
    }
}

// MARK: - This Week

/// Today and the six days after it (the website shows the Sun–Sat calendar
/// week, which on a Saturday has nothing ahead; on a phone the point is
/// what's coming). One dot per practice in its team color: filled when
/// planned, hollow when not, grey if cancelled.
private struct WeekGlance: View {
    @ObservedObject var store: AppStore
    var onPick: (Date) -> Void

    var body: some View {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let days = (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: today) }
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("Next 7 days")
            HStack(spacing: 4) {
                ForEach(days, id: \.self) { day in
                    let ps = store.practices(on: day)
                    let isToday = cal.isDate(day, inSameDayAs: today)
                    Button { onPick(day) } label: {
                        VStack(spacing: 3) {
                            Text(day.formatted(.dateTime.weekday(.abbreviated)).uppercased())
                                .font(.condensed(10, .bold)).tracking(0.5).foregroundStyle(ROP.textDim)
                            Text("\(cal.component(.day, from: day))").font(.barlow(14, .semibold)).foregroundStyle(ROP.ink)
                            HStack(spacing: 2) {
                                ForEach(ps.prefix(2)) { p in dot(p) }
                                if ps.count > 2 { Text("+\(ps.count - 2)").font(.barlow(8, .semibold)).foregroundStyle(ROP.textDim) }
                            }
                            .frame(height: 7)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(isToday ? ROP.surfaceSoft : .clear, in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(isToday ? ROP.border : .clear, lineWidth: 1))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(day.formatted(.dateTime.weekday(.wide).month().day())), \(ps.count) \(ps.count == 1 ? "practice" : "practices")")
                }
            }
        }
    }

    private func dot(_ p: Practice) -> some View {
        let color = Color(hexString: store.team(p.teamId)?.colorPrimary) ?? ROP.field
        let cancelled = p.status == "cancelled"
        let planned = store.activityCount(p.id) > 0
        return Circle()
            .fill(planned && !cancelled ? color : .clear)
            .overlay(Circle().stroke(cancelled ? ROP.textDim : color, lineWidth: 1.3))
            .frame(width: 6, height: 6)
            .opacity(cancelled ? 0.5 : 1)
    }
}

extension AppStore {
    /// Practices on a calendar day (in each team's own time zone), by time.
    func practices(on day: Date) -> [Practice] {
        let local = Calendar.current.dateComponents([.year, .month, .day], from: day)
        return data.practices.filter { p in
            guard let d = p.date else { return false }
            var cal = Calendar.current
            cal.timeZone = team(p.teamId)?.timeZone ?? .current
            let c = cal.dateComponents([.year, .month, .day], from: d)
            return c.year == local.year && c.month == local.month && c.day == local.day
        }
        .sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
    }
}

private struct DaySheet: View {
    @ObservedObject var store: AppStore
    let day: Date
    var onPick: (Practice) -> Void

    var body: some View {
        let ps = store.practices(on: day)
        NavigationStack {
            ScrollView {
                VStack(spacing: 8) {
                    if ps.isEmpty {
                        EmptyState(icon: "calendar", title: "No practices", message: "Nothing is scheduled this day.")
                    }
                    ForEach(ps) { p in
                        Button { onPick(p) } label: { PracticeRow(store: store, practice: p) }.buttonStyle(.plain)
                    }
                }
                .padding(16)
            }
            .background(ROP.canvas)
            .navigationTitle(day.formatted(.dateTime.weekday(.wide).month().day()))
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

// MARK: - Up Next

private struct UpNextCard: View {
    @ObservedObject var store: AppStore
    @ObservedObject var live: LivePresenter
    let practice: Practice
    let out: Int
    var onOpen: (Practice) -> Void
    var onPlan: (Practice) -> Void
    @State private var starting = false
    @State private var confirmEarly = false
    @State private var startError: String?

    var body: some View {
        let team = store.team(practice.teamId)
        let tz = team?.timeZone ?? .current
        let planned = store.activityCount(practice.id) > 0
        let cancelled = practice.status == "cancelled"
        let soon = practice.date.map { $0.timeIntervalSinceNow <= 2 * 3600 } ?? true
        let players = store.players(of: practice.teamId).count
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("Up next")
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    if let c = Color(hexString: team?.colorPrimary) {
                        Circle().fill(planned ? c : .clear).overlay(Circle().stroke(c, lineWidth: 1.5)).frame(width: 10, height: 10)
                    }
                    if let date = practice.date {
                        Text("\(PracticeFormat.day(date, in: tz)) · \(PracticeFormat.time(date, in: tz))" + (cancelled ? " · Cancelled" : ""))
                            .font(.condensed(13, .bold)).tracking(0.8).textCase(.uppercase).foregroundStyle(ROP.textDim)
                    }
                }
                Text(team?.name ?? "Practice").font(.condensed(28, .black)).foregroundStyle(cancelled ? ROP.textDim : ROP.ink)
                    .strikethrough(cancelled)
                Text(details(players: players)).font(.barlow(14)).foregroundStyle(ROP.textMuted)
                PlanStatusChip(count: store.activityCount(practice.id), minutes: practice.scheduledDurationMinutes)
                if cancelled {
                    Button("View practice") { onOpen(practice) }.buttonStyle(.ropOutline)
                } else if !planned {
                    if store.canPlan(teamId: practice.teamId) {
                        Button("Plan practice") { onPlan(practice) }.buttonStyle(.ropPrimary)
                    } else {
                        Text("Not planned yet")
                            .font(.barlow(14, .semibold)).foregroundStyle(ROP.textDim)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .overlay(RoundedRectangle(cornerRadius: ROP.radiusMedium).stroke(ROP.border, style: StrokeStyle(lineWidth: 1.5, dash: [5])))
                    }
                } else {
                    HStack(spacing: 8) {
                        Button("Review plan") { onOpen(practice) }.buttonStyle(.ropOutline)
                        if store.canRun(teamId: practice.teamId) {
                            Button(starting ? "Starting…" : "Start practice") {
                                if soon { start() } else { confirmEarly = true }
                            }
                            .buttonStyle(.ropPrimary)
                            .disabled(starting)
                        }
                    }
                }
                if let startError { Text(startError).font(.barlow(13)).foregroundStyle(ROP.danger) }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ROP.surface, in: RoundedRectangle(cornerRadius: ROP.radiusLarge))
            .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).stroke(soon && !cancelled ? ROP.field : ROP.border, lineWidth: soon && !cancelled ? 2 : 1))
            .contentShape(Rectangle())
            .onTapGesture { onOpen(practice) }
        }
        .confirmationDialog("This practice isn't until \(practice.date.map { "\(PracticeFormat.day($0, in: tz)) at \(PracticeFormat.time($0, in: tz))" } ?? "later").",
                            isPresented: $confirmEarly, titleVisibility: .visible) {
            Button("Start it now") { start() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Starting now runs this scheduled practice early.")
        }
    }

    private func details(players: Int) -> String {
        var parts = [practice.locationNameSnapshot.flatMap { $0.isEmpty ? nil : $0 } ?? "Location TBD"]
        if players > 0 { parts.append("\(max(0, players - out)) of \(players) expected") }
        return parts.joined(separator: " · ")
    }

    private func start() {
        starting = true
        startError = nil
        Task {
            do { try await live.start(practice: practice, store: store) }
            catch { startError = error.localizedDescription }
            starting = false
        }
    }
}

extension AppStore {
    /// Who can plan a practice (the website's canPlanTeamInMode, coach
    /// mode): the owner, a head coach, or an assistant the head coach lets
    /// build practices. Without the delegate flag loaded, assistants count
    /// as not allowed; the server is the real check either way.
    func canPlan(teamId: String) -> Bool {
        if isHeadCoach(teamId: teamId) { return true }
        return staff(of: teamId).contains { $0.userId?.lowercased() == userId && $0.canBuildPractices == true }
    }
}

// MARK: - Shared rows

struct OfflineBanner: View {
    @ObservedObject var store: AppStore
    var body: some View {
        if store.offline, let when = store.data.loadedAt {
            HStack(spacing: 8) {
                Image(systemName: "wifi.slash")
                Text("Offline. Showing what was saved \(when.formatted(.relative(presentation: .named))).")
            }
            .font(.barlow(14, .medium))
            .foregroundStyle(ROP.caution)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ROP.cautionTint, in: RoundedRectangle(cornerRadius: ROP.radiusMedium))
        }
    }
}

private struct LiveNowCard: View {
    @ObservedObject var store: AppStore
    @ObservedObject var live: LivePresenter
    let session: LiveSessionSummary
    let practice: Practice
    @State private var opening = false

    var body: some View {
        let team = store.team(practice.teamId)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle().fill(session.inSetup ? Color(hex: 0xF59E3A) : Color(hex: 0x74C69D)).frame(width: 9, height: 9)
                Text(session.inSetup ? "SETTING UP" : "LIVE NOW").font(.condensed(14, .black)).tracking(1.6)
                Spacer()
                Text(team?.name ?? "").font(.barlow(14, .medium)).opacity(0.85).lineLimit(1)
            }
            Text(PracticeFormat.title(practice)).font(.condensed(26, .black)).lineLimit(2)
            Button {
                opening = true
                Task {
                    await live.open(session: session, practice: practice, store: store)
                    opening = false
                }
            } label: {
                Text(opening ? "Opening…" : (session.inSetup ? "Continue setup"
                      : (session.controllerUserId.lowercased() == store.userId ? "Open live screen" : "Join practice")))
                    .font(.condensed(17, .bold)).tracking(0.9).textCase(.uppercase)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .foregroundStyle(Color(hex: 0x0A1D15))
                    .background(.white, in: RoundedRectangle(cornerRadius: ROP.radiusMedium))
            }
            .disabled(opening)
        }
        .foregroundStyle(.white)
        .padding(16)
        .background(ROP.buttonFill, in: RoundedRectangle(cornerRadius: ROP.radiusLarge))
    }
}

struct PlanStatusChip: View {
    let count: Int
    let minutes: Int?
    var body: some View {
        let planned = count > 0
        HStack(spacing: 6) {
            Image(systemName: planned ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
            Text(planned ? "\(count) \(count == 1 ? "activity" : "activities")" + (minutes.map { " · \(PracticeFormat.minutes($0))" } ?? "")
                         : "Not planned yet")
        }
        .font(.condensed(14, .bold))
        .foregroundStyle(planned ? ROP.field : ROP.caution)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(planned ? ROP.fieldTint : ROP.cautionTint, in: Capsule())
    }
}

struct PracticeRow: View {
    @ObservedObject var store: AppStore
    let practice: Practice
    var showPlanStatus = true
    var out = 0

    var body: some View {
        let team = store.team(practice.teamId)
        let tz = team?.timeZone ?? .current
        let planned = store.activityCount(practice.id) > 0
        HStack(spacing: 12) {
            if let team { TeamBadge(team: team) }
            VStack(alignment: .leading, spacing: 2) {
                Text(team?.name ?? "Team").font(.condensed(18, .bold)).foregroundStyle(ROP.ink).lineLimit(1)
                Text(subtitle(tz: tz, planned: planned)).font(.barlow(14)).foregroundStyle(ROP.textMuted).lineLimit(2)
            }
            Spacer(minLength: 8)
            if store.liveSession(for: practice.id) != nil {
                Text("LIVE").font(.condensed(13, .black)).tracking(1.2).foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 3).background(ROP.buttonFill, in: Capsule())
            } else if practice.isCompleted {
                Image(systemName: "checkmark.circle").foregroundStyle(ROP.textDim).accessibilityLabel("Completed")
            } else if showPlanStatus && !planned && !practice.isCancelled {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(ROP.caution).accessibilityLabel("Not planned yet")
            }
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(ROP.textDim)
        }
        .padding(12)
        .background(ROP.surface, in: RoundedRectangle(cornerRadius: ROP.radiusLarge))
        .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).stroke(ROP.border, lineWidth: 1))
        .contentShape(Rectangle())
    }

    private func subtitle(tz: TimeZone, planned: Bool) -> String {
        var parts: [String] = []
        if let date = practice.date { parts.append("\(PracticeFormat.day(date, in: tz)) · \(PracticeFormat.time(date, in: tz))") }
        else { parts.append("No date") }
        if let place = practice.locationNameSnapshot, !place.isEmpty { parts.append(place) }
        if practice.status == "cancelled" { parts.append("Cancelled") }
        else if showPlanStatus && !planned && !practice.isCompleted && !practice.isCancelled { parts.append("Needs plan") }
        if out > 0 { parts.append("\(out) out") }
        return parts.joined(separator: " · ")
    }
}
