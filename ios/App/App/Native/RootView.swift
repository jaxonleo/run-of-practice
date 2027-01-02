import SwiftUI

// The app's root: sign-in until there's a session, then the coach's tabs.
struct RootView: View {
    @ObservedObject var auth: AuthModel
    @ObservedObject private var helperLinks = HelperLinks.shared

    var body: some View {
        Group {
            switch auth.state {
            case .loading:
                Color(hex: 0x0A1D15).ignoresSafeArea()
            case .signedOut:
                SignInView(auth: auth)
            case .signedIn(let userId, _):
                SignedInRoot(userId: userId, auth: auth)
                    .id(userId)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: auth.state)
        .fullScreenCover(item: $helperLinks.open) { HelperLiveView(token: $0.id) }
    }
}

private struct SignedInRoot: View {
    @StateObject var store: AppStore
    @ObservedObject var auth: AuthModel
    @Environment(\.scenePhase) private var scenePhase

    init(userId: String, auth: AuthModel) {
        _store = StateObject(wrappedValue: AppStore(userId: userId))
        self.auth = auth
    }

    var body: some View {
        Group {
            if let profile = store.data.profile, profile.deactivatedAt != nil {
                ReactivateView(store: store, auth: auth)
            } else if let profile = store.data.profile, profile.needsName {
                NameView(store: store)
            } else if !store.teamsToChooseFrom.isEmpty {
                ActiveTeamChooserView(store: store, auth: auth)
            } else {
                MainTabs(store: store, auth: auth)
            }
        }
        .task {
            store.startSync()
            await store.refresh()
            await store.setUpReminders()
        }
        .onReceive(NotificationCenter.default.publisher(for: .ropDeviceToken)) { note in
            if let token = note.object as? String { Task { await store.registerDevice(token: token) } }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                store.startSync()
                Task { await store.refresh() }
            case .background:
                store.stopSync()
            default:
                break
            }
        }
    }
}

// Settings opens from Home's header, as on the website.
enum AppTab: Hashable { case home, schedule, teams, library }

struct MainTabs: View {
    @ObservedObject var store: AppStore
    @ObservedObject var auth: AuthModel
    @StateObject private var live = LivePresenter()
    @State private var tab: AppTab = .home
    @State private var keyboardUp = false
    @State private var resets: [AppTab: Int] = [:]

    @State private var showingSettings = false
    @State private var width: CGFloat = 0
    @State private var darkStatus = false

    private func stack<Content: View>(_ t: AppTab, split: Bool = false, @ViewBuilder _ content: () -> Content, @ViewBuilder start: () -> some View = { EmptyView() }) -> some View {
        TabStack(split: split, content: content, start: start)
            .id(resets[t, default: 0])
            .toolbar(.hidden, for: .tabBar)
            .tag(t)
    }

    var body: some View {
        let sidebar = SidebarStyle(width: width)
        HStack(spacing: 0) {
        if sidebar != .hidden {
            ROPSidebar(store: store, live: live, tab: $tab, style: sidebar, onReselect: { resets[$0, default: 0] += 1 },
                       onSettings: { showingSettings = true })
        }
        VStack(spacing: 0) {
            // TabView keeps each tab's place; its own bar is hidden for ours.
            TabView(selection: $tab) {
                stack(.home) { HomeView(store: store, auth: auth, live: live, tab: $tab, showsSettings: sidebar == .hidden) }
                stack(.schedule, split: true) { ScheduleView(store: store, live: live) } start: {
                    if let p = store.liveNow.first?.practice ?? store.upcomingNotLive.first {
                        PracticeDetailView(store: store, live: live, practice: p).id(p.id)
                    } else { EmptyState(icon: "calendar", title: "Pick a practice to see its plan") }
                }
                stack(.teams, split: true) { TeamsView(store: store, live: live) } start: {
                    if let t = store.data.teams.first { TeamDetailView(store: store, live: live, team: t).id(t.id) }
                    else { EmptyState(icon: "person.2", title: "Your teams show up here") }
                }
                stack(.library, split: true) { LibraryView(store: store) } start: {
                    EmptyState(icon: "books.vertical", title: "Pick something from your Library")
                }
            }
            if sidebar == .hidden && !keyboardUp {
                ROPTabBar(tab: $tab) { resets[$0, default: 0] += 1 }
            }
        }
        }
        .background(ROP.canvas)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        // The status bar's text runs past the sidebar: one dark strip under all of it.
        .overlay(alignment: .top) {
            if sidebar != .hidden {
                GeometryReader { g in
                    ROPSidebar.color.frame(height: g.safeAreaInsets.top).ignoresSafeArea(edges: .top)
                }
                .allowsHitTesting(false)
            }
        }
        .onChange(of: sidebar, initial: true) { _, now in
            let dark = now != .hidden
            if dark != darkStatus { darkStatus = dark; RootHostingController.requestLight(dark) }
        }
        .onDisappear { if darkStatus { darkStatus = false; RootHostingController.requestLight(false) } }
        .sheet(isPresented: $showingSettings) {
            NavigationStack {
                SettingsView(store: store, auth: auth)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingSettings = false } } }
            }
            .tint(ROP.field)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardUp = false }
        .tint(ROP.field)
        .fullScreenCover(item: $live.flow) { _ in
            LiveFlowView(presenter: live)
                .preferredColorScheme(.dark)
        }
        .onReceive(PushRouter.shared.$pending.compactMap { $0 }) { route in handle(route) }
        .onAppear {
            live.onClosed = { Task { await store.refresh() } }
            auth.onTokenRefresh = { [weak live] token in live?.liveStore?.updateAccessToken(token) }
        }
    }
}

extension MainTabs {
    /// A tapped reminder. Setup and live go straight to the practice-day
    /// cover; practice and plan go to Home, which opens them.
    fileprivate func handle(_ route: PushRoute) {
        switch route {
        case .setup(let id), .live(let id):
            PushRouter.shared.pending = nil
            Task {
                await store.refresh()
                guard let p = store.data.practices.first(where: { $0.id == id }), live.flow == nil else { return }
                if let s = store.liveSession(for: id) { await live.open(session: s, practice: p, store: store) }
                else if store.canRun(teamId: p.teamId) { try? await live.start(practice: p, store: store) }
            }
        case .practice, .plan:
            tab = .home   // HomeView takes it from here
        }
    }
}

// Practice day, full screen: Practice Setup (attendance, then Run Practice)
// and the live screen, in one cover so starting the practice swaps the
// content instead of dismissing and presenting again.
@MainActor
final class LivePresenter: ObservableObject {
    struct Flow: Identifiable {
        let id: String // the practice
        var screen: Screen
    }
    enum Screen {
        case setup(SetupStore)
        case live(LiveStore)
    }

    @Published var flow: Flow?
    var onClosed: (() -> Void)?

    var liveStore: LiveStore? {
        if case .live(let s) = flow?.screen { return s }
        return nil
    }

    /// An existing session: Setup while it's still being set up, else live.
    func open(session: LiveSessionSummary, practice: Practice, store: AppStore) async {
        if session.inSetup {
            openSetup(sessionId: session.id, practice: practice, store: store)
        } else {
            await openLive(sessionId: session.id, practice: practice, store: store)
        }
    }

    /// Start (or join) today's run of a practice: start_or_join_live_session,
    /// the same call the website makes when a coach taps Run Practice.
    func start(practice: Practice, store: AppStore) async throws {
        let api = try await store.api()
        let result: StartOrJoinResult = try await api.rpc("start_or_join_live_session", ["p_practice_id": practice.id])
        if result.session.setupConfirmedAt == nil {
            openSetup(sessionId: result.session.id, practice: practice, store: store)
        } else {
            await openLive(sessionId: result.session.id, practice: practice, store: store)
        }
        await store.refresh()
    }

    private func openSetup(sessionId: String, practice: Practice, store: AppStore) {
        guard flow == nil else { return }
        let setup = SetupStore(sessionId: sessionId, practice: practice, team: store.team(practice.teamId),
                               players: store.players(of: practice.teamId), staff: store.staff(of: practice.teamId), userId: store.userId, canPlan: store.canPlan(teamId: practice.teamId))
        setup.onStarted = { [weak self, weak store] in
            guard let self, let store else { return }
            Task { await self.openLive(sessionId: sessionId, practice: practice, store: store, replacing: true) }
        }
        setup.onClose = { [weak self] in self?.close() }
        flow = Flow(id: practice.id, screen: .setup(setup))
        setup.start()
    }

    private func openLive(sessionId: String, practice: Practice, store: AppStore, replacing: Bool = false) async {
        guard flow == nil || replacing, let token = try? await AuthModel.shared.accessToken() else { return }
        let api = LiveAPI(baseURL: AppConfig.supabaseURL, anonKey: AppConfig.anonKey, accessToken: token)
        let s = LiveStore(api: api, userId: store.userId, sessionId: sessionId, practiceId: practice.id, teamName: store.team(practice.teamId)?.name ?? "")
        let staff = store.staff(of: practice.teamId)
        s.staff = staff
        s.appStore = store
        s.myStaffIds = Set(staff.filter { $0.userId?.lowercased() == store.userId }.map(\.id))
        if store.canPlan(teamId: practice.teamId) { s.coaches = staff.filter { ["head_coach", "assistant_coach"].contains($0.role ?? "") } }
        s.onClose = { [weak self] _ in self?.close() }
        s.showsEndScreen = true
        s.schedule = (practice.date, practice.scheduledDurationMinutes)
        if case .setup(let old) = flow?.screen { old.stop() }
        flow = Flow(id: practice.id, screen: .live(s))
        s.start()
    }

    func close() {
        switch flow?.screen {
        case .setup(let s): s.stop()
        case .live(let s): s.stop()
        case nil: break
        }
        flow = nil
        onClosed?()
    }
}

struct StartOrJoinResult: Decodable {
    let session: SetupSessionRow
}

private struct LiveFlowView: View {
    @ObservedObject var presenter: LivePresenter

    var body: some View {
        switch presenter.flow?.screen {
        case .setup(let s): PracticeSetupView(store: s)
        case .live(let s): LivePracticeView(store: s).transition(.opacity)
        case nil: Color.black.ignoresSafeArea()
        }
    }
}

extension LiveStore: Identifiable {
    nonisolated var id: String { sessionId }
}
