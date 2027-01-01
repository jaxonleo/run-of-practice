import Foundation
import SwiftUI

// What the tabs show, loaded from Supabase (row-level security decides what
// this coach can see, exactly as for the website) and cached on disk per
// user, so the app opens with the last good data on a field with no signal
// and refreshes when it can.
@MainActor
final class AppStore: ObservableObject {
    @Published private(set) var data = Snapshot()
    @Published private(set) var isLoading = false
    /// Set when the last refresh failed; the screens keep showing `data`.
    @Published private(set) var offline = false
    @Published var errorMessage: String?

    let userId: String
    private let auth: AuthModel
    private var sync: LiveSync?
    private var refreshQueued = false

    init(userId: String, auth: AuthModel = .shared) {
        self.userId = userId
        self.auth = auth
        if let cached = Self.readCache(userId: userId) { data = cached }
        // Siri and Shortcuts read the signed-in coach's cached schedule.
        UserDefaults.standard.set(userId, forKey: Self.lastUserKey)
    }

    static let lastUserKey = "rop.lastUserId"

    /// The cached schedule of whoever is signed in, for App Intents.
    static func cachedSnapshot() -> (userId: String, data: Snapshot)? {
        guard let id = UserDefaults.standard.string(forKey: lastUserKey), let s = readCache(userId: id) else { return nil }
        return (id, s)
    }

    // MARK: Lookups

    func team(_ id: String) -> Team? { data.teams.first { $0.id == id } }
    /// Teams on my Home: all but the ones I turned off in Settings.
    var homeTeams: [Team] {
        data.teams.filter { t in
            staff(of: t.id).first { $0.userId?.lowercased() == userId }?.showOnHome != false
        }
    }
    func players(of teamId: String) -> [Player] {
        data.players.filter { $0.teamId == teamId }
            .sorted { ($0.lastName ?? "", $0.firstName ?? "") < ($1.lastName ?? "", $1.firstName ?? "") }
    }
    func staff(of teamId: String) -> [StaffMember] { data.staff.filter { $0.teamId == teamId } }
    func activityCount(_ practiceId: String) -> Int { data.activities.filter { $0.practiceId == practiceId }.count }
    /// What the plan adds up to, which isn't always the time that's booked.
    func plannedMinutes(_ practiceId: String) -> Int { data.activities.filter { $0.practiceId == practiceId }.reduce(0) { $0 + $1.minutes } }
    func isPlanned(_ p: Practice) -> Bool { activityCount(p.id) > 0 || (p.practiceActivities?.first?.count ?? 0) > 0 }

    /// Where a practice stands. Once its day has passed it no longer needs a
    /// plan; it either happened or it didn't.
    enum Standing: String {
        case live, cancelled, completed
        case planned, needsPlan = "Needs plan"
        case notRun = "Planned, not run", nothing = "Not planned or run"
    }
    func standing(_ p: Practice) -> Standing {
        if liveSession(for: p.id) != nil { return .live }
        if p.isCancelled { return .cancelled }
        if p.isCompleted { return .completed }
        var cal = Calendar.current
        cal.timeZone = team(p.teamId)?.timeZone ?? .current
        let past = p.date.map { $0 < cal.startOfDay(for: Date()) } ?? false
        return past ? (isPlanned(p) ? .notRun : .nothing) : (isPlanned(p) ? .planned : .needsPlan)
    }

    func liveSession(for practiceId: String) -> LiveSessionSummary? { data.liveSessions.first { $0.practiceId == practiceId } }

    /// Head coaches, assistants and the team's owner can run a practice
    /// (can_coach_team; org admins too, which the server still allows).
    /// A paused team can't start a new run (joining a live one still works).
    func canRun(teamId: String) -> Bool {
        if team(teamId)?.isPaused == true { return false }
        if team(teamId)?.ownerUserId?.lowercased() == userId { return true }
        return staff(of: teamId).contains {
            $0.userId?.lowercased() == userId && ["head_coach", "assistant_coach"].contains($0.role ?? "")
        }
    }

    /// Scheduled, not completed, from earlier today onward; soonest first.
    var upcoming: [Practice] {
        let startOfToday = Calendar.current.startOfDay(for: Date())
        return data.practices
            .filter { !$0.isCompleted && ($0.date ?? .distantPast) >= startOfToday }
            .sorted { ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture) }
    }

    var past: [Practice] {
        let startOfToday = Calendar.current.startOfDay(for: Date())
        return data.practices
            .filter { $0.isCompleted || ($0.date ?? .distantFuture) < startOfToday }
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    /// Live practices on any of my teams (a session older than six hours is
    /// an abandoned tab, as on the website's Home join bar).
    var liveNow: [(session: LiveSessionSummary, practice: Practice)] {
        let cutoff = Date().addingTimeInterval(-6 * 3600)
        return data.liveSessions.compactMap { s in
            guard (Timestamp.parse(s.createdAt) ?? .distantPast) > cutoff,
                  let p = data.practices.first(where: { $0.id == s.practiceId }) else { return nil }
            return (s, p)
        }
    }

    // MARK: Library

    /// My Drills, as on the website: drills I own (copies from the public
    /// catalog, an org or another coach included, never the catalog itself),
    /// with what the sort, group and filter controls need.
    private func loadLibrary(_ api: LiveAPI) async -> LibraryData? {
        do {
            let rows: [DrillRow] = try await api.select("activity_library", [
                "select": DrillRow.select, "archived_at": "is.null",
                "owner_user_id": "eq.\(userId)", "order": "position,name"])
            var lib = LibraryData()
            lib.drills = rows.map(\.drill)
            let ids = lib.drills.map(\.id)
            func inList(_ values: [String]) -> String { "in.(\(Array(Set(values)).joined(separator: ",")))" }

            async let tags: [SkillTag] = api.select("skill_tags", [
                "select": "id,category_id,name,scope,owner_user_id", "archived_at": "is.null"])
            async let cats: [SkillCategory] = api.select("skill_categories", [
                "select": "id,sport,name,sort_order", "archived_at": "is.null"])
            let assetIds = lib.drills.flatMap(\.equipmentIds)
            let orgIds = lib.drills.compactMap(\.copiedFromOrganizationId) + lib.drills.flatMap(\.sharedOrgIds)
            let coachIds = lib.drills.compactMap(\.copiedFromOwnerUserId)
            let catalogIds = lib.drills.compactMap(\.copiedFromCatalogId)
            async let ownAssets: [Asset] = api.select("assets", [
                "select": Asset.select, "archived_at": "is.null", "owner_user_id": "eq.\(userId)", "order": "name"])
            async let linkedAssets: [Asset] = assetIds.isEmpty ? [] : api.select("assets", ["select": Asset.select, "id": inList(assetIds)])
            struct StaffOrg: Decodable { let organizations: NamedRow? }
            async let staffOrgs: [StaffOrg] = api.select("org_staff", [
                "select": "organizations(id,name)", "user_id": "eq.\(userId)", "archived_at": "is.null"])
            async let orgs: [NamedRow] = orgIds.isEmpty ? [] : api.select("organizations", ["select": "id,name", "id": inList(orgIds)])
            async let coaches: [Profile] = coachIds.isEmpty ? [] : api.select("profiles", [
                "select": "id,email,first_name,last_name", "id": inList(coachIds)])
            async let catalogs: [CatalogRow] = catalogIds.isEmpty ? [] : api.select("content_catalogs", [
                "select": "id,publisher_name", "id": inList(catalogIds)])
            async let usage: [DrillUsage] = ids.isEmpty ? [] : api.rpc("get_drill_insight_summaries", ["p_library_activity_ids": ids])
            async let entitlements: [String: Entitlement] = api.rpc("get_my_entitlements", [:])

            lib.tags = try await tags
            lib.categories = try await cats
            var assets = (try? await ownAssets) ?? []
            for a in (try? await linkedAssets) ?? [] where !assets.contains(where: { $0.id == a.id }) { assets.append(a) }
            lib.assets = assets
            lib.myOrgs = ((try? await staffOrgs) ?? []).compactMap(\.organizations)
            lib.orgs = (try? await orgs) ?? []
            lib.coaches = ((try? await coaches) ?? []).map { NamedRow(id: $0.id, name: $0.needsName ? nil : $0.displayName) }
            lib.catalogs = (try? await catalogs) ?? []
            lib.usage = Dictionary(((try? await usage) ?? []).map { ($0.libraryActivityId, $0.completedUsesTrailing12Months ?? 0) },
                                   uniquingKeysWith: { a, _ in a })
            // Fails open, as on the website: nothing is locked if this can't load.
            lib.lockedFeatures = Set(((try? await entitlements) ?? [:]).filter { $0.value.state != "full" }.keys)
            return lib
        } catch {
            #if DEBUG
            print("AppStore.loadLibrary failed:", error)
            #endif
            return nil
        }
    }

    /// Reload just the library after a change made here.
    func refreshLibrary() async {
        guard let api = try? await api(), let lib = await loadLibrary(api) else { return }
        data.library = lib
        Self.writeCache(data, userId: userId)
    }

    /// A tag just made, on screen before the library reloads.
    func show(_ tag: SkillTag) {
        if !data.library.tags.contains(where: { $0.id == tag.id }) { data.library.tags.append(tag) }
    }

    /// The library's Suggested sort ranks against one team's goals.
    func goalReport(teamId: String) async -> GoalReport? {
        guard let api = try? await api() else { return nil }
        return try? await api.rpc("get_team_goal_report", ["p_team_id": teamId])
    }

    // MARK: Loading

    func api() async throws -> LiveAPI {
        LiveAPI(baseURL: AppConfig.supabaseURL, anonKey: AppConfig.anonKey, accessToken: try await auth.accessToken())
    }

    /// Live updates while the app is open (LiveSync).
    func startSync() {
        if sync == nil { sync = LiveSync { [weak self] in Task { await self?.refresh() } } }
        sync?.start()
    }

    func stopSync() { sync?.stop() }

    private var retries = 0
    private static let practiceColumns = "id,team_id,name,status,scheduled_at,scheduled_duration_minutes,location_name_snapshot,series_id,pre_practice_notes,practice_activities(count),practice_live_sessions(status)"

    /// One practice, right after it's saved, without waiting for the rest.
    func reloadPractice(_ id: String) async {
        guard let api = try? await api() else { return }
        async let rows: [Practice] = api.select("practices", [
            "select": Self.practiceColumns, "practice_activities.archived_at": "is.null", "id": "eq.\(id)"])
        async let plan: [ActivitySummary] = api.select("practice_activities", [
            "select": Self.summaryColumns, "archived_at": "is.null", "practice_id": "eq.\(id)"])
        guard let p = try? await rows.first, let plan = try? await plan else { return }
        if let i = data.practices.firstIndex(where: { $0.id == id }) { data.practices[i] = p } else { data.practices.append(p) }
        data.activities = data.activities.filter { $0.practiceId != id } + plan
    }
    private static let summaryColumns = "practice_id,type,duration_minutes,station_blocks(station_duration_seconds,transition_duration_seconds,stations(archived_at))"

    func refresh() async {
        // A change that lands mid-load gets one more pass afterwards, so it
        // isn't lost to the in-flight request.
        guard !isLoading else { refreshQueued = true; return }
        isLoading = true
        defer {
            isLoading = false
            if refreshQueued { refreshQueued = false; Task { await refresh() } }
        }
        // Run the load in its own task: callers like pull-to-refresh or a
        // view's .task can be cancelled mid-load (the view went away, the
        // gesture ended), and that must not abort the load or read as offline.
        await Task { await load() }.value
    }

    /// After a failed load: three tries, further and further apart, so the
    /// offline note goes away by itself once the connection is back.
    private func retryLater() {
        let waits: [Double] = [3, 10, 30]
        guard retries < waits.count else { return }
        let wait = waits[retries]
        retries += 1
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            await self?.refresh()
        }
    }

    private func load() async {
        do {
            let api = try await api()
            let notArchived = ["archived_at": "is.null"]
            async let profile: [Profile] = api.select("profiles", ["select": "id,email,first_name,last_name,deactivated_at", "id": "eq.\(userId)"])
            async let teams: [Team] = api.select("teams", notArchived.merging([
                "select": "id,name,sport,timezone,color_primary,organization_id,owner_user_id", "order": "name"]) { $1 })
            async let players: [Player] = api.select("players", notArchived.merging([
                "select": "id,team_id,first_name,last_name,jersey_number,positions,bats,throws,notes"]) { $1 })
            async let staff: [StaffMember] = api.select("team_staff", notArchived.merging([
                "select": "id,team_id,user_id,first_name,last_name,role,can_build_practices,invite_email,head_coach_shares_library,assistant_shares_library,show_on_home"]) { $1 })
            async let practices: [Practice] = api.select("practices", notArchived.merging([
                "select": Self.practiceColumns,
                "practice_activities.archived_at": "is.null"]) { $1 })
            async let live: [LiveSessionSummary] = api.select("practice_live_sessions", [
                "select": "id,practice_id,status,controller_user_id,created_at,setup_confirmed_at", "status": "eq.active"])
            async let library = loadLibrary(api)

            var next = Snapshot()
            next.profile = try await profile.first
            let teamRows = try await teams
            let teamIds = Set(teamRows.map(\.id))
            next.teams = teamRows
            struct AnyRow: Decodable { let id: String }
            struct PlanRow: Decodable { let teamId: String; let planActive: Bool?; let delegationAllowed: Bool? }
            let idList = teamRows.map(\.id)
            async let planRows: [PlanRow] = idList.isEmpty ? [] : api.rpc("get_teams_plan_status", ["p_team_ids": idList])
            async let inactive: [String] = idList.isEmpty ? [] : api.rpc("get_deactivated_staff_user_ids", ["p_team_ids": idList])
            async let choice: PlanChoice = api.rpc("get_my_team_plan_status", [:])
            // Once true these stay true, so they're only asked until then.
            let wasPlanned = data.hasPlanned == true, wasCompleted = data.hasCompleted == true
            async let plannedRows: [AnyRow] = wasPlanned ? [] : api.select("practice_activities", ["select": "id", "archived_at": "is.null", "limit": "1"])
            async let completedRows: [AnyRow] = wasCompleted ? [] : api.select("practice_live_sessions", ["select": "id", "status": "eq.completed", "limit": "1"])
            next.players = try await players.filter { teamIds.contains($0.teamId) }
            let gone = Set(((try? await inactive) ?? []).map { $0.lowercased() })
            next.staff = try await staff.filter { teamIds.contains($0.teamId) && !gone.contains($0.userId?.lowercased() ?? "") }
            let plans = Dictionary(((try? await planRows) ?? []).map { ($0.teamId, $0) }, uniquingKeysWith: { a, _ in a })
            for i in next.teams.indices {
                next.teams[i].planActive = plans[next.teams[i].id]?.planActive
                next.teams[i].delegationAllowed = plans[next.teams[i].id]?.delegationAllowed
            }
            next.planChoice = try? await choice
            next.hasPlanned = wasPlanned ? true : (try? await plannedRows).map { !$0.isEmpty } ?? data.hasPlanned
            next.hasCompleted = wasCompleted ? true : (try? await completedRows).map { !$0.isEmpty } ?? data.hasCompleted
            next.practices = try await practices.filter { teamIds.contains($0.teamId) }
            next.liveSessions = (try? await live) ?? []
            // A library that fails to load keeps the last good copy.
            next.library = await library ?? data.library

            // Activity counts for upcoming practices only ("planned" or not).
            // From the start of this week, so This Week can mark past days planned.
            let cal = Calendar.current
            let startOfToday = cal.startOfDay(for: Date())
            let startOfWeek = cal.date(byAdding: .day, value: -(cal.component(.weekday, from: startOfToday) - 1), to: startOfToday) ?? startOfToday
            let upcomingIds = next.practices.filter { ($0.date ?? .distantPast) >= startOfWeek }.map(\.id)
            if !upcomingIds.isEmpty {
                next.activities = (try? await api.select("practice_activities", [
                    "select": Self.summaryColumns, "archived_at": "is.null",
                    "practice_id": "in.(\(upcomingIds.joined(separator: ",")))",
                ])) ?? []
            }
            next.loadedAt = Date()
            data = next
            offline = false
            retries = 0
            Self.writeCache(next, userId: userId)
        } catch {
            #if DEBUG
            print("AppStore.refresh failed:", error)
            #endif
            // A cancelled request isn't a lost connection.
            if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
            // The server turning one request away isn't a lost connection
            // either, unless it happens again on the retry.
            if error is URLError || retries > 0 || data.loadedAt == nil { offline = true }
            retryLater()
            if data.loadedAt == nil { errorMessage = "Couldn't load your teams. Check your connection and pull to refresh." }
        }
    }

    func saveName(first: String, last: String) async throws {
        let api = try await api()
        let rows: [Profile] = try await api.update("profiles", filter: ["id": "eq.\(userId)", "select": "id,email,first_name,last_name,deactivated_at"],
                                                   values: ["first_name": first, "last_name": last.isEmpty ? NSNull() : last])
        if let p = rows.first { data.profile = p; Self.writeCache(data, userId: userId) }
    }

    // MARK: Cache

    private static func cacheURL(userId: String) -> URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("rop-snapshot-\(userId).json")
    }

    private static func readCache(userId: String) -> Snapshot? {
        guard let url = cacheURL(userId: userId), let bytes = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Snapshot.self, from: bytes)
    }

    private static func writeCache(_ snapshot: Snapshot, userId: String) {
        guard let url = cacheURL(userId: userId), let bytes = try? JSONEncoder().encode(snapshot) else { return }
        try? bytes.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func clearCache(userId: String) {
        if let url = cacheURL(userId: userId) { try? FileManager.default.removeItem(at: url) }
        UserDefaults.standard.removeObject(forKey: lastUserKey)
    }
}

// MARK: - Formatting helpers shared by the tabs

enum PracticeFormat {
    static func day(_ date: Date, in tz: TimeZone) -> String {
        let cal = calendar(tz)
        if cal.isDateInToday(date) { return "Today" }
        if cal.isDateInTomorrow(date) { return "Tomorrow" }
        let f = DateFormatter()
        f.timeZone = tz
        f.setLocalizedDateFormatFromTemplate(cal.isDate(date, equalTo: Date(), toGranularity: .year) ? "EEEEMMMd" : "EEEMMMdyyyy")
        return f.string(from: date)
    }

    static func time(_ date: Date, in tz: TimeZone) -> String {
        let f = DateFormatter()
        f.timeZone = tz
        f.timeStyle = .short
        f.dateStyle = .none
        return f.string(from: date)
    }

    static func title(_ p: Practice) -> String {
        if let n = p.name?.trimmingCharacters(in: .whitespaces), !n.isEmpty { return n }
        return "Practice"
    }

    static func minutes(_ m: Int) -> String {
        m >= 60 ? (m % 60 == 0 ? "\(m / 60) hr" : "\(m / 60) hr \(m % 60) min") : "\(m) min"
    }

    private static func calendar(_ tz: TimeZone) -> Calendar {
        var c = Calendar.current
        c.timeZone = tz
        return c
    }
}
