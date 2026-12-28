import Foundation

// Reads a pasted roster, the same way as src/roster.js on the website
// (both are checked against src/rosterPasteCases.json).
enum RosterParser {
    struct Entry: Equatable {
        var first = "", last = "", jersey = ""
        var positions: [String] = []
        var key: String { "\(first) \(last)".trimmingCharacters(in: .whitespaces).lowercased() }
    }

    static let maxPlayers = 60

    private static let header: [String: String] = [
        "first name": "first", "first": "first", "firstname": "first",
        "last name": "last", "last": "last", "lastname": "last", "surname": "last",
        "name": "name", "player": "name", "player name": "name", "full name": "name",
        "#": "jersey", "no": "jersey", "no.": "jersey", "number": "jersey", "jersey": "jersey", "jersey #": "jersey", "jersey number": "jersey",
        "position": "pos", "positions": "pos", "pos": "pos",
    ]

    private static func matches(_ s: String, _ pattern: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }
    private static func isNumber(_ s: String) -> Bool { matches(s, #"^#?[0-9]{1,3}$"#) }
    private static func clean(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.count > 1, t.hasPrefix("\""), t.hasSuffix("\"") { t = String(t.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces) }
        return t
    }
    private static func positions(in field: String, _ options: [String]) -> [String]? {
        var out: [String] = []
        for part in field.split(whereSeparator: { "/&".contains($0) }) {
            let word = part.trimmingCharacters(in: .whitespaces)
            guard let o = options.first(where: { $0.caseInsensitiveCompare(word) == .orderedSame }) else { return nil }
            if !out.contains(o) { out.append(o) }
        }
        return out.isEmpty ? nil : out
    }

    static func parse(_ text: String, positions options: [String]) -> [Entry] {
        var columns: [String]?
        var players: [Entry] = []
        for raw in text.components(separatedBy: .newlines) {
            // Bullets and list numbers ("1. Sam") aren't part of a name.
            let line = raw.replacingOccurrences(of: #"^\s*(?:[-*•]\s+|[0-9]{1,3}[.)]\s+)"#, with: "", options: .regularExpression)
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            let tabbed = line.contains("\t")
            let fields = line.split(omittingEmptySubsequences: false) { tabbed ? $0 == "\t" : ",;".contains($0) }.map { clean(String($0)) }
            if players.isEmpty, columns == nil, fields.filter({ !$0.isEmpty }).allSatisfy({ header[$0.lowercased()] != nil }) {
                columns = fields.map { header[$0.lowercased()] ?? "" }
                continue
            }
            var p = Entry()
            var names: [String] = []
            for (i, f) in fields.enumerated() where !f.isEmpty {
                let column = columns.flatMap { $0.indices.contains(i) ? $0[i] : nil } ?? ""
                if column == "first" { p.first = f; continue }
                if column == "last" { p.last = f; continue }
                if isNumber(f), p.jersey.isEmpty { p.jersey = f.replacingOccurrences(of: "#", with: ""); continue }
                if let pos = positions(in: f, options), column == "pos" || !names.isEmpty || !p.first.isEmpty || !p.last.isEmpty { p.positions = pos; continue }
                if column == "jersey" || column == "pos" { continue }
                names.append(f)
            }
            if p.first.isEmpty, p.last.isEmpty, let one = names.first {
                // A number beside the name with no comma: "12 Sam Lee", "Sam Lee #12".
                var parts = one.split(whereSeparator: \.isWhitespace).map(String.init)
                if p.jersey.isEmpty, parts.count > 1 {
                    if isNumber(parts[0]) { p.jersey = parts.removeFirst().replacingOccurrences(of: "#", with: "") }
                    else if isNumber(parts[parts.count - 1]) { p.jersey = parts.removeLast().replacingOccurrences(of: "#", with: "") }
                }
                // "Lee, Sam" is last name first; spreadsheet columns are first name first.
                if names.count > 1 {
                    let whole = parts.joined(separator: " ")
                    (p.first, p.last) = tabbed || !matches(line, #",\s"#) ? (whole, names[1]) : (names[1], whole)
                } else {
                    p.first = parts.first ?? ""
                    p.last = parts.dropFirst().joined(separator: " ")
                }
            }
            if p.first.isEmpty { p.first = p.last; p.last = "" }
            if p.first.contains(where: \.isLetter) { players.append(p) }
        }
        return players
    }
}
