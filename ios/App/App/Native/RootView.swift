import SwiftUI

// The app's root: sign-in until there's a session, then the coach's tabs.
struct RootView: View {
    @ObservedObject var auth: AuthModel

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
            if let profile = store.data.profile, profile.needsName {
                NameView(store: store)
            } else {
                MainTabs(store: store, auth: auth)
            }
        }
        .task {
            store.startSync()
            await store.refresh()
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

enum AppTab: Hashable { case home, schedule, teams, library, settings }

struct MainTabs: View {
    @ObservedObject var store: AppStore
    @ObservedObject var auth: AuthModel
    @StateObject private var live = LivePresenter()
    @State private var tab: AppTab = .home

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack { HomeView(store: store, live: live, tab: $tab) }
                .tabItem { Label("Home", systemImage: "house") }
                .tag(AppTab.home)
            NavigationStack { ScheduleView(store: store, live: live) }
                .tabItem { Label("Schedule", systemImage: "calendar") }
                .tag(AppTab.schedule)
            NavigationStack { TeamsView(store: store) }
                .tabItem { Label("Teams", systemImage: "person.3") }
                .tag(AppTab.teams)
            NavigationStack { LibraryView(store: store) }
                .tabItem { Label("Library", systemImage: "books.vertical") }
                .tag(AppTab.library)
            NavigationStack { SettingsView(store: store, auth: auth) }
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(AppTab.settings)
        }
        .tint(ROP.field)
        .fullScreenCover(item: $live.store) { liveStore in
            LivePracticeView(store: liveStore)
                .preferredColorScheme(.dark)
        }
        .onAppear {
            live.onClosed = { Task { await store.refresh() } }
            auth.onTokenRefresh = { [weak live] token in live?.store?.updateAccessToken(token) }
        }
    }
}

// Opens the native live screen from the app's own session.
@MainActor
final class LivePresenter: ObservableObject {
    @Published var store: LiveStore?
    var onClosed: (() -> Void)?

    func open(session: LiveSessionSummary, practice: Practice, teamName: String, userId: String) async {
        guard store == nil, let token = try? await AuthModel.shared.accessToken() else { return }
        let api = LiveAPI(baseURL: AppConfig.supabaseURL, anonKey: AppConfig.anonKey, accessToken: token)
        let s = LiveStore(api: api, userId: userId, sessionId: session.id, practiceId: practice.id, teamName: teamName)
        s.onClose = { [weak self] _ in self?.close() }
        store = s
        s.start()
    }

    func close() {
        store?.stop()
        store = nil
        onClosed?()
    }
}

extension LiveStore: Identifiable {
    nonisolated var id: String { sessionId }
}
