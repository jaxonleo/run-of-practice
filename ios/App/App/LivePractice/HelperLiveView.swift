import SwiftUI

// A helper's live screen: the website's HelperView (/live/:token) made
// native. A coach shares a helper link; with the app installed the link opens
// here (Universal Link), otherwise the web page as before. No sign-in: the
// link's token is the permission, read through get_live_session_view, with
// attendance (when the link allows it) and notes through the same token RPCs
// the web page uses. Timing comes from LivePlan, like the coaches' screen.

@MainActor
final class HelperLinks: ObservableObject {
    static let shared = HelperLinks()
    struct Link: Identifiable { let id: String }
    @Published var open: Link?

    /// https://<site>/live/<token>. Returns false for any other link.
    func handle(url: URL) -> Bool {
        let parts = url.pathComponents
        guard parts.count == 3, parts[1] == "live", UUID(uuidString: parts[2]) != nil else { return false }
        open = Link(id: parts[2].lowercased())
        return true
    }
}

struct HelperSessionView: Decodable {
    struct Named: Decodable { let name: String? }
    struct Item: Decodable { let text: String? }
    struct Activity: Decodable {
        let name: String?
        let type: String?
        let durationMinutes: Int?
        let description: String?
        let coachingPoints: String?
        let sublocationName: String?
        let coachName: String?
        let equipment: [Named]?
        let items: [Item]?
    }
    struct Station: Decodable, Identifiable {
        let id: String
        let name: String?
        let coachingPoints: String?
        let sublocationName: String?
        let coachName: String?
        let groupLabel: String?
        let equipment: [Named]?
    }
    struct Player: Decodable, Identifiable {
        let id: String
        let firstName: String?
        let lastInitial: String?
        let jerseyNumber: String?
        let status: String?
        var label: String { [firstName, lastInitial.map { "\($0)." }].compactMap { $0 }.joined(separator: " ") }
    }
    struct Group: Decodable { let groupNumber: Int; let players: [Player]? }
    struct Scrimmage: Decodable { let config: ScrimmageConfig?; let rounds: [IgnoredValue]? }
    struct PlanItem: Decodable {
        let id: String
        let position: Int
        let type: String
        let name: String?
        let durationMinutes: Int?
        let stationDurationSeconds: Int?
        let transitionDurationSeconds: Int?
        let rotate: Bool?
        let stationCount: Int?
        let scrimmage: Scrimmage?
    }

    let error: String?
    let status: String?
    let currentPracticeActivityId: String?
    let currentRotationNumber: Int?
    let scrimmageRoundIdx: Int?
    let inTransition: Bool?
    let inBlockIntro: Bool?
    let currentPhaseStartedAt: String?
    let pausedAt: String?
    let totalPausedSeconds: Int?
    let canMarkAttendance: Bool?
    let currentActivity: Activity?
    let stations: [Station]?
    let groups: [Group]?
    let roster: [Player]?
    let allActivities: [PlanItem]?

    /// The pieces LivePlan works from.
    func plan(now: Date) -> LivePlan {
        let session = LiveSessionRow(id: "", status: status ?? "active", controllerUserId: "", version: 0,
                                     currentPracticeActivityId: currentPracticeActivityId, currentRotationNumber: currentRotationNumber,
                                     inTransition: inTransition ?? false, inBlockIntro: inBlockIntro ?? false,
                                     currentPhaseStartedAt: currentPhaseStartedAt, pausedAt: pausedAt,
                                     totalPausedSeconds: totalPausedSeconds ?? 0, scrimmageRoundIdx: scrimmageRoundIdx)
        let acts = (allActivities ?? []).sorted { $0.position < $1.position }.map { a -> PlanActivity in
            var block: PlanStationBlock?
            if a.type == "station_block" {
                let names = a.id == currentPracticeActivityId ? (stations ?? []).map(\.name) : Array(repeating: String?.none, count: a.stationCount ?? 0)
                block = PlanStationBlock(rotate: a.rotate, stationDurationSeconds: a.stationDurationSeconds,
                                         transitionDurationSeconds: a.transitionDurationSeconds,
                                         stations: names.enumerated().map { i, n in
                                             PlanStation(id: "\(a.id)-\(i)", position: i, name: n, description: nil, coachingPoints: nil,
                                                         helperName: nil, groupLabel: nil, archivedAt: nil, coach: nil, sublocations: nil,
                                                         stationEquipment: nil)
                                         })
            }
            return PlanActivity(id: a.id, position: a.position, type: a.type, name: a.name, durationMinutes: a.durationMinutes,
                                scrimmageConfig: a.scrimmage?.config, scrimmageRoundCount: a.scrimmage?.rounds?.count,
                                stationBlocks: block)
        }
        return LivePlan(session: session, activities: acts, userId: "", now: now)
    }
}

@MainActor
final class HelperStore: ObservableObject {
    let token: String
    @Published var view: HelperSessionView?
    @Published var failed = false
    @Published var marking: String?
    private let api = LiveAPI(baseURL: AppConfig.supabaseURL, anonKey: AppConfig.anonKey, accessToken: AppConfig.anonKey)
    private var poll: Task<Void, Never>?

    init(token: String) { self.token = token }

    func start() {
        poll?.cancel()
        poll = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }
    func stop() { poll?.cancel() }

    func refresh() async {
        do {
            view = try await api.rpc("get_live_session_view", ["p_token": token])
            failed = false
        } catch { if view == nil { failed = true } }
    }

    func mark(_ playerId: String, _ status: String) {
        marking = playerId
        Task {
            try? await api.call("submit_helper_attendance", ["p_token": token, "p_player_id": playerId, "p_status": status])
            await refresh()
            marking = nil
        }
    }

    func sendNote(_ body: String, author: String?) async -> Bool {
        do {
            try await api.call("submit_practice_note_by_token", [
                "p_token": token, "p_body": body, "p_practice_activity_id": orNull(view?.currentPracticeActivityId),
                "p_station_id": NSNull(), "p_author_label": orNull(author), "p_player_ids": [String](),
            ])
            return true
        } catch { return false }
    }
}

struct HelperLiveView: View {
    @StateObject private var store: HelperStore
    @Environment(\.dismiss) private var dismiss
    @State private var sheet: Sheet?
    enum Sheet: String, Identifiable { case attendance, note; var id: String { rawValue } }

    init(token: String) { _store = StateObject(wrappedValue: HelperStore(token: token)) }

    var body: some View {
        NavigationStack {
            Group {
                if let v = store.view {
                    if v.error != nil {
                        message("Link expired", "This helper link isn't valid anymore. Ask the coach for a new one.")
                    } else if v.status != "active" {
                        message("Practice complete", "This session has ended.")
                    } else {
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in live(v, plan: v.plan(now: ctx.date)) }
                    }
                } else if store.failed {
                    message("Couldn't join", "Check your connection. This keeps trying.")
                } else {
                    VStack(spacing: 12) {
                        ProgressView().tint(Palette.accent)
                        Text("JOINING SESSION…").font(.system(size: 14, weight: .heavy)).tracking(1.5).foregroundColor(Palette.accent)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.background.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.tint(.white) }
                if store.view?.status == "active", store.view?.error == nil {
                    ToolbarItemGroup(placement: .primaryAction) {
                        if store.view?.canMarkAttendance == true {
                            Button { sheet = .attendance } label: { Image(systemName: "person.crop.circle.badge.checkmark") }
                                .accessibilityLabel("Attendance")
                        }
                        Button { sheet = .note } label: { Image(systemName: "square.and.pencil") }.accessibilityLabel("Add a note")
                    }
                }
            }
            .toolbarBackground(Palette.background, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .navigationTitle("Helper")
        }
        .preferredColorScheme(.dark)
        .tint(Palette.accent)
        .onAppear { store.start(); UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { store.stop(); UIApplication.shared.isIdleTimerDisabled = false }
        .sheet(item: $sheet) { s in
            switch s {
            case .attendance: HelperAttendanceSheet(store: store)
            case .note: HelperNoteSheet(store: store)
            }
        }
    }

    private func message(_ title: String, _ detail: String) -> some View {
        VStack(spacing: 12) {
            Text(title).font(.system(size: 36, weight: .black)).foregroundColor(Palette.accent).multilineTextAlignment(.center)
            Text(detail).font(.system(size: 15)).foregroundColor(Palette.muted).multilineTextAlignment(.center)
        }
        .padding(24)
    }

    @ViewBuilder private func live(_ v: HelperSessionView, plan: LivePlan) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(plan.phaseLabel.uppercased()).font(.system(size: 13, weight: .heavy)).tracking(1.4).foregroundColor(Palette.accent)
                    Text(plan.displayTitle).font(.system(size: 30, weight: .black)).foregroundColor(.white)
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(clock(plan.remaining)).font(.system(size: 64, weight: .heavy).monospacedDigit())
                            .foregroundColor(plan.remaining < 0 ? Palette.danger : .white)
                        if plan.isPaused {
                            Text("PAUSED").font(.system(size: 13, weight: .heavy)).tracking(1.4).foregroundColor(Palette.caution)
                        }
                    }
                    ProgressView(value: plan.progress).tint(plan.remaining < 0 ? Palette.danger : Palette.accent)
                }
                if let a = v.currentActivity {
                    let info = [a.coachName, a.sublocationName].compactMap { $0 }.filter { !$0.isEmpty }
                    if !info.isEmpty { Text(info.joined(separator: "  ·  ")).font(.system(size: 15)).foregroundColor(Palette.muted) }
                    if !plan.isBlock {
                        if let d = a.description, !d.isEmpty { block("Description", d) }
                        if let c = a.coachingPoints, !c.isEmpty { block("Coaching focus", c) }
                        let items = (a.items ?? []).compactMap(\.text)
                        if !items.isEmpty { block("Checklist", items.map { "•  " + $0 }.joined(separator: "\n")) }
                        let gear = (a.equipment ?? []).compactMap(\.name)
                        if !gear.isEmpty { block("Equipment", gear.joined(separator: ", ")) }
                    }
                }
                if plan.isBlock { stations(v, plan: plan) } else if let groups = v.groups, !groups.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        title(groups.allSatisfy { ($0.players ?? []).count <= 2 } ? "Partners" : "Groups")
                        ForEach(groups, id: \.groupNumber) { g in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text("\(g.groupNumber)").font(.system(size: 14, weight: .heavy).monospacedDigit()).foregroundColor(Palette.accent)
                                Text((g.players ?? []).map(\.label).joined(separator: ", ")).font(.system(size: 16, weight: .medium)).foregroundColor(.white)
                            }
                        }
                    }
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.card, in: RoundedRectangle(cornerRadius: 12))
                }
                if !plan.upNext.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        title("Up next")
                        ForEach(plan.upNext) { a in
                            HStack {
                                Text(a.name ?? "Untitled").font(.system(size: 16, weight: .semibold)).foregroundColor(.white)
                                Spacer()
                                if let m = a.durationMinutes, m > 0 { Text("\(m) min").font(.system(size: 14).monospacedDigit()).foregroundColor(Palette.muted) }
                            }
                        }
                    }
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.card, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .padding(16)
            .readableWidth()
        }
    }

    /// Each station with the group there now (the website's rotatedStations).
    private func stations(_ v: HelperSessionView, plan: LivePlan) -> some View {
        let sts = v.stations ?? []
        let n = max(1, sts.count)
        let round = plan.inTransition ? plan.rotation + 1 : plan.rotation
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(sts.enumerated()), id: \.element.id) { i, st in
                let src = ((i - round % n) % n + n) % n
                let players = v.groups?.first { $0.groupNumber == src + 1 }?.players ?? []
                VStack(alignment: .leading, spacing: 6) {
                    Text(st.name ?? "Station \(i + 1)").font(.system(size: 20, weight: .heavy)).foregroundColor(.white)
                    let info = [st.coachName, st.sublocationName].compactMap { $0 }.filter { !$0.isEmpty }
                    if !info.isEmpty { Text(info.joined(separator: "  ·  ")).font(.system(size: 14)).foregroundColor(Palette.muted) }
                    if !players.isEmpty {
                        Text(players.map(\.label).joined(separator: ", ")).font(.system(size: 16, weight: .semibold)).foregroundColor(.white)
                    }
                    if let c = st.coachingPoints, !c.isEmpty { Text(c).font(.system(size: 15)).foregroundColor(Color(white: 0.9)) }
                    let gear = (st.equipment ?? []).compactMap(\.name)
                    if !gear.isEmpty { Text("Equipment: " + gear.joined(separator: ", ")).font(.system(size: 14)).foregroundColor(Palette.muted) }
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private func title(_ s: String) -> some View {
        Text(s.uppercased()).font(.system(size: 12, weight: .heavy)).tracking(1.3).foregroundColor(Palette.accent)
    }

    private func block(_ t: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            title(t)
            Text(text).font(.system(size: 16)).foregroundColor(Color(white: 0.92))
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 12))
    }

    private func clock(_ remaining: Double) -> String {
        let s = Int(abs(remaining).rounded(remaining < 0 ? .down : .up))
        return (remaining < 0 ? "+" : "") + String(format: "%d:%02d", s / 60, s % 60)
    }
}

private struct HelperAttendanceSheet: View {
    @ObservedObject var store: HelperStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(store.view?.roster ?? []) { p in
                HStack {
                    Text(p.label)
                    Spacer()
                    ForEach([("present", "Here"), ("absent", "Absent"), ("left_early", "Left")], id: \.0) { status, label in
                        Button(label) { store.mark(p.id, status) }
                            .buttonStyle(.bordered)
                            .tint(p.status == status ? (status == "present" ? Palette.accent : Palette.danger) : .gray)
                            .disabled(store.marking == p.id)
                            .font(.system(size: 13, weight: .semibold))
                    }
                }
            }
            .navigationTitle("Attendance")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }
}

private struct HelperNoteSheet: View {
    @ObservedObject var store: HelperStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage("rop.helperName") private var author = ""
    @State private var text = ""
    @State private var sending = false
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Form {
                Section { TextField("What did you notice?", text: $text, axis: .vertical).lineLimit(4...10) }
                Section { TextField("Your name (optional)", text: $author) } footer: {
                    Text("The coaches see this note with the practice.")
                }
                if failed { Section { Text("Couldn't send the note. Try again.").foregroundColor(Palette.danger) } }
            }
            .navigationTitle("Add a note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(sending ? "Sending…" : "Send") {
                        sending = true
                        Task {
                            let ok = await store.sendNote(text.trimmingCharacters(in: .whitespacesAndNewlines),
                                                          author: author.trimmingCharacters(in: .whitespaces).isEmpty ? nil : author)
                            sending = false
                            if ok { dismiss() } else { failed = true }
                        }
                    }
                    .disabled(sending || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
