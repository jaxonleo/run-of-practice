import SwiftUI

/// Add a whole roster at once: paste, check what was read, save. Everyone
/// goes in with one request, so it's all of them or none.
struct RosterPasteView: View {
    @ObservedObject var store: AppStore
    let team: Team
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var swapped = false
    @State private var skipped: Set<Int> = []
    @State private var saving = false
    @State private var error: String?
    @FocusState private var typing: Bool

    private struct Row: Identifiable {
        let id: Int
        let entry: RosterParser.Entry
        let duplicate: Bool
    }

    private var rows: [Row] {
        var seen = Set(store.players(of: team.id).map { "\($0.firstName ?? "") \($0.lastName ?? "")".trimmingCharacters(in: .whitespaces).lowercased() })
        return RosterParser.parse(text, positions: RosterRules.positions(team.sport)).enumerated().map { i, read in
            var e = read
            if swapped, !e.last.isEmpty { (e.first, e.last) = (e.last, e.first) }
            return Row(id: i, entry: e, duplicate: !seen.insert(e.key).inserted)
        }
    }

    var body: some View {
        let rows = rows
        let adding = rows.filter { !$0.duplicate && !skipped.contains($0.id) }.map(\.entry)
        let tooMany = adding.count > RosterParser.maxPlayers
        NavigationStack {
            List {
                ROPSection {
                    // Not a TextField: Return there closes the keyboard instead of
                    // starting the next player's line.
                    TextEditor(text: $text)
                        .scrollContentBackground(.hidden).frame(height: 150)
                        .overlay(alignment: .topLeading) {
                            if text.isEmpty {
                                Text("Sam Lee, 12\nAva Cruz, 7\nMo Diaz").foregroundStyle(ROP.textDim)
                                    .padding(.horizontal, 5).padding(.vertical, 8).allowsHitTesting(false).accessibilityHidden(true)
                            }
                        }
                        .accessibilityLabel("Players, one on each line").focused($typing).autocorrectionDisabled().textInputAutocapitalization(.words)
                        .onChange(of: text) { skipped = [] }
                    PasteButton(payloadType: String.self) { items in
                        let pasted = items.joined(separator: "\n")
                        Task { @MainActor in text = text.isEmpty ? pasted : text + "\n" + pasted; typing = false }
                    }
                } header: { SectionLabel("One player on each line") } footer: {
                    Text("Type it, or copy from a spreadsheet or email. Numbers and positions are optional.")
                }
                if !rows.isEmpty {
                    ROPSection {
                        ForEach(rows) { row in
                            let off = row.duplicate || skipped.contains(row.id)
                            HStack {
                                Text((row.entry.jersey.isEmpty ? "" : "#\(row.entry.jersey) ") + "\(row.entry.first) \(row.entry.last)"
                                     + (row.entry.positions.isEmpty ? "" : " · " + row.entry.positions.joined(separator: "/")))
                                    .font(.barlow(16, .semibold)).strikethrough(off).foregroundStyle(off ? ROP.textDim : ROP.ink)
                                Spacer()
                                if row.duplicate {
                                    Text("Already added").font(.barlow(13)).foregroundStyle(ROP.textDim)
                                } else {
                                    Button(skipped.contains(row.id) ? "Add back" : "Leave out") { skipped.formSymmetricDifference([row.id]) }
                                        .buttonStyle(.ropSmallGhost)
                                }
                            }
                        }
                        Button("Swap first and last names") { swapped.toggle() }
                    } header: { SectionLabel("\(adding.count) to add") }
                }
                if tooMany { ROPSection { Text("That's more than \(RosterParser.maxPlayers) players. Add them in smaller groups.").foregroundStyle(ROP.danger) } }
                if let error { ROPSection { Text(error).foregroundStyle(ROP.danger) } }
            }
            .ropForm()
            .navigationTitle("Paste a roster")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Adding…" : (adding.isEmpty ? "Add" : "Add \(adding.count)")) { save(adding) }.fontWeight(.bold)
                        .disabled(saving || adding.isEmpty || tooMany)
                }
            }
        }
        .tint(ROP.field)
        .interactiveDismissDisabled(saving || !text.isEmpty)
        .onAppear { typing = true }
    }

    private func save(_ players: [RosterParser.Entry]) {
        saving = true; error = nil
        Task {
            do {
                try await store.addPlayers(teamId: team.id, players)
                dismiss()
            } catch { self.error = "Couldn't add them. Nothing was saved, so you can try again." }
            saving = false
        }
    }
}

extension AppStore {
    func addPlayers(teamId: String, _ players: [RosterParser.Entry]) async throws {
        try await api().insertRows("players", players.map { p -> [String: Any] in
            ["team_id": teamId, "first_name": p.first, "last_name": p.last,
             "jersey_number": p.jersey.isEmpty ? NSNull() : p.jersey as Any, "positions": p.positions]
        })
        await refresh()
    }
}
