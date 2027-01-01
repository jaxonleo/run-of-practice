import Foundation

// Rows the native screens read. Decoded with snake_case → camelCase (LiveAPI's
// decoder), and Codable so the last good copy can be cached on disk for
// launches with no signal.

struct Profile: Codable, Equatable {
    let id: String
    let email: String?
    let firstName: String?
    let lastName: String?
    var deactivatedAt: String? = nil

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
    // From get_teams_plan_status. Nil counts as covered: the server is the
    // real check, so a failed load never locks anyone out here.
    var planActive: Bool? = nil
    var delegationAllowed: Bool? = nil

    var isPaused: Bool { planActive == false }
    var timeZone: TimeZone { timezone.flatMap(TimeZone.init(identifier:)) ?? .current }
}

struct Player: Codable, Identifiable, Hashable {
    let id: String
    let teamId: String
    let firstName: String?
    let lastName: String?
    let jerseyNumber: String?
    let positions: [String]?
    var bats: String? = nil
    var throwHand: String? = nil
    var notes: String? = nil

    // `throws` is a Swift keyword, so the column maps to throwHand.
    enum CodingKeys: String, CodingKey {
        case id, teamId, firstName, lastName, jerseyNumber, positions, bats, notes
        case throwHand = "throws"
    }

    var name: String { [firstName, lastName].compactMap { $0 }.joined(separator: " ") }
}

struct StaffMember: Codable, Identifiable, Hashable {
    let id: String
    let teamId: String
    let userId: String?
    let firstName: String?
    let lastName: String?
    let role: String?
    var canBuildPractices: Bool? = nil
    var inviteEmail: String? = nil
    var headCoachSharesLibrary: Bool? = nil
    var assistantSharesLibrary: Bool? = nil
    var showOnHome: Bool? = nil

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
    var seriesId: String? = nil
    /// practice_activities(count): how many activities its plan has.
    var practiceActivities: [PlanCount]? = nil
    struct PlanCount: Codable, Hashable { let count: Int }
    /// Its live runs. Ending a practice completes the run, not the practice
    /// row, so this is how a finished one is known (as on the website).
    var practiceLiveSessions: [Run]? = nil
    struct Run: Codable, Hashable { let status: String }
    /// What players do when they arrive early.
    var prePracticeNotes: String? = nil

    var date: Date? { Timestamp.parse(scheduledAt) }
    var isCancelled: Bool { status == "cancelled" }
    var isCompleted: Bool { status == "completed" || practiceLiveSessions?.contains { $0.status == "completed" } == true }
}

/// One activity row, only what list screens need (count, rough length).
struct ActivitySummary: Codable, Hashable {
    struct Block: Codable, Hashable {
        struct Station: Codable, Hashable { let archivedAt: String? }
        let stationDurationSeconds: Int?
        let transitionDurationSeconds: Int?
        let stations: [Station]?
    }
    let practiceId: String
    let type: String
    let durationMinutes: Int?
    /// A station block's length comes from its stations, not durationMinutes.
    var stationBlocks: Block?

    /// actSecs in constants.js.
    var minutes: Int {
        guard type == "station_block" else { return durationMinutes ?? 10 }
        func mins(_ seconds: Int?, _ fallback: Int) -> Int {
            Int((Double((seconds ?? 0) == 0 ? fallback : seconds!) / 60).rounded())
        }
        let n = (stationBlocks?.stations ?? []).filter { $0.archivedAt == nil }.count
        return n * mins(stationBlocks?.stationDurationSeconds, 600) + max(0, n - 1) * mins(stationBlocks?.transitionDurationSeconds, 120)
    }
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
    let numGroups: Int?
    let organizationId: String?
    let ownerUserId: String?
    var position: Int = 0
    var isPrivate: Bool = false
    var copiedFromOwnerUserId: String?
    var copiedFromOrganizationId: String?
    var copiedFromCatalogId: String?
    /// Set on public-catalog drills (Explore), never on a coach's own.
    var sourceCatalogId: String?
    var skillTagIds: [String] = []
    var equipmentIds: [String] = []
    var sharedOrgIds: [String] = []

    /// Where a copied drill came from (the website's publisher filter):
    /// "self", "coach:<id>", "org:<id>" or "catalog:<id>".
    var publisherKey: String {
        if let id = copiedFromOwnerUserId { return "coach:\(id)" }
        if let id = copiedFromOrganizationId { return "org:\(id)" }
        if let id = copiedFromCatalogId { return "catalog:\(id)" }
        return "self"
    }
}

/// activity_library with its tags, equipment and org shares embedded.
struct DrillRow: Decodable {
    struct TagRef: Decodable { let skillTagId: String }
    struct AssetRef: Decodable { let assetId: String }
    struct OrgRef: Decodable { let organizationId: String }
    let id: String
    let name: String
    let sport: String
    let durationMinutes: Int?
    let description: String?
    let coachingPoints: String?
    let grouping: String?
    let numGroups: Int?
    let organizationId: String?
    let ownerUserId: String?
    let position: Int?
    let isPrivate: Bool?
    let copiedFromOwnerUserId: String?
    let copiedFromOrganizationId: String?
    let copiedFromCatalogId: String?
    let sourceCatalogId: String?
    let drillTags: [TagRef]?
    let activityLibraryEquipment: [AssetRef]?
    let activityLibraryOrgShares: [OrgRef]?

    static let select = "id,name,sport,duration_minutes,description,coaching_points,grouping,num_groups,organization_id,"
        + "owner_user_id,position,is_private,copied_from_owner_user_id,copied_from_organization_id,copied_from_catalog_id,source_catalog_id,"
        + "drill_tags(skill_tag_id),activity_library_equipment(asset_id),activity_library_org_shares(organization_id)"

    var drill: Drill {
        Drill(id: id, name: name, sport: sport, durationMinutes: durationMinutes, description: description,
              coachingPoints: coachingPoints, grouping: grouping, numGroups: numGroups, organizationId: organizationId,
              ownerUserId: ownerUserId, position: position ?? 0, isPrivate: isPrivate ?? false,
              copiedFromOwnerUserId: copiedFromOwnerUserId, copiedFromOrganizationId: copiedFromOrganizationId,
              copiedFromCatalogId: copiedFromCatalogId, sourceCatalogId: sourceCatalogId,
              skillTagIds: (drillTags ?? []).map(\.skillTagId),
              equipmentIds: (activityLibraryEquipment ?? []).map(\.assetId),
              sharedOrgIds: (activityLibraryOrgShares ?? []).map(\.organizationId))
    }
}

struct SkillTag: Codable, Identifiable, Hashable {
    let id: String
    let categoryId: String?
    let name: String
    var scope: String?
    var ownerUserId: String?
}

/// An assets row: team equipment or player gear.
struct Asset: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let type: String          // team_equipment | player_gear
    let sport: String?
    let ownerUserId: String?
    let organizationId: String?
    let acquired: Bool?
    var archivedAt: String?

    static let select = "id,name,type,sport,owner_user_id,organization_id,acquired,archived_at"
    var isGear: Bool { type == "player_gear" }
}

struct SkillCategory: Codable, Identifiable, Hashable {
    let id: String
    let sport: String?
    let name: String
    let sortOrder: Int?
}

/// Names the library rows show: equipment, and who a copied drill came from.
struct NamedRow: Codable, Hashable {
    let id: String
    let name: String?
}

struct CatalogRow: Codable, Hashable {
    let id: String
    let publisherName: String?
}

/// One drill's usage (get_drill_insight_summaries), for "Most used".
struct DrillUsage: Codable, Hashable {
    let libraryActivityId: String
    let completedUsesTrailing12Months: Int?
    let lastUsedAt: String?
}

struct Entitlement: Decodable {
    let state: String?
    var limitValue: Int? = nil
}

/// get_team_goal_report, only what Suggested needs: each skill category's
/// target and how far the team is from it.
struct GoalReport: Decodable {
    struct Skill: Decodable {
        let skillCategoryId: String?
        let targetPct: Double?
        let actualPct: Double?
        let plannedPct: Double?
    }
    struct Denominators: Decodable { let actualMinutesTotal: Double? }
    let skills: [Skill]?
    let denominators: Denominators?

    /// Target minus where the team is (actual, or planned before any actual
    /// history), never below zero; the website's categoryDeficits.
    var deficits: [String: Double] {
        let hasActual = (denominators?.actualMinutesTotal ?? 0) > 0
        var out: [String: Double] = [:]
        for s in skills ?? [] {
            guard let id = s.skillCategoryId, let target = s.targetPct else { continue }
            out[id] = max(0, target - ((hasActual ? s.actualPct : s.plannedPct) ?? 0))
        }
        return out
    }
}

/// The coach's own drill library, saved with the snapshot.
struct LibraryData: Codable {
    var drills: [Drill] = []
    var tags: [SkillTag] = []
    var categories: [SkillCategory] = []
    /// My own equipment, plus anything my drills point at.
    var assets: [Asset] = []
    /// Org names for "From …" labels and sharing.
    var orgs: [NamedRow] = []
    /// Organizations I'm on staff of (drills can be shared into them).
    var myOrgs: [NamedRow] = []
    var coaches: [NamedRow] = []
    var catalogs: [CatalogRow] = []
    var usage: [String: Int] = [:]
    /// get_my_entitlements feature keys that are not "full".
    var lockedFeatures: Set<String> = []
}

/// get_my_team_plan_status: how many teams of their own this coach's account
/// covers, and which one they picked.
struct PlanChoice: Codable {
    let limit: Int?
    let ownedActive: Int?
    let chosenTeamId: String?
    let nextSwitchAt: String?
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
    var library = LibraryData()
    var planChoice: PlanChoice?
    /// Getting Started: any practice planned, any practice finished (nil: not known yet).
    var hasPlanned: Bool?
    var hasCompleted: Bool?
    var loadedAt: Date?
}
