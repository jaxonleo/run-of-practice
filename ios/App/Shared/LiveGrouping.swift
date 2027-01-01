import Foundation

// Moving players between groups, partners and stations during a practice.
// A change is kept as what the coach did ("put Avery in group 2"), not as the
// finished groups, so it can be applied again to whatever the server has by
// the time it is saved: two coaches moving different players both count.

struct LiveGroup: Decodable, Equatable {
    /// For a station block, the station (from 1) this group starts at.
    let groupNumber: Int
    var playerIds: [String]
}

enum GroupEdit: Equatable {
    /// Into a group, made if it isn't there.
    case move(String, to: Int)
    case swap(String, String)
    case takeOut(String)
    /// Into whichever group has the fewest players here, unless already in one.
    /// A station with nobody at it counts; a drill's group everyone has left doesn't.
    case placeSmallest(String, stations: Bool)
    case replace([LiveGroup])
}

enum LiveGrouping {
    static func apply(_ edits: [GroupEdit], to groups: [LiveGroup], isHere: (String) -> Bool = { _ in true }) -> [LiveGroup] {
        edits.reduce(groups.sorted { $0.groupNumber < $1.groupNumber }) { apply($1, to: $0, isHere) }
    }

    private static func apply(_ edit: GroupEdit, to groups: [LiveGroup], _ isHere: (String) -> Bool) -> [LiveGroup] {
        var out = groups
        func remove(_ id: String) { for i in out.indices { out[i].playerIds.removeAll { $0 == id } } }
        switch edit {
        case .move(let id, let number):
            if out.first(where: { $0.groupNumber == number })?.playerIds.contains(id) == true { return out }
            remove(id)
            if let i = out.firstIndex(where: { $0.groupNumber == number }) { out[i].playerIds.append(id) }
            else {
                out.append(LiveGroup(groupNumber: number, playerIds: [id]))
                out.sort { $0.groupNumber < $1.groupNumber }
            }
        case .swap(let a, let b):
            guard let i = out.firstIndex(where: { $0.playerIds.contains(a) }), let j = out.firstIndex(where: { $0.playerIds.contains(b) }), i != j,
                  let m = out[i].playerIds.firstIndex(of: a), let n = out[j].playerIds.firstIndex(of: b) else { return out }
            out[i].playerIds[m] = b
            out[j].playerIds[n] = a
        case .takeOut(let id):
            remove(id)
        case .placeSmallest(let id, let stations):
            guard !out.isEmpty, !out.contains(where: { $0.playerIds.contains(id) }) else { return out }
            let counts = out.map { $0.playerIds.filter(isHere).count }
            let open = out.indices.filter { stations || counts[$0] > 0 }
            guard let i = (open.isEmpty ? Array(out.indices) : open).min(by: { counts[$0] < counts[$1] }) else { return out }
            out[i].playerIds.append(id)
        case .replace(let new):
            return new.sorted { $0.groupNumber < $1.groupNumber }
        }
        return out
    }

    /// Players (already in the order wanted) into pairs; an odd one out makes a three.
    static func partners(_ ids: [String]) -> [LiveGroup] {
        var groups = stride(from: 0, to: ids.count, by: 2).map { Array(ids[$0..<min($0 + 2, ids.count)]) }
        if groups.count > 1, let last = groups.last, last.count == 1 { groups.removeLast(); groups[groups.count - 1] += last }
        return number(groups)
    }

    /// Players dealt into n groups (every one of them, even if some are empty).
    static func deal(_ ids: [String], into n: Int) -> [LiveGroup] {
        guard n > 0 else { return [] }
        return number((0..<n).map { g in ids.enumerated().filter { $0.offset % n == g }.map(\.element) })
    }

    private static func number(_ groups: [[String]]) -> [LiveGroup] {
        groups.enumerated().map { LiveGroup(groupNumber: $0.offset + 1, playerIds: $0.element) }
    }
}
