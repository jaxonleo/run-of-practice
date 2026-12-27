import SwiftUI

// Settings: account (name, deactivate, delete), my teams, reminders, sign out.
struct SettingsView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var auth: AuthModel
    @State private var confirmSignOut = false
    @AppStorage private var gettingStartedHidden: Bool
    @Environment(\.dismiss) private var dismiss

    init(store: AppStore, auth: AuthModel) {
        self.store = store
        self.auth = auth
        _gettingStartedHidden = AppStorage(wrappedValue: false, GettingStarted.key(store.userId))
    }

    var body: some View {
        List {
            ROPSection {
                HStack(spacing: 14) {
                    Circle().fill(ROP.buttonFill).frame(width: 48, height: 48)
                        .overlay(Text(initials).font(.condensed(20, .black)).foregroundStyle(.white))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.data.profile?.displayName ?? "Coach").font(.condensed(20, .bold)).foregroundStyle(ROP.ink)
                        if let email = store.data.profile?.email ?? signedInEmail {
                            Text(email).font(.barlow(14)).foregroundStyle(ROP.textMuted)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            ROPSection {
                NavigationLink { AccountView(store: store, auth: auth) } label: { Label("Account", systemImage: "person") }
                NavigationLink { TeamAssignmentsView(store: store) } label: { Label("My teams", systemImage: "person.2") }
                NavigationLink { RemindersSettingsView(store: store) } label: {
                    Label("Reminders", systemImage: "bell.badge")
                }
                NavigationLink { LiveAudioView() } label: { Label("Live practice audio", systemImage: "speaker.wave.2") }
                if gettingStartedHidden {
                    Button { gettingStartedHidden = false; dismiss() } label: { Label("Show Getting started", systemImage: "checklist") }
                }
            }
            ROPSection("About") {
                LabeledContent("Version", value: version)
                #if DEBUG
                LabeledContent("Server", value: AppConfig.environmentName)
                #endif
                NavigationLink("FAQs") { FAQView() }
                Link("Terms", destination: AppConfig.websiteURL.appendingPathComponent("terms"))
                Link("Privacy Policy", destination: AppConfig.websiteURL.appendingPathComponent("privacy"))
            }
            ROPSection {
                Button("Sign Out", role: .destructive) { confirmSignOut = true }
                    .confirmationDialog("Sign out of Run of Practice?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                        Button("Sign Out", role: .destructive) {
                            AppStore.clearCache(userId: store.userId)
                            Task { await store.unregisterDevice(); await auth.signOut() }
                        }
                    }
            }
        }
        .ropForm()
        .navigationTitle("Settings")
    }

    private var signedInEmail: String? {
        if case .signedIn(_, let email) = auth.state { return email }
        return nil
    }

    private var initials: String {
        let p = store.data.profile
        let s = [p?.firstName?.first, p?.lastName?.first].compactMap { $0 }.map(String.init).joined()
        return s.isEmpty ? "C" : s.uppercased()
    }

    private var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(v) (\(b))"
    }
}
