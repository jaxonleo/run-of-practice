import Foundation

// Rows the native screens read. Decoded with snake_case → camelCase (LiveAPI's
// decoder), and Codable so the last good copy can be cached on disk for
// launches with no signal.

struct Profile: Codable, Equatable {
    let id: String
    let email: String?
    let firstName: String?
    let lastName: String?

    var displayName: String {
        let full = [firstName, lastName].compactMap { $0 }.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return full.isEmpty ? (email ?? "Coach") : full
    }
    var needsName: Bool { (firstName ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
}

struct Team: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let sport: String?
    let timezone: String?
    let colorPrimary: String?
    let organizationId: String?
    let ownerUserId: String?

    var timeZone: TimeZone { timezone.flatMap(TimeZone.init(identifier:)) ?? .current }
}

struct Player: Codable, Identifiable, Hashable {
    let id: String
    let teamId: String
    let firstName: String?
    let lastName: String?
    let jerseyNumber: String?
    let positions: [String]?

    var name: String { [firstName, lastName].compactMap { $0 }.joined(separator: " ") }
}

struct StaffMember: Codable, Identifiable, Hashable {
    let id: String
    let teamId: String
    let userId: String?
    let firstName: String?
    let lastName: String?
    let role: String?

    var name: String { [firstName, lastName].compactMap { $0 }.joined(separator: " ").trimmingCharacters(in: .whitespaces) }
    // Same labels as ROLE_LABELS in constants.js.
    var roleLabel: String {
        switch role {
        case "head_coach": return "Head Coach"
        case "assistant_coach": return "Assistant Coach"
        case "manager": return "Manager"
        case "helper": return "Helper"
        default: return (role ?? "").replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}

struct Practice: Codable, Identifiable, Hashable {
    let id: String
    let teamId: String
    let name: String?
    let status: String
    let scheduledAt: String?
    let scheduledDurationMinutes: Int?
    let locationNameSnapshot: String?

    var date: Date? { Timestamp.parse(scheduledAt) }
    var isCompleted: Bool { status == "completed" }
}

/// One activity row, only what list screens need (count, rough length).
struct ActivitySummary: Codable, Hashable {
    let practiceId: String
    let type: String
    let durationMinutes: Int?
}

struct LiveSessionSummary: Codable, Identifiable, Hashable {
    let id: String
    let practiceId: String
    let status: String
    let controllerUserId: String
    let createdAt: String
    /// Nil while the practice is still in Practice Setup (attendance taken,
    /// nothing running yet).
    let setupConfirmedAt: String?

    var inSetup: Bool { setupConfirmedAt == nil }
}

struct Drill: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let sport: String
    let durationMinutes: Int?
    let description: String?
    let coachingPoints: String?
    let grouping: String?
    let organizationId: String?
    let ownerUserId: String?
}

/// Everything the tabs show, saved whole after each successful load.
struct Snapshot: Codable {
    var profile: Profile?
    var teams: [Team] = []
    var players: [Player] = []
    var staff: [StaffMember] = []
    var practices: [Practice] = []
    var activities: [ActivitySummary] = []
    var liveSessions: [LiveSessionSummary] = []
    var drills: [Drill] = []
    var loadedAt: Date?
}
