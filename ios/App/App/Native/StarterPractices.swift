import Foundation

// Ready-made practices, in starter-practices.json (written with the
// website's copy by scripts/build_starter_practices.mjs). They carry their
// own drill text and never count toward library or template limits.
struct StarterPractice: Decodable, Identifiable {
    struct Drill: Decodable {
        let name: String
        let description: String?
        let coachingPoints: String?
        let grouping: String?
        let numGroups: Int?
    }
    struct Item: Decodable {
        let type: String
        let name: String
        let minutes: Int?
        let items: [String]?
        let description: String?
        let coachingPoints: String?
        let grouping: String?
        let numGroups: Int?
        let stationMinutes: Int?
        let transitionMinutes: Int?
        let stations: [Drill]?
    }
    let id: String
    let sport: String
    let name: String
    let about: String
    let minutes: Int
    let activities: [Item]

    static let all: [StarterPractice] = {
        guard let url = Bundle.main.url(forResource: "starter-practices", withExtension: "json"), let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([StarterPractice].self, from: data)) ?? []
    }()

    /// The ones for a sport, or the plain outline for a sport without its own.
    static func forSport(_ sport: String?) -> [StarterPractice] {
        let own = all.filter { $0.sport == sport }
        return own.isEmpty ? all.filter { $0.sport == "General" } : own
    }

    static func hasDrills(_ sport: String) -> Bool { all.contains { $0.sport == sport && sport != "General" } }

    func builderActivities(lead: String?) -> [BuilderActivity] {
        activities.map { a in
            var b = BuilderActivity(type: a.type, name: a.name, minutes: a.minutes ?? 10, description: a.description,
                                    coachingPoints: a.coachingPoints, grouping: a.grouping ?? "whole", numGroups: a.numGroups)
            b.items = a.items ?? []
            if a.type == "station_block" {
                b.stationMinutes = a.stationMinutes ?? 8
                b.transitionMinutes = a.transitionMinutes ?? 2
                b.stations = (a.stations ?? []).map {
                    var s = BuilderStation(name: $0.name, description: $0.description, coachingPoints: $0.coachingPoints)
                    s.grouping = $0.grouping ?? "whole"
                    s.numGroups = $0.numGroups
                    return s
                }
            } else { b.coachId = lead }
            return b
        }
    }

    // MARK: Sample practice

    /// As the live screen reads a plan.
    var livePlan: [PlanActivity] {
        let rows: [[String: Any]] = activities.enumerated().map { i, a in
            var row: [String: Any] = ["id": "sample-\(i)", "position": i, "type": a.type, "name": a.name]
            row["durationMinutes"] = a.minutes
            row["description"] = a.description
            row["coachingPoints"] = a.coachingPoints
            row["practiceActivityChecklistItems"] = (a.items ?? []).enumerated().map { ["position": $0.offset, "text": $0.element] as [String: Any] }
            if let stations = a.stations {
                row["stationBlocks"] = [
                    "rotate": true, "stationDurationSeconds": (a.stationMinutes ?? 8) * 60, "transitionDurationSeconds": (a.transitionMinutes ?? 2) * 60,
                    "stations": stations.enumerated().map { j, s -> [String: Any] in
                        ["id": "sample-\(i)-\(j)", "position": j, "name": s.name, "description": s.description ?? "", "coachingPoints": s.coachingPoints ?? ""]
                    },
                ] as [String: Any]
            }
            return row
        }
        guard let data = try? JSONSerialization.data(withJSONObject: rows) else { return [] }
        return (try? JSONDecoder().decode([PlanActivity].self, from: data)) ?? []
    }

    /// Made-up players in the groups this activity needs.
    func sampleDetail(for activityId: String?) -> LiveDetail {
        let names = ["Alex R", "Bailey T", "Casey M", "Drew S", "Emery L", "Finley K", "Gray P", "Harper D", "Indy W", "Jordan B", "Kai N", "Logan F"]
        let ids = names.indices.map { "player-\($0)" }
        let index = activityId.flatMap { Int($0.dropFirst("sample-".count)) } ?? 0
        let a = activities.indices.contains(index) ? activities[index] : nil
        let count = a?.stations?.count ?? (a?.grouping == "partners" ? 6 : (a?.grouping == "groups" ? a?.numGroups ?? 2 : 0))
        return LiveDetail(
            activityId: activityId, teamId: nil, presentIds: ids, statuses: nil,
            players: Dictionary(uniqueKeysWithValues: zip(ids, names).map { id, name in
                (id, LiveDetail.Person(firstName: String(name.dropLast(2)), lastInitial: String(name.suffix(1)), jerseyNumber: nil))
            }),
            groups: (0..<count).map { g in LiveDetail.Group(groupNumber: g + 1, playerIds: ids.enumerated().filter { $0.offset % count == g }.map(\.element)) },
            focus: [:], scrimmage: nil, benchmarks: nil)
    }

    static let sampleDoneKey = "rop.samplePracticeSeen"
}

extension LivePresenter {
    /// The live screen on a ready-made plan with made-up players. Nothing
    /// leaves the phone, so it needs no team and no signal.
    func startSample(sport: String?) {
        guard flow == nil, let plan = StarterPractice.all.first(where: { $0.sport == sport }) ?? StarterPractice.all.first else { return }
        UserDefaults.standard.set(true, forKey: StarterPractice.sampleDoneKey)
        let s = LiveStore(sample: plan)
        s.onClose = { [weak self] _ in self?.close() }
        flow = Flow(id: s.practiceId, screen: .live(s))
        s.start()
    }
}
