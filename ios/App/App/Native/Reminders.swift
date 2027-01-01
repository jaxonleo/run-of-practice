import SwiftUI
import UserNotifications

// Phase 3 reminders (migration 20261115000000_coach_reminders): the server
// decides when "practice starts soon", "no plan yet", "attendance not taken",
// "running long", station-planning and "practice planned" go out, and pushes
// them to every device the coach is signed in on. This file registers the
// device, routes a tapped reminder to the right screen, and holds the
// per-coach on/off and timing settings.

/// Where a tapped reminder goes.
enum PushRoute: Equatable {
    case practice(String)   // practice detail
    case setup(String)      // Practice Setup (start or join today's run)
    case plan(String)       // the Builder
    case live(String)       // the live screen of a practice in progress
}

@MainActor
final class PushRouter: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = PushRouter()
    @Published var pending: PushRoute?

    func install() { UNUserNotificationCenter.current().delegate = self }

    // Both answer iOS through its completion handler, on the main thread. The
    // async versions of these methods answer from a background thread, and
    // iOS quits the app for it when a tapped alert brings the app forward.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // Reminders show as a banner even with the app open; live practice
        // cues are the live screen's business and it shows them itself.
        let options: UNNotificationPresentationOptions = notification.request.content.userInfo["rop"] != nil ? [.banner, .sound, .list] : []
        DispatchQueue.main.async { completionHandler(options) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let route = Self.route(response.notification.request.content.userInfo)
        DispatchQueue.main.async {
            if let route { self.pending = route }
            completionHandler()
        }
    }

    /// Where a tapped alert leads, or nil for one that just opens the app.
    nonisolated private static func route(_ info: [AnyHashable: Any]) -> PushRoute? {
        guard let rop = info["rop"] as? [String: Any], let practiceId = rop["practiceId"] as? String else { return nil }
        switch rop["route"] as? String {
        case "setup": return .setup(practiceId)
        case "plan": return .plan(practiceId)
        case "live": return .live(practiceId)
        default: return .practice(practiceId)
        }
    }
}

extension AppStore {
    /// Gets an APNs token; it's sent with registerDevice when it arrives.
    /// Permission is asked later, when it means something: from the card on
    /// Home, the Reminders screen, or when a practice goes live.
    func setUpReminders() async {
        UIApplication.shared.registerForRemoteNotifications()
        // The warning time chosen on another device, for the live screen.
        if let rows: [ReminderSetting] = try? await api().rpc("get_my_reminder_settings", [:]),
           let w = rows.first(where: { $0.kind == "live_warning" }) { CuePrefs.keep(w) }
    }

    func registerDevice(token: String) async {
        UserDefaults.standard.set(token, forKey: "rop.deviceToken")
        _ = try? await api().call("register_device_push", ["p_device_token": token, "p_environment": PushServer.environment])
    }

    /// Before signing out: this device stops getting this coach's reminders.
    func unregisterDevice() async {
        guard let token = UserDefaults.standard.string(forKey: "rop.deviceToken") else { return }
        _ = try? await api().call("unregister_device_push", ["p_device_token": token])
    }
}

// MARK: - Asking

enum NotificationAsk {
    static func undecided() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .notDetermined
    }
    static func ask() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
    }
}

/// On Home once there's a practice to be reminded of, until answered.
struct ReminderAskCard: View {
    static let dismissedKey = "rop.reminderAskDismissed"
    var onAnswer: (Bool) -> Void

    var body: some View {
        Card {
            Text("Want a reminder before practice?").font(.barlow(16, .semibold)).foregroundStyle(ROP.ink)
            Text("Run of Practice can tell you when practice is about to start, when one has no plan yet, and when time's up on a drill.")
                .font(.barlow(14)).foregroundStyle(ROP.textMuted).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Turn on") { onAnswer(true) }.buttonStyle(ROPButtonStyle(kind: .primary))
                Button("Not now") { onAnswer(false) }.buttonStyle(ROPButtonStyle(kind: .ghost))
            }
        }
    }
}

extension CuePrefs {
    static func keep(_ setting: ReminderSetting) {
        UserDefaults.standard.set(setting.enabled, forKey: warningOnKey)
        if let m = setting.leadMinutes { UserDefaults.standard.set(m, forKey: warningMinutesKey) }
        // A locked phone's alert says the minutes out loud.
        applyToLockedPhone()
    }
}

// MARK: - Settings

struct ReminderSetting: Decodable, Identifiable, Equatable {
    let kind: String
    var enabled: Bool
    var leadMinutes: Int?
    var id: String { kind }
}

private struct ReminderKind {
    let kind: String
    let title: String
    let detail: String
    /// Lead-time choices in minutes, and how the picker phrases them.
    let leads: [Int]
    let leadLabel: String
    let phrase: (Int) -> String

    static func duration(_ m: Int) -> String {
        if m >= 1440 && m % 1440 == 0 { return m == 1440 ? "1 day" : "\(m / 1440) days" }
        if m >= 60 && m % 60 == 0 { return m == 60 ? "1 hour" : "\(m / 60) hours" }
        return "\(m) min"
    }

    static let all: [ReminderKind] = [
        ReminderKind(kind: "starts_soon", title: "Practice starts soon",
                     detail: "Opens Practice Setup so you can take attendance.",
                     leads: [10, 15, 30, 45, 60, 120], leadLabel: "Remind me",
                     phrase: { "\(duration($0)) before" }),
        ReminderKind(kind: "no_plan", title: "No plan yet",
                     detail: "For coaches who can plan the practice.",
                     leads: [120, 240, 480, 720, 1440, 2880], leadLabel: "If unplanned",
                     phrase: { "\(duration($0)) before" }),
        ReminderKind(kind: "attendance", title: "Attendance not taken",
                     detail: "When practice has started and nobody took attendance.",
                     leads: [5, 10, 15, 30], leadLabel: "After the start",
                     phrase: { "\(duration($0)) in" }),
        ReminderKind(kind: "running_long", title: "Practice running long",
                     detail: "For the coach running the practice.",
                     leads: [0, 5, 10, 15, 30], leadLabel: "Past the end",
                     phrase: { $0 == 0 ? "Right at the end" : "\(duration($0)) over" }),
        ReminderKind(kind: "station_task", title: "Station planning",
                     detail: "When you're asked to plan a station, and again before practice if it still has no plan.",
                     leads: [120, 240, 720, 1440, 2880], leadLabel: "Remind again",
                     phrase: { "\(duration($0)) before" }),
        ReminderKind(kind: "practice_planned", title: "Practice planned",
                     detail: "When another coach plans a practice you coach.",
                     leads: [], leadLabel: "", phrase: { _ in "" }),
    ]
}

struct RemindersSettingsView: View {
    @ObservedObject var store: AppStore
    @State private var settings: [String: ReminderSetting] = [:]
    @State private var loaded = false
    @State private var failed = false
    @State private var systemDenied = false
    @State private var undecided = false
    @State private var allowed = false
    @State private var testing = false
    @State private var testResult: String?
    @AppStorage(CuePrefs.warningOnKey) private var warningOn = true
    @AppStorage(CuePrefs.warningMinutesKey) private var warningMinutes = 2
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        List {
            if allowed { notificationsOn }
            if undecided {
                ROPSection {
                    Button("Allow notifications") { Task { await NotificationAsk.ask(); await checkSystem() } }
                } footer: {
                    Text("Reminders reach this \(Pad.deviceName) once you allow notifications.")
                }
            }
            if systemDenied {
                ROPSection {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Notifications are off for Run of Practice in iOS Settings, so reminders can't reach this \(Pad.deviceName).")
                            .font(.barlow(15)).foregroundStyle(ROP.inkSoft)
                        Button("Open iOS Settings") {
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
                        }
                        .font(.barlow(15, .semibold))
                    }
                    .padding(.vertical, 4)
                }
            }
            if failed {
                ROPSection { Text("Couldn't load your reminder settings. Pull to try again.").foregroundStyle(ROP.textMuted) }
            }
            LiveCuesSection(warningOn: $warningOn, minutes: $warningMinutes, canChangeWarning: settings[Self.warning] != nil, onChange: saveWarning)
            if loaded {
                SectionLabel("Before and after practice").listRowBackground(Color.clear).listRowSeparator(.hidden)
                ForEach(ReminderKind.all, id: \.kind) { k in
                    ROPSection {
                        Toggle(isOn: binding(k).enabled) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(k.title).font(.barlow(16, .semibold)).foregroundStyle(ROP.ink)
                                Text(k.detail).font(.barlow(13)).foregroundStyle(ROP.textMuted)
                            }
                        }
                        if !k.leads.isEmpty, settings[k.kind]?.enabled == true {
                            Picker(k.leadLabel, selection: binding(k).lead) {
                                ForEach(leadOptions(k), id: \.self) { Text(k.phrase($0)).tag($0) }
                            }
                        }
                    }
                }
                ROPSection {
                    Text("Reminders apply to every device you're signed in on. The alert when time\u{2019}s up during a live practice is always on.")
                        .font(.barlow(13)).foregroundStyle(ROP.textDim)
                }
                .listRowBackground(Color.clear)
            } else if !failed {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .ropForm()
        .navigationTitle("Reminders")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .onChange(of: scenePhase) { _, p in if p == .active { Task { await checkSystem() } } }
    }

    private static let warning = "live_warning"

    private var notificationsOn: some View {
        ROPSection {
            HStack {
                Label("Notifications are on", systemImage: "checkmark.circle.fill").foregroundStyle(ROP.field)
                Spacer()
            }
            Button(testing ? "Sending…" : "Send a test reminder") { Task { await sendTest() } }.disabled(testing)
        } footer: {
            Text(testResult ?? "Lock your \(Pad.deviceName) after tapping to see it there.")
        }
    }

    private func sendTest() async {
        testing = true
        defer { testing = false }
        do {
            let n: Int = try await store.api().rpc("send_my_test_reminder", [:])
            testResult = n == 0
                ? "This \(Pad.deviceName) isn\u{2019}t set up for reminders yet. Close the app, open it again, then try once more."
                : "Sent. It should arrive within a few seconds."
        } catch { testResult = "Couldn\u{2019}t send it. Check your connection and try again." }
    }

    /// The server sends the warning to a locked phone, so it has to agree.
    private func saveWarning() {
        settings[Self.warning]?.enabled = warningOn
        settings[Self.warning]?.leadMinutes = warningMinutes
        save(Self.warning)
    }

    /// The saved lead, plus the standard choices (a lead set on another device stays selectable).
    private func leadOptions(_ k: ReminderKind) -> [Int] {
        var xs = k.leads
        if let l = settings[k.kind]?.leadMinutes, !xs.contains(l) { xs.append(l); xs.sort() }
        return xs
    }

    private struct Fields { var enabled: Binding<Bool>; var lead: Binding<Int> }

    private func binding(_ k: ReminderKind) -> Fields {
        Fields(
            enabled: Binding(get: { settings[k.kind]?.enabled ?? true },
                             set: { v in settings[k.kind]?.enabled = v; save(k.kind) }),
            lead: Binding(get: { settings[k.kind]?.leadMinutes ?? k.leads.first ?? 0 },
                          set: { v in settings[k.kind]?.leadMinutes = v; save(k.kind) }))
    }

    private func load() async {
        await checkSystem()
        do {
            let rows: [ReminderSetting] = try await store.api().rpc("get_my_reminder_settings", [:])
            settings = Dictionary(rows.map { ($0.kind, $0) }, uniquingKeysWith: { a, _ in a })
            if let w = settings[Self.warning] { CuePrefs.keep(w) }
            loaded = true; failed = false
        } catch { failed = !loaded }
    }

    private func checkSystem() async {
        undecided = await NotificationAsk.undecided()
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        systemDenied = status == .denied
        allowed = !undecided && !systemDenied
    }

    private func save(_ kind: String) {
        guard let s = settings[kind] else { return }
        Task {
            try? await store.api().call("set_my_reminder_setting", [
                "p_kind": kind, "p_enabled": s.enabled, "p_lead_minutes": orNull(s.leadMinutes)])
        }
    }
}
