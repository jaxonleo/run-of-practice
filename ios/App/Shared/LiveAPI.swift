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

    struct Failure: Error, LocalizedError {
        let message: String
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

    private func sendRaw(_ base: URLRequest) async throws -> Data {
        var request = base
        request.timeoutInterval = 10
        request.setValue(anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            throw Failure(message: (body?["message"] as? String) ?? "Request failed (\(status))")
        }
        return data
    }
}

// MARK: - Rows

struct LiveSessionRow: Decodable, Equatable {
    let id: String
    let status: String
    let controllerUserId: String
    let version: Int
    let currentPracticeActivityId: String?
    let currentRotationNumber: Int?
    let inTransition: Bool
    let inBlockIntro: Bool
    let currentPhaseStartedAt: String?
    let pausedAt: String?
    let totalPausedSeconds: Int
    let scrimmageRoundIdx: Int?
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

    var leader: String? {
        if let c = coach?.full, !c.isEmpty { return c }
        return helperName
    }
}

struct PlanStationBlock: Decodable, Equatable {
    let rotate: Bool?
    let stationDurationSeconds: Int?
    let transitionDurationSeconds: Int?
    let stations: [PlanStation]?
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
    let stationBlocks: PlanStationBlock?

    enum CodingKeys: String, CodingKey {
        case id, position, type, name, durationMinutes, description, coachingPoints, helperName
        case scrimmageConfig, scrimmageRounds, sublocations, coach, stationBlocks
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
    }

    /// PostgREST select for a practice's plan with its stations and leaders.
    static let selectColumns = "id,position,type,name,duration_minutes,description,coaching_points,helper_name,scrimmage_config,scrimmage_rounds,"
        + "sublocations(name),coach:team_staff!practice_activities_team_staff_id_fkey(first_name,last_name),"
        + "station_blocks(rotate,station_duration_seconds,transition_duration_seconds,"
        + "stations(id,position,name,description,coaching_points,helper_name,group_label,archived_at,"
        + "coach:team_staff!stations_team_staff_id_fkey(first_name,last_name),sublocations(name)))"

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

    private func roundedMinutes(_ seconds: Int?, fallback: Int) -> Int {
        let s = (seconds ?? 0) == 0 ? fallback : seconds!
        return Int((Double(s) / 60).rounded()) * 60
    }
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
