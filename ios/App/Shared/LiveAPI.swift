import Foundation

// A deliberately small Supabase client for the native live screens (iPhone
// and Apple Watch): PostgREST reads, one row update (take control) and the
// live-control RPCs. No third party SDK, so the watch can share it. For the
// practice-scoped control token calls, accessToken is just the anon key.
final class LiveAPI {
    let baseURL: URL
    let anonKey: String
    var accessToken: String

    init(baseURL: URL, anonKey: String, accessToken: String) {
        self.baseURL = baseURL
        self.anonKey = anonKey
        self.accessToken = accessToken
    }

    /// How long a request waits. Shorter for live controls, so a weak signal
    /// is noticed quickly.
    var timeout: TimeInterval = 10

    struct Failure: Error, LocalizedError {
        let message: String
        /// The HTTP status, when the server answered with an error.
        var status: Int?
        var errorDescription: String? { message }
    }

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()

    func select<T: Decodable>(_ table: String, _ query: [String: String]) async throws -> T {
        var components = URLComponents(url: baseURL.appendingPathComponent("rest/v1/\(table)"), resolvingAgainstBaseURL: false)!
        components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        return try await send(URLRequest(url: components.url!))
    }

    func rpc<T: Decodable>(_ name: String, _ params: [String: Any]) async throws -> T {
        var request = URLRequest(url: baseURL.appendingPathComponent("rest/v1/rpc/\(name)"))
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: params)
        return try await send(request)
    }

    /// An RPC whose result isn't needed (void functions answer with no body).
    func call(_ name: String, _ params: [String: Any]) async throws {
        var request = URLRequest(url: baseURL.appendingPathComponent("rest/v1/rpc/\(name)"))
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: params)
        _ = try await sendRaw(request)
    }

    /// An edge function whose answer isn't needed. Slower than a database
    /// call (it can wait on other services), so it gets a minute.
    func function(_ name: String, _ body: [String: Any]) async throws {
        var request = URLRequest(url: baseURL.appendingPathComponent("functions/v1/\(name)"))
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        _ = try await sendRaw(request, timeout: 60)
    }

    // POST one row or several, returning what was inserted.
    func insert<T: Decodable>(_ table: String, _ rows: Any, select: String = "*") async throws -> T {
        var components = URLComponents(url: baseURL.appendingPathComponent("rest/v1/\(table)"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "select", value: select)]
        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.setValue("return=representation", forHTTPHeaderField: "Prefer")
        request.httpBody = try JSONSerialization.data(withJSONObject: rows)
        return try await send(request)
    }

    // PATCH ... returning the updated rows (empty when the filter matched none).
    func update<T: Decodable>(_ table: String, filter: [String: String], values: [String: Any]) async throws -> T {
        var components = URLComponents(url: baseURL.appendingPathComponent("rest/v1/\(table)"), resolvingAgainstBaseURL: false)!
        components.queryItems = filter.map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: components.url!)
        request.httpMethod = "PATCH"
        request.setValue("return=representation", forHTTPHeaderField: "Prefer")
        request.httpBody = try JSONSerialization.data(withJSONObject: values)
        return try await send(request)
    }

    /// PATCH without reading anything back.
    func patch(_ table: String, filter: [String: String], values: [String: Any]) async throws {
        var components = URLComponents(url: baseURL.appendingPathComponent("rest/v1/\(table)"), resolvingAgainstBaseURL: false)!
        components.queryItems = filter.map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: components.url!)
        request.httpMethod = "PATCH"
        request.setValue("return=minimal", forHTTPHeaderField: "Prefer")
        request.httpBody = try JSONSerialization.data(withJSONObject: values)
        _ = try await sendRaw(request)
    }

    /// DELETE the rows matching filter.
    func delete(_ table: String, filter: [String: String]) async throws {
        var components = URLComponents(url: baseURL.appendingPathComponent("rest/v1/\(table)"), resolvingAgainstBaseURL: false)!
        components.queryItems = filter.map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: components.url!)
        request.httpMethod = "DELETE"
        request.setValue("return=minimal", forHTTPHeaderField: "Prefer")
        _ = try await sendRaw(request)
    }

    /// POST rows without reading anything back.
    func insertRows(_ table: String, _ rows: Any) async throws {
        var request = URLRequest(url: baseURL.appendingPathComponent("rest/v1/\(table)"))
        request.httpMethod = "POST"
        request.setValue("return=minimal", forHTTPHeaderField: "Prefer")
        request.httpBody = try JSONSerialization.data(withJSONObject: rows)
        _ = try await sendRaw(request)
    }

    private func send<T: Decodable>(_ base: URLRequest) async throws -> T {
        try Self.decoder.decode(T.self, from: try await sendRaw(base))
    }

    private func sendRaw(_ base: URLRequest, timeout: TimeInterval? = nil) async throws -> Data {
        var request = base
        request.timeoutInterval = timeout ?? self.timeout
        request.setValue(anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        #if DEBUG && targetEnvironment(simulator)
        // Stands in for weak signal, set from a terminal while the app runs:
        // xcrun simctl spawn booted defaults write <bundle id> ropSignal none
        // ("none": nothing gets out, "lost": sent but the answer never comes).
        let signal = UserDefaults.standard.string(forKey: "ropSignal")
        if signal == "none" { throw URLError(.notConnectedToInternet) }
        #endif
        let (data, response) = try await URLSession.shared.data(for: request)
        #if DEBUG && targetEnvironment(simulator)
        if signal == "lost" { throw URLError(.networkConnectionLost) }
        #endif
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            throw Failure(message: (body?["message"] as? String) ?? (body?["error"] as? String) ?? "Request failed (\(status))", status: status)
        }
        return data
    }
}

// MARK: - Rows

struct LiveSessionRow: Decodable, Equatable {
    let id: String
    var status: String
    var controllerUserId: String
    var version: Int
    var currentPracticeActivityId: String?
    var currentRotationNumber: Int?
    var inTransition: Bool
    var inBlockIntro: Bool
    var currentPhaseStartedAt: String?
    var pausedAt: String?
    var totalPausedSeconds: Int
    var scrimmageRoundIdx: Int?
    var setupConfirmedAt: String? = nil
    var createdAt: String? = nil
}

// live_control_state: everything a native live screen needs in one call.
struct ControlState: Decodable {
    let session: LiveSessionRow
    let activities: [PlanActivity]
    let teamName: String?
}

struct CommandResult: Decodable {
    let status: String
    let session: LiveSessionRow
}

struct PersonName: Decodable, Equatable {
    let firstName: String?
    let lastName: String?
    var full: String {
        [firstName, lastName].compactMap { $0 }.joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
}

struct PlaceName: Decodable, Equatable {
    let name: String?
}

/// A plan item's equipment row (an assets row; one this coach can't see has no name).
struct PlanEquipment: Decodable, Equatable {
    let assets: PlaceName?
    var label: String? { assets?.name.flatMap { $0.isEmpty ? nil : $0 } }
}

struct PlanChecklistItem: Decodable, Equatable {
    let position: Int?
    let text: String?
}

struct PlanStation: Decodable, Equatable, Identifiable {
    let id: String
    let position: Int
    let name: String?
    let description: String?
    let coachingPoints: String?
    let helperName: String?
    let groupLabel: String?
    let archivedAt: String?
    let coach: PersonName?
    let sublocations: PlaceName?
    var stationEquipment: [PlanEquipment]?
    /// The coach leading it, to match with whoever is signed in.
    var teamStaffId: String? = nil

    var leader: String? {
        if let c = coach?.full, !c.isEmpty { return c }
        return helperName
    }
    var equipmentNames: [String] { orderedUnique((stationEquipment ?? []).compactMap(\.label)) }
}

func orderedUnique(_ xs: [String]) -> [String] {
    var seen = Set<String>()
    return xs.filter { seen.insert($0).inserted }
}

struct PlanStationBlock: Decodable, Equatable {
    let rotate: Bool?
    let stationDurationSeconds: Int?
    let transitionDurationSeconds: Int?
    var stations: [PlanStation]?
}

struct ScrimmageConfig: Decodable, Equatable {
    let rounds: Int?
    let roundLabel: String?
}

struct PlanActivity: Decodable, Equatable, Identifiable {
    let id: String
    let position: Int
    let type: String
    let name: String?
    let durationMinutes: Int?
    let description: String?
    let coachingPoints: String?
    let helperName: String?
    let scrimmageConfig: ScrimmageConfig?
    let scrimmageRoundCount: Int?
    let sublocations: PlaceName?
    let coach: PersonName?
    var stationBlocks: PlanStationBlock?
    var equipment: [PlanEquipment]
    var checklistItems: [String]

    enum CodingKeys: String, CodingKey {
        case id, position, type, name, durationMinutes, description, coachingPoints, helperName
        case scrimmageConfig, scrimmageRounds, sublocations, coach, stationBlocks
        case practiceActivityEquipment, practiceActivityChecklistItems
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        position = try c.decode(Int.self, forKey: .position)
        type = try c.decode(String.self, forKey: .type)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        durationMinutes = try c.decodeIfPresent(Int.self, forKey: .durationMinutes)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        coachingPoints = try c.decodeIfPresent(String.self, forKey: .coachingPoints)
        helperName = try c.decodeIfPresent(String.self, forKey: .helperName)
        scrimmageConfig = try? c.decodeIfPresent(ScrimmageConfig.self, forKey: .scrimmageConfig)
        // Only the number of rounds matters here; each round's contents are
        // the web screen's business.
        scrimmageRoundCount = (try? c.decodeIfPresent([IgnoredValue].self, forKey: .scrimmageRounds))?.count
        sublocations = try c.decodeIfPresent(PlaceName.self, forKey: .sublocations)
        coach = try c.decodeIfPresent(PersonName.self, forKey: .coach)
        stationBlocks = try c.decodeIfPresent(PlanStationBlock.self, forKey: .stationBlocks)
        equipment = (try? c.decodeIfPresent([PlanEquipment].self, forKey: .practiceActivityEquipment)) ?? []
        checklistItems = ((try? c.decodeIfPresent([PlanChecklistItem].self, forKey: .practiceActivityChecklistItems)) ?? [])
            .sorted { ($0.position ?? 0) < ($1.position ?? 0) }.compactMap { $0.text?.isEmpty == false ? $0.text : nil }
    }

    /// A plan built from another source (the helper link's view), with only
    /// what LivePlan's timing needs.
    init(id: String, position: Int, type: String, name: String?, durationMinutes: Int?,
         scrimmageConfig: ScrimmageConfig? = nil, scrimmageRoundCount: Int? = nil, stationBlocks: PlanStationBlock? = nil) {
        self.id = id; self.position = position; self.type = type; self.name = name
        self.durationMinutes = durationMinutes; self.description = nil; self.coachingPoints = nil; self.helperName = nil
        self.scrimmageConfig = scrimmageConfig; self.scrimmageRoundCount = scrimmageRoundCount
        self.sublocations = nil; self.coach = nil; self.stationBlocks = stationBlocks
        self.equipment = []; self.checklistItems = []
    }

    /// The server's live updates (live_control_state) carry the plan without
    /// checklists or equipment, so those are kept from the full plan.
    func keepingExtras(from full: PlanActivity?) -> PlanActivity {
        guard let full else { return self }
        var a = self
        if a.checklistItems.isEmpty { a.checklistItems = full.checklistItems }
        if a.equipment.isEmpty { a.equipment = full.equipment }
        if let mine = a.stationBlocks?.stations {
            let theirs = full.stationBlocks?.stations ?? []
            a.stationBlocks?.stations = mine.map { station in
                var st = station
                if st.teamStaffId == nil { st.teamStaffId = theirs.first { $0.id == st.id && $0.coach == st.coach }?.teamStaffId }
                if st.stationEquipment == nil { st.stationEquipment = theirs.first { $0.id == st.id }?.stationEquipment }
                return st
            }
        }
        return a
    }

    /// PostgREST select for a practice's plan with its stations and leaders.
    static let selectColumns = "id,position,type,name,duration_minutes,description,coaching_points,helper_name,scrimmage_config,scrimmage_rounds,"
        + "sublocations(name),coach:team_staff!practice_activities_team_staff_id_fkey(first_name,last_name),"
        + "practice_activity_equipment(assets(name)),practice_activity_checklist_items(position,text),"
        + "station_blocks(rotate,station_duration_seconds,transition_duration_seconds,"
        + "stations(id,position,name,description,coaching_points,team_staff_id,helper_name,group_label,archived_at,"
        + "coach:team_staff!stations_team_staff_id_fkey(first_name,last_name),sublocations(name),"
        + "station_equipment(assets(name))))"

    var isBlock: Bool { type == "station_block" }
    var isScrimmage: Bool { type == "scrimmage" }
    var leader: String? {
        if let c = coach?.full, !c.isEmpty { return c }
        return helperName
    }
    var liveStations: [PlanStation] {
        (stationBlocks?.stations ?? []).filter { $0.archivedAt == nil }.sorted { $0.position < $1.position }
    }
    // Same defaults and minute rounding as fetchPracticesFull in supabase.js.
    var stationSeconds: Int { roundedMinutes(stationBlocks?.stationDurationSeconds, fallback: 600) }
    var transitionSeconds: Int { roundedMinutes(stationBlocks?.transitionDurationSeconds, fallback: 120) }
    var rotates: Bool { stationBlocks?.rotate ?? true }
    var equipmentNames: [String] { orderedUnique(equipment.compactMap(\.label)) }
    /// Everything the activity needs, stations included (PracticeDetail's Equipment Needed).
    var allEquipmentNames: [String] { orderedUnique(equipmentNames + liveStations.flatMap(\.equipmentNames)) }

    private func roundedMinutes(_ seconds: Int?, fallback: Int) -> Int {
        let s = (seconds ?? 0) == 0 ? fallback : seconds!
        return Int((Double(s) / 60).rounded()) * 60
    }
}

extension PlanActivity: Hashable {
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

struct IgnoredValue: Decodable {
    init(from decoder: Decoder) throws {}
}

struct PracticeHeader: Decodable {
    let name: String?
    let teams: PlaceName?
}

// Postgres timestamps come back with microseconds ("...:15.186588+00:00"),
// which ISO8601DateFormatter does not parse reliably, so trim to millis.
enum Timestamp {
    private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plain = ISO8601DateFormatter()

    static func string(_ date: Date) -> String { formatter.string(from: date) }

    static func parse(_ s: String?) -> Date? {
        guard var s = s else { return nil }
        if let dot = s.firstIndex(of: ".") {
            let fracEnd = s[dot...].firstIndex(where: { $0 == "+" || $0 == "-" || $0 == "Z" }) ?? s.endIndex
            let digits = s[s.index(after: dot)..<fracEnd]
            s.replaceSubrange(s.index(after: dot)..<fracEnd, with: String(digits.prefix(3)).padding(toLength: 3, withPad: "0", startingAt: 0))
            return formatter.date(from: s)
        }
        return plain.date(from: s)
    }
}
