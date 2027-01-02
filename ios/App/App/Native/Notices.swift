import Foundation

// Notices: everything Home asks a coach to look at or answer (an invite, a
// coach who joined or left, a station to plan). Each one has a stable id,
// a kind and the screen it leads to, so the same notice can later arrive as
// a push notification or sit in an in-app inbox and open the same place.
// Today they're built from the same tables the website's Home reads; a push
// would carry `kind`, `rowId` and `target.route`.

enum NoticeKind: String, Codable, Hashable {
    case teamInvite, orgInvite, addedToTeam, coachLeft, coachJoined, stationAssignment, unreviewedNote
}

/// Where a notice leads. `route` is the deep-link form a push would carry.
enum NoticeTarget: Hashable, Codable {
    case practice(String)
    case planStation(practiceId: String, stationId: String?)
    case team(String)
    case practiceHistory(teamId: String)

    var route: String {
        switch self {
        case .practice(let id): return "practice/\(id)"
        case .planStation(let p, let s): return "practice/\(p)/plan" + (s.map { "?station=\($0)" } ?? "")
        case .team(let id): return "team/\(id)"
        case .practiceHistory(let id): return "team/\(id)/history"
        }
    }
}

struct AppNotice: Identifiable, Hashable {
    let kind: NoticeKind
    let rowId: String
    let message: AttributedString
    let primary: String
    let secondary: String?
    /// Where the primary button leads after it's handled (nil: stay on Home).
    let primaryTarget: NoticeTarget?
    let secondaryTarget: NoticeTarget?
    let createdAt: Date?

    var id: String { "\(kind.rawValue):\(rowId)" }
}

// MARK: - Rows

private struct TeamRef: Decodable { let name: String? }
private struct OrgRef: Decodable { let name: String? }

private struct TeamInviteRow: Decodable {
    let id: String
    let teamId: String
    let role: String?
    let createdAt: String?
    let teams: TeamRef?
}

private struct OrgInviteRow: Decodable {
    let id: String
    let role: String?
    let teamRole: String?
    let createdAt: String?
    let organizations: OrgRef?
}

private struct WelcomeRow: Decodable {
    let id: String
    let teamId: String
    let addedBy: String?
    let createdAt: String?
}

private struct DepartureRow: Decodable {
    let id: String
    let teamId: String
    let departedName: String?
    let role: String?
    let leftAt: String?
    let teams: TeamRef?
}

private struct JoinRow: Decodable {
    let id: String
    let teamId: String
    let joinedName: String?
    let role: String?
    let joinedAt: String?
    let teams: TeamRef?
}

private struct StationNoticeRow: Decodable {
    struct PracticeRef: Decodable {
        let scheduledAt: String?
        let scheduledDurationMinutes: Int?
        let archivedAt: String?
    }
    let id: String
    let stationId: String?
    let practiceId: String
    let teamId: String
    let stationName: String?
    let practiceName: String?
    let createdAt: String?
    let teams: TeamRef?
    let practices: PracticeRef?
}

// Same labels as ROLE_LABELS / ORG_ROLE_LABELS on the website.
private func roleLabel(_ role: String?) -> String {
    switch role {
    case "head_coach": return "Head Coach"
    case "assistant_coach": return "Assistant Coach"
    case "manager": return "Manager"
    case "helper": return "Helper"
    case "director": return "Director"
    case "admin": return "Admin"
    default: return (role ?? "Coach").replacingOccurrences(of: "_", with: " ").capitalized
    }
}

private func article(_ word: String) -> String {
    guard let first = word.lowercased().first else { return "a" }
    return "aeiou".contains(first) ? "an" : "a"
}

/// "plain **bold** plain" → AttributedString with the bold runs.
private func message(_ parts: [(String, Bool)]) -> AttributedString {
    var out = AttributedString()
    for (text, bold) in parts {
        var run = AttributedString(text)
        if bold { run.inlinePresentationIntent = .stronglyEmphasized }
        out += run
    }
    return out
}

extension AppStore {
    /// Every open notice for this coach, newest first. Any one source that
    /// fails is skipped rather than hiding the rest.
    func loadNotices() async -> [AppNotice] {
        guard let api = try? await api() else { return [] }
        let email = data.profile?.email ?? ""
        let me = userId

        async let teamInvites: [TeamInviteRow] = email.isEmpty ? [] : api.select("team_invites", [
            "select": "id,team_id,role,created_at,teams(name)", "status": "eq.pending", "email": "ilike.\(email)"])
        async let orgInvites: [OrgInviteRow] = email.isEmpty ? [] : api.select("org_invites", [
            "select": "id,role,team_role,created_at,organizations(name)", "status": "eq.pending", "email": "ilike.\(email)"])
        async let welcomes: [WelcomeRow] = api.select("team_staff", [
            "select": "id,team_id,added_by,created_at", "user_id": "eq.\(me)", "archived_at": "is.null",
            "added_by": "not.is.null", "welcomed_at": "is.null"])
        async let departures: [DepartureRow] = api.select("team_departures", [
            "select": "id,team_id,departed_name,role,left_at,teams(name)", "acknowledged_at": "is.null", "order": "left_at.desc"])
        async let joins: [JoinRow] = api.select("team_join_notices", [
            "select": "id,team_id,joined_name,role,joined_at,teams(name)", "acknowledged_at": "is.null", "order": "joined_at.desc"])
        async let stations: [StationNoticeRow] = api.select("station_assignment_notices", [
            "select": "id,station_id,practice_id,team_id,station_name,practice_name,created_at,teams(name),"
                + "practices(scheduled_at,scheduled_duration_minutes,archived_at)",
            "acknowledged_at": "is.null", "order": "created_at.desc"])
        // Reviewing a note is the head coach's (or manager's) job, as on the website.
        let managed = homeTeams.map(\.id).filter { canManage(teamId: $0) }
        async let unreviewed: [String] = managed.isEmpty ? [] : api.rpc("get_teams_with_unviewed_notes", ["p_team_ids": managed])

        var out: [AppNotice] = []
        for i in (try? await teamInvites) ?? [] {
            let role = roleLabel(i.role)
            out.append(AppNotice(kind: .teamInvite, rowId: i.id,
                                 message: message([("You've been invited to join ", false), (i.teams?.name ?? "a team", true),
                                                   (" as \(article(role)) \(role).", false)]),
                                 primary: "Accept", secondary: "Decline", primaryTarget: .team(i.teamId), secondaryTarget: nil,
                                 createdAt: Timestamp.parse(i.createdAt)))
        }
        for i in (try? await orgInvites) ?? [] {
            let role = roleLabel(i.role ?? "director")
            out.append(AppNotice(kind: .orgInvite, rowId: i.id,
                                 message: message([("You've been invited to help lead ", false), (i.organizations?.name ?? "an organization", true),
                                                   (" as \(article(role)) \(role)" + (i.teamRole != nil ? ", with a team role waiting for you once you accept." : "."), false)]),
                                 primary: "Accept", secondary: "Decline", primaryTarget: nil, secondaryTarget: nil,
                                 createdAt: Timestamp.parse(i.createdAt)))
        }
        for w in (try? await welcomes) ?? [] {
            let teamName = team(w.teamId)?.name ?? "a team"
            let adder = data.staff.first { $0.teamId == w.teamId && $0.userId?.lowercased() == w.addedBy?.lowercased() }?.name
            out.append(AppNotice(kind: .addedToTeam, rowId: w.id,
                                 message: message([("You've been added to ", false), (teamName, true),
                                                   (" by \(adder.flatMap { $0.isEmpty ? nil : $0 } ?? "a coach").", false)]),
                                 primary: "OK", secondary: "View team", primaryTarget: nil, secondaryTarget: .team(w.teamId),
                                 createdAt: Timestamp.parse(w.createdAt)))
        }
        for d in (try? await departures) ?? [] {
            out.append(AppNotice(kind: .coachLeft, rowId: d.id,
                                 message: message([(d.departedName ?? "A coach", true), (" (\(roleLabel(d.role))) left ", false),
                                                   (d.teams?.name ?? "your team", true), (".", false)]),
                                 primary: "Acknowledge", secondary: "View coaches", primaryTarget: nil, secondaryTarget: .team(d.teamId),
                                 createdAt: Timestamp.parse(d.leftAt)))
        }
        for j in (try? await joins) ?? [] {
            let role = roleLabel(j.role)
            out.append(AppNotice(kind: .coachJoined, rowId: j.id,
                                 message: message([(j.joinedName ?? "A coach", true), (" accepted your invite to ", false),
                                                   (j.teams?.name ?? "your team", true), (" as \(article(role)) \(role).", false)]),
                                 primary: "View coaches", secondary: "Dismiss", primaryTarget: .team(j.teamId), secondaryTarget: nil,
                                 createdAt: Timestamp.parse(j.joinedAt)))
        }
        // As on the website: once the practice has ended or was deleted
        // there's nothing left to plan, so the notice isn't shown.
        let now = Date()
        for s in (try? await stations) ?? [] {
            if let p = s.practices {
                if p.archivedAt != nil { continue }
                if let start = Timestamp.parse(p.scheduledAt),
                   start.addingTimeInterval(TimeInterval((p.scheduledDurationMinutes ?? 0) * 60)) <= now { continue }
            }
            out.append(AppNotice(kind: .stationAssignment, rowId: s.id,
                                 message: message([("You've been asked to plan ", false), (s.stationName ?? "a station", true),
                                                   (" for ", false), (s.practiceName ?? "a practice", true),
                                                   (" (\(s.teams?.name ?? team(s.teamId)?.name ?? "")).", false)]),
                                 primary: "Plan my station", secondary: "Dismiss",
                                 primaryTarget: .planStation(practiceId: s.practiceId, stationId: s.stationId), secondaryTarget: nil,
                                 createdAt: Timestamp.parse(s.createdAt)))
        }
        // One at a time, after everything that has a date. It stays until the
        // practice is opened in History, or Ignore clears it for the team.
        let waiting = Set(((try? await unreviewed) ?? []).map { $0.lowercased() })
        if let t = homeTeams.first(where: { waiting.contains($0.id.lowercased()) }) {
            out.append(AppNotice(kind: .unreviewedNote, rowId: t.id,
                                 message: message([("A practice note from ", false), (t.name, true),
                                                   ("'s history hasn't been reviewed yet.", false)]),
                                 primary: "Review practice history", secondary: "Ignore",
                                 primaryTarget: .practiceHistory(teamId: t.id), secondaryTarget: nil, createdAt: nil))
        }
        return out.sorted { ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) }
    }

    /// Handle a notice's button. Returns a message the server sent back when
    /// the action was refused (e.g. the team is full on its plan).
    func respond(to notice: AppNotice, primary: Bool) async throws {
        let api = try await api()
        switch notice.kind {
        case .teamInvite:
            try await api.call(primary ? "accept_team_invite" : "decline_team_invite", ["p_invite_id": notice.rowId])
        case .orgInvite:
            try await api.call(primary ? "accept_org_invite" : "decline_org_invite", ["p_invite_id": notice.rowId])
        case .addedToTeam:
            try await api.call("mark_team_staff_welcomed", ["p_team_staff_id": notice.rowId])
        case .coachLeft:
            try await api.call("acknowledge_team_departure", ["p_departure_id": notice.rowId])
        case .coachJoined:
            try await api.call("acknowledge_team_join_notice", ["p_notice_id": notice.rowId])
        case .stationAssignment:
            try await api.call("acknowledge_station_assignment_notice", ["p_notice_id": notice.rowId])
        case .unreviewedNote:
            // Reviewing happens in History, which marks each practice as it's opened.
            if !primary { try await api.call("ignore_team_practice_notes", ["p_team_id": notice.rowId]) }
        }
        if notice.kind == .teamInvite || notice.kind == .orgInvite { await refresh() }
    }
}

/// A team-full refusal on accepting an invite reads as the website's T2a
/// notice, without any pricing or upgrade wording (App Store rules).
func noticeErrorMessage(_ error: Error) -> String {
    let text = error.localizedDescription
    if text.contains("ENTITLEMENT") || text.localizedCaseInsensitiveContains("staff") && text.localizedCaseInsensitiveContains("limit") {
        return "This team has no room for another coach right now. Ask the head coach to make room, then accept again."
    }
    return text.isEmpty ? "Something went wrong. Try again." : text
}
