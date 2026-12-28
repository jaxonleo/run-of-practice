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
        let headTeams = store.homeTeams.filter { store.isHeadCoach(teamId: $0.id) }
        let nextIsMine = next.map { store.isHeadCoach(teamId: $0.teamId) } ?? false
        // resolveDevelopmentPulseFocusTeamId: the next practice's team, else
        // the one that most recently finished a practice, else the first.
        var focus = nextIsMine ? store.team(next!.teamId) : headTeams.first
        if !nextIsMine, headTeams.count > 1, let recent = await mostRecentTeam(headTeams, store) { focus = recent }
        guard let team = focus else {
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

    private func mostRecentTeam(_ teams: [Team], _ store: AppStore) async -> Team? {
        struct Row: Decodable { let teamId: String; let lastCompletedAt: String? }
        guard let api = try? await store.api(),
              let rows: [Row] = try? await api.rpc("get_teams_recent_completed_session", ["p_team_ids": teams.map(\.id)]) else { return nil }
        let last = Dictionary(rows.map { ($0.teamId, Timestamp.parse($0.lastCompletedAt)) }, uniquingKeysWith: { a, _ in a })
        return teams.filter { (last[$0.id] ?? nil) != nil }.max { (last[$0.id] ?? nil)! < (last[$1.id] ?? nil)! }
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
    /// Home teams only.
    var upcomingNotLive: [Practice] {
        let ids = Set(homeTeams.map(\.id))
        return upcoming.filter { liveSession(for: $0.id) == nil && ids.contains($0.teamId) }
    }
}

struct HomeView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var auth: AuthModel
    @ObservedObject var live: LivePresenter
    @Binding var tab: AppTab
    /// Off when the iPad sidebar has Settings.
    let showsSettings: Bool
    @State private var width: CGFloat = 0
    @StateObject private var model = HomeModel()
    @State private var openPractice: Practice?
    @State private var glanceDay: Date?
    @State private var builder: BuilderRoute?
    @State private var markingOut = false
    @State private var showingSettings = false
    @State private var sendingFeedback = false
    @State private var showingFAQ = false
    @State private var settingUpSeries = false
    @State private var creatingTeam = false
    @State private var teamRoute: TeamRoute?
    @AppStorage private var gettingStartedHidden: Bool
    @AppStorage(ReminderAskCard.dismissedKey) private var reminderAskDismissed = false
    @State private var askReminders = false

    init(store: AppStore, auth: AuthModel, live: LivePresenter, tab: Binding<AppTab>, showsSettings: Bool = true) {
        self.showsSettings = showsSettings
        self.store = store
        self.auth = auth
        self.live = live
        _tab = tab
        _gettingStartedHidden = AppStorage(wrappedValue: false, GettingStarted.key(store.userId))
    }

    var body: some View {
        let agenda = Array(store.upcomingNotLive.prefix(4))
        let next = agenda.first
        ScrollView {
            Group {
                if Pad.isPad && width >= 860 { dashboard(agenda, next) } else { column(agenda, next) }
            }
            .padding(Pad.isPad ? 20 : 16)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .background(ROP.canvas)
        .navigationTitle("Home")
        .screenHeader { header }
        .navigationDestination(isPresented: $showingSettings) { SettingsView(store: store, auth: auth) }
        .navigationDestination(isPresented: $showingFAQ) { FAQView() }
        .navigationDestination(for: Team.self) { TeamDetailView(store: store, live: live, team: $0) }
        .navigationDestination(item: $teamRoute) { TeamDetailView(store: store, live: live, team: $0.team, tab: $0.tab, history: $0.history) }
        .sheet(isPresented: $sendingFeedback) { FeedbackSheet(store: store) }
        .sheet(isPresented: $settingUpSeries) { SeriesWizard(store: store, presetTeamId: nil) }
        .sheet(isPresented: $creatingTeam) { TeamEditor(store: store, team: nil) }
        .navigationDestination(for: Practice.self) { PracticeDetailView(store: store, live: live, practice: $0) }
        .navigationDestination(item: $openPractice) { PracticeDetailView(store: store, live: live, practice: $0) }
        .sheet(item: Binding(get: { glanceDay.map(DayKey.init) }, set: { glanceDay = $0?.date })) { key in
            DaySheet(store: store, day: key.date) { p in
                glanceDay = nil
                openPractice = p
            }
            .presentationDetents([.medium, .large])
        }
        .fullScreenCover(item: $builder) { PlanScreen(store: store, route: $0) }
        .sheet(isPresented: $markingOut) {
            AbsencePicker(store: store, mode: .forPlayer(nil)) { Task { await model.load(store, next: store.upcomingNotLive.first) } }
        }
        .refreshable {
            await store.refresh()
            await model.load(store, next: store.upcomingNotLive.first)
        }
        .task(id: store.data.loadedAt) { askReminders = await NotificationAsk.undecided() }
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

    /// iPhone, and a narrow iPad window.
    private func column(_ agenda: [Practice], _ next: Practice?) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            OfflineBanner(store: store)
            liveCards
            noticeCards
            reminderAsk(next)
            GettingStartedCard(store: store) { open($0) }
            if !store.homeTeams.isEmpty {
                YourTeams(store: store)
                WeekGlance(store: store) { glanceDay = $0 }
            }
            upNext(next)
            pulse
            upcoming(agenda)
            quickActions
            loadError
        }
        .readableWidth(720)
    }

    /// iPad: what needs doing on the left, the week and teams on the right.
    private func dashboard(_ agenda: [Practice], _ next: Practice?) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            OfflineBanner(store: store)
            liveCards
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 16) {
                    noticeCards
                    reminderAsk(next)
                    GettingStartedCard(store: store) { open($0) }
                    upNext(next)
                    pulse
                    loadError
                }
                .frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 16) {
                    quickActions
                    if !store.homeTeams.isEmpty {
                        Card { WeekGlance(store: store) { glanceDay = $0 } }
                    }
                    upcoming(agenda)
                    if !store.homeTeams.isEmpty { YourTeams(store: store, stacked: true) }
                }
                .frame(width: min(400, width * 0.38))
            }
        }
        .frame(maxWidth: 1180).frame(maxWidth: .infinity)
    }

    private var liveCards: some View {
        ForEach(store.liveNow, id: \.session.id) { item in
            LiveNowCard(store: store, live: live, session: item.session, practice: item.practice)
        }
    }

    private var noticeCards: some View {
        ForEach(model.notices) { notice in
            NoticeCard(notice: notice, busy: model.busyNotice == notice.id,
                       error: model.noticeError?.id == notice.id ? model.noticeError?.message : nil) { primary in
                Task {
                    if let target = await model.respond(notice, primary: primary, store: store) { go(target) }
                }
            }
        }
    }

    @ViewBuilder private func reminderAsk(_ next: Practice?) -> some View {
        if next != nil || !store.data.teams.isEmpty, askReminders, !reminderAskDismissed {
            ReminderAskCard { yes in
                guard yes else { reminderAskDismissed = true; return }
                Task { await NotificationAsk.ask(); askReminders = await NotificationAsk.undecided() }
            }
        }
    }

    @ViewBuilder private func upNext(_ next: Practice?) -> some View {
        if let next {
            UpNextCard(store: store, live: live, practice: next, out: model.absences[next.id] ?? 0,
                       onOpen: { openPractice = $0 }, onPlan: { builder = BuilderRoute(practiceId: $0.id) })
        } else if store.data.loadedAt != nil, store.liveNow.isEmpty, !store.data.teams.isEmpty || gettingStartedHidden {
            nothingScheduled
        }
    }

    @ViewBuilder private var pulse: some View {
        if let team = model.pulseTeam {
            DevelopmentPulseCard(team: team, result: model.pulse, canManage: model.pulseCanManage,
                                 isLiveNow: store.liveNow.contains { $0.practice.teamId == team.id },
                                 onPlan: { builder = BuilderRoute(practiceId: $0) }, onGoals: { teamRoute = TeamRoute(team: team, tab: .goals) })
        }
    }

    @ViewBuilder private func upcoming(_ agenda: [Practice]) -> some View {
        if agenda.count > 1 {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    SectionLabel("Upcoming practices")
                    Spacer()
                    Button("My schedule") { tab = .schedule }.buttonStyle(.ropSmallGhost)
                }
                .padding(.top, 4)
                VStack(spacing: 8) {
                    ForEach(agenda.dropFirst()) { p in
                        NavigationLink(value: p) { PracticeRow(store: store, practice: p, out: model.absences[p.id] ?? 0) }.buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder private var quickActions: some View {
        if !store.data.teams.isEmpty {
            HStack(spacing: 8) {
                if store.data.teams.contains(where: { store.canPlan(teamId: $0.id) }) {
                    Button("+ Practice") { builder = BuilderRoute() }.buttonStyle(.ropOutline)
                        .keyboardShortcut("n", modifiers: .command)
                }
                Button("Player Out") { markingOut = true }
                    .buttonStyle(ROPButtonStyle(kind: .ghost))
            }
            .padding(.top, 6)
        }
    }

    @ViewBuilder private var loadError: some View {
        if let error = store.errorMessage, store.data.loadedAt == nil {
            Card { EmptyState(icon: "wifi.exclamationmark", title: "Can't load", message: error) }
        }
    }

    private func open(_ step: GettingStartedCard.Step) {
        switch step {
        case .sample: live.startSample(sport: store.data.teams.first?.sport)
        case .team: creatingTeam = true
        case .players:
            if let t = store.data.teams.first(where: { store.canManage(teamId: $0.id) }) { teamRoute = TeamRoute(team: t, tab: .roster) }
        case .library: tab = .library
        case .schedule: tab = .schedule
        case .plan:
            let next = store.upcoming.first { store.activityCount($0.id) == 0 && !$0.isCancelled && store.canPlan(teamId: $0.teamId) }
            builder = BuilderRoute(practiceId: next?.id)
        }
    }

    private func go(_ target: NoticeTarget) {
        switch target {
        case .practice(let id):
            if let p = store.data.practices.first(where: { $0.id == id }) { openPractice = p }
        case .planStation(let id, let station):
            builder = BuilderRoute(practiceId: id, stationId: station)
        case .team:
            tab = .teams
        case .practiceHistory(let id):
            if let t = store.team(id) { teamRoute = TeamRoute(team: t, tab: .goals, history: true) }
        }
    }

    /// The website's greeting: the coach's name in green on its own line,
    /// with Help and Settings beside it.
    private var header: some View {
        let hour = Calendar.current.component(.hour, from: Date())
        let part = hour < 12 ? "Good morning" : (hour < 17 ? "Good afternoon" : "Good evening")
        let name = store.data.profile?.firstName ?? ""
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: -2) {
                Text(name.isEmpty ? part : "\(part),").foregroundStyle(ROP.ink)
                if !name.isEmpty { Text(name).foregroundStyle(ROP.field) }
            }
            .font(.condensed(27, .black, relativeTo: .largeTitle))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(name.isEmpty ? part : "\(part), \(name)")
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            Menu {
                Button { showingFAQ = true } label: { Label("FAQs", systemImage: "questionmark.circle") }
                Button { live.startSample(sport: store.data.teams.first?.sport) } label: { Label("Sample practice", systemImage: "play.circle") }
                Button { sendingFeedback = true } label: { Label("Send feedback", systemImage: "bubble.left") }
                Link(destination: URL(string: "mailto:contact@runofpractice.com")!) { Label("Email us", systemImage: "envelope") }
            } label: { HeaderCircle(systemImage: "questionmark") }
                .accessibilityLabel("Help")
            if showsSettings { Button { showingSettings = true } label: { HeaderCircle(systemImage: "gearshape") }
                .accessibilityLabel("Settings") }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 8)
        .clearOfWindowButtons()
    }

    private var nothingScheduled: some View {
        let noTeams = store.data.teams.isEmpty
        let canPlan = noTeams || store.data.teams.contains { store.canPlan(teamId: $0.id) }
        return Card(padding: 20) {
            VStack(spacing: 5) {
                Text(noTeams ? "Set up your practice schedule" : "Nothing on the schedule")
                    .font(.condensed(20, .bold)).foregroundStyle(ROP.ink)
                Text(noTeams ? "Create a team to get started. If a head coach invited you, their invite shows up here."
                     : canPlan ? "Build a practice or set up a recurring schedule." : "Nothing planned yet.")
                    .font(.barlow(14)).foregroundStyle(ROP.textMuted).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 6)
            if noTeams {
                Button("+ Create a team") { creatingTeam = true }.buttonStyle(.ropPrimary)
            } else if canPlan {
                HStack(spacing: 8) {
                    Button("+ Build a practice") { builder = BuilderRoute() }.buttonStyle(.ropPrimary)
                    Button("Set up schedule") { settingUpSeries = true }.buttonStyle(.ropOutline)
                }
            }
        }
    }
}

private struct TeamRoute: Hashable {
    let team: Team
    let tab: TeamDetailView.Tab
    var history = false
}

struct DayKey: Identifiable {
    let date: Date
    var id: Date { date }
}

/// The website's Your Teams cards: a quick way into each team.
private struct YourTeams: View {
    @ObservedObject var store: AppStore
    /// One under another at full width (iPad's side column).
    var stacked = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("Your teams")
            if stacked {
                VStack(spacing: 8) { cards }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) { cards }.padding(.horizontal, 16)
                }
                .padding(.horizontal, -16)
            }
        }
    }

    private var cards: some View {
                    ForEach(store.homeTeams) { team in
                        NavigationLink(value: team) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(team.name).font(.condensed(17, .bold)).foregroundStyle(ROP.ink).lineLimit(1)
                                if let sport = team.sport { Text(sport).font(.barlow(12)).foregroundStyle(ROP.textMuted) }
                                if let role = store.myRoleLabel(teamId: team.id) {
                                    Text(role.uppercased()).font(.barlow(11, .semibold)).tracking(0.4).foregroundStyle(ROP.textMuted)
                                }
                            }
                            .frame(minWidth: 118, maxWidth: stacked ? .infinity : nil, alignment: .leading)
                            .teamCard(team)
                        }
                        .buttonStyle(.plain)
                    }
    }
}

extension View {
    /// A card with the team's color down its left edge.
    func teamCard(_ team: Team) -> some View {
        padding(.leading, 16).padding(.trailing, 12).padding(.vertical, 10)
            .background(ROP.surface)
            .overlay(alignment: .leading) { (Color(hexString: team.colorPrimary) ?? ROP.buttonFill).frame(width: 4) }
            .clipShape(RoundedRectangle(cornerRadius: ROP.radiusLarge))
            .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).strokeBorder(ROP.border, lineWidth: 1))
            .contentShape(Rectangle())
    }
}

extension AppStore {
    func myRoleLabel(teamId: String) -> String? {
        if isHeadCoach(teamId: teamId) { return "Head Coach" }
        return staff(of: teamId).first { $0.userId?.lowercased() == userId }?.roleLabel
    }
}

/// Send Feedback, the same `feedback` row the website writes.
private struct FeedbackSheet: View {
    @ObservedObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var message = ""
    @State private var sending = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                ROPSection {
                    TextField("What's working, what isn't, or what you wish it did", text: $message, axis: .vertical).lineLimit(5...12)
                } header: { SectionLabel("Your message") } footer: { Text("We read every message and may reply by email.") }
                if let error { ROPSection { Text(error).foregroundStyle(ROP.danger) } }
            }
            .ropForm()
            .navigationTitle("Send feedback")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(sending ? "Sending…" : "Send") { send() }.fontWeight(.bold)
                        .disabled(sending || message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func send() {
        sending = true
        Task {
            do {
                var row: [String: Any] = ["user_id": store.userId, "message": message.trimmingCharacters(in: .whitespacesAndNewlines),
                                          "page_context": "iOS app"]
                if let email = store.data.profile?.email { row["contact_email"] = email }
                try await store.api().insertRows("feedback", row)
                dismiss()
            } catch { self.error = "Couldn't send that. Try again." }
            sending = false
        }
    }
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
                                ForEach(ps.prefix(2)) { PracticeDot(store: store, practice: $0) }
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

}

extension AppStore {
    /// Practices on a calendar day (in each team's own time zone), by time.
    func practices(on day: Date) -> [Practice] {
        let local = Calendar.current.dateComponents([.year, .month, .day], from: day)
        let ids = Set(homeTeams.map(\.id))
        return data.practices.filter { p in
            guard ids.contains(p.teamId), let d = p.date else { return false }
            var cal = Calendar.current
            cal.timeZone = team(p.teamId)?.timeZone ?? .current
            let c = cal.dateComponents([.year, .month, .day], from: d)
            return c.year == local.year && c.month == local.month && c.day == local.day
        }
        .sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
    }
}

struct DaySheet: View {
    @ObservedObject var store: AppStore
    let day: Date
    /// Instead of my Home teams' practices that day.
    var practices: [Practice]?
    var onPick: (Practice) -> Void

    var body: some View {
        let ps = practices ?? store.practices(on: day)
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
                PlanStatusChip(count: store.activityCount(practice.id), planned: store.plannedMinutes(practice.id), booked: practice.scheduledDurationMinutes)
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
                        } else if team?.isPaused == true {
                            Text("Team paused").font(.barlow(14, .semibold)).foregroundStyle(ROP.textDim)
                                .frame(maxWidth: .infinity, minHeight: 48)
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
        .ropConfirm("This practice isn't until \(practice.date.map { "\(PracticeFormat.day($0, in: tz)) at \(PracticeFormat.time($0, in: tz))" } ?? "later").",
                            isPresented: $confirmEarly, ownCancel: true) {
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
        let team = team(teamId)
        if team?.isPaused == true { return false }
        if isHeadCoach(teamId: teamId) { return true }
        if team?.delegationAllowed == false { return false }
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
    /// Minutes in the plan, and minutes booked for the practice.
    let planned: Int
    let booked: Int?

    /// Same line as planningState in constants.js: done at 90% of the time booked.
    private var complete: Bool {
        guard count > 0 else { return false }
        guard let booked, booked > 0 else { return true }
        return Double(planned) >= Double(booked) * 0.9 && planned <= booked
    }
    private var label: String {
        guard count > 0 else { return "Not planned yet" }
        let activities = "\(count) \(count == 1 ? "activity" : "activities")"
        guard let booked, booked > 0 else { return "\(activities) · \(planned) min" }
        return "\(activities) · \(planned) of \(booked) min planned"
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: complete ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
            Text(label)
        }
        .font(.condensed(14, .bold))
        .foregroundStyle(complete ? ROP.field : ROP.caution)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(complete ? ROP.fieldTint : ROP.cautionTint, in: Capsule())
    }
}

struct PracticeRow: View {
    @ObservedObject var store: AppStore
    let practice: Practice
    var out = 0
    /// Inside one team's schedule the day leads; the team is already known.
    var inTeam = false

    var body: some View {
        let team = store.team(practice.teamId)
        let tz = team?.timeZone ?? .current
        let standing = store.standing(practice)
        HStack(spacing: 12) {
            if let team, !inTeam { TeamBadge(team: team) }
            VStack(alignment: .leading, spacing: 2) {
                Text(inTeam ? practice.date.map { PracticeFormat.day($0, in: tz) } ?? "No date" : team?.name ?? "Team").font(.condensed(18, .bold)).foregroundStyle(ROP.ink).lineLimit(1)
                Text(subtitle(tz: tz)).font(.barlow(14)).foregroundStyle(ROP.textMuted).lineLimit(2)
                if let word = word(standing) { Text(word).font(.barlow(14, .semibold)).foregroundStyle(standing == .needsPlan ? ROP.caution : (standing == .completed ? ROP.field : ROP.textMuted)) }
            }
            Spacer(minLength: 8)
            switch standing {
            case .live:
                Text("LIVE").font(.condensed(13, .black)).tracking(1.2).foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 3).background(ROP.buttonFill, in: Capsule())
            case .completed: icon("checkmark.circle.fill", ROP.field)
            case .needsPlan: icon("exclamationmark.circle.fill", ROP.caution)
            case .notRun: icon("minus.circle", ROP.textDim)
            case .nothing: icon("circle.dashed", ROP.textDim)
            case .planned, .cancelled: EmptyView()
            }
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(ROP.textDim)
        }
        .padding(12)
        .background(ROP.surface, in: RoundedRectangle(cornerRadius: ROP.radiusLarge))
        .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).stroke(ROP.border, lineWidth: 1))
        .contentShape(Rectangle())
    }

    /// The words beside it say the same thing.
    private func icon(_ name: String, _ color: Color) -> some View {
        Image(systemName: name).foregroundStyle(color).accessibilityHidden(true)
    }

    private func word(_ standing: AppStore.Standing) -> String? {
        switch standing {
        case .cancelled: return "Cancelled"
        case .completed: return "Completed"
        case .needsPlan, .notRun, .nothing: return standing.rawValue
        case .live, .planned: return nil
        }
    }

    private func subtitle(tz: TimeZone) -> String {
        var parts: [String] = []
        if let date = practice.date {
            let time = PracticeFormat.time(date, in: tz)
            parts.append(inTeam ? time : "\(PracticeFormat.day(date, in: tz)) · \(time)")
        } else if !inTeam { parts.append("No date") }
        if let place = practice.locationNameSnapshot, !place.isEmpty { parts.append(place) }
        if out > 0 { parts.append("\(out) out") }
        return parts.joined(separator: " · ")
    }
}
