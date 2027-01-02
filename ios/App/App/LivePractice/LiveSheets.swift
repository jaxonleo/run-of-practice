import SwiftUI

// The live screen's sheets: the whole plan (jump to any activity),
// attendance during practice, a quick note with @player tags, and the
// end-of-practice screen.

// MARK: - Overview

struct OverviewSheet: View {
    @ObservedObject var store: LiveStore
    @Environment(\.dismiss) private var dismiss
    @State private var preview: PlanActivity?

    var body: some View {
        NavigationStack {
            OverviewList(store: store) { preview = $0 }
                .navigationTitle("Run of Practice")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
                .navigationDestination(item: $preview) { act in
                    ActivityPreview(store: store, activityId: act.id) { dismiss() }
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
                }
        }
        .preferredColorScheme(.dark)
    }
}

/// The whole plan; a tap looks at any activity without moving the practice.
/// A sheet on iPhone, always beside the clock on a wide iPad.
struct OverviewList: View {
    @ObservedObject var store: LiveStore
    var open: (PlanActivity) -> Void

    var body: some View {
        List {
            ForEach(Array(store.activities.enumerated()), id: \.element.id) { i, act in
                Button { open(act) } label: { row(i, act) }
                    .listRowBackground(i == store.index ? Palette.field.opacity(0.35) : Palette.card)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Palette.background)
    }

    private func row(_ i: Int, _ act: PlanActivity) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(i < store.index ? Palette.field : (i == store.index ? Palette.accent : Palette.background))
                if i < store.index {
                    Image(systemName: "checkmark").font(.system(size: 12, weight: .heavy))
                } else {
                    Text("\(i + 1)").font(.system(size: 13, weight: .heavy))
                }
            }
            .frame(width: 28, height: 28)
            .foregroundColor(i == store.index ? .black : .white)
            VStack(alignment: .leading, spacing: 2) {
                Text(act.name ?? "Untitled").font(.system(size: 17, weight: .semibold)).foregroundColor(.white)
                let kind = act.isBlock ? "\(act.liveStations.count) stations" : (act.isScrimmage ? "Scrimmage" : nil)
                let sub = [kind, act.leader].compactMap { $0 }.filter { !$0.isEmpty }
                if !sub.isEmpty {
                    Text(sub.joined(separator: "  ·  ")).font(.system(size: 13)).foregroundColor(Palette.muted)
                }
            }
            Spacer()
            if i == store.index {
                Text("NOW").font(.system(size: 11, weight: .heavy)).tracking(1.2).foregroundColor(Palette.accent)
            } else {
                Text("\(LiveSheets.seconds(act) / 60)m").font(.system(size: 14, weight: .semibold).monospacedDigit())
                    .foregroundColor(Palette.muted)
            }
            Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold)).foregroundColor(Palette.muted)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows it without moving the practice")
    }
}

enum LiveSheets {
    static func seconds(_ a: PlanActivity) -> Int {
        if a.isBlock {
            let n = a.liveStations.count
            return n * a.stationSeconds + (a.rotates ? max(0, n - 1) * a.transitionSeconds : 0)
        }
        return (a.durationMinutes ?? 0) * 60
    }
}

// MARK: - Attendance

struct AttendanceSheet: View {
    @ObservedObject var store: LiveStore
    @State private var card: PlayerCardTarget?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if store.roster.isEmpty {
                    Text("Loading the roster…").foregroundColor(Palette.muted).listRowBackground(Palette.card)
                }
                ForEach(store.roster, id: \.self) { id in
                    HStack {
                        // The name opens their card; only the picker marks them.
                        Button { card = PlayerCardTarget(playerId: id, activityId: store.current?.id) } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 5) {
                                    Text(store.playerName(id)).font(.system(size: 17, weight: .semibold)).foregroundColor(.white)
                                    if !store.isSample { Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundColor(Palette.muted) }
                                }
                                if let said = store.said[id], said != .out {
                                    Text(said.label).font(.system(size: 12, weight: .semibold)).foregroundColor(.orange)
                                } else if let n = store.detail?.players[id]?.jerseyNumber, !n.isEmpty {
                                    Text("#\(n)").font(.system(size: 12)).foregroundColor(Palette.muted)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).disabled(store.isSample)
                        .accessibilityHint("Opens their player card")
                        Picker("Attendance for \(store.playerName(id))", selection: Binding(
                            get: { store.status(of: id) }, set: { store.mark(id, $0) })) {
                            Text("Here").tag("present")
                            Text("Absent").tag("absent")
                            Text("Left").tag("left_early")
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 200)
                    }
                    .listRowBackground(Palette.card)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.background)
            .sheet(item: $card) { LivePlayerCard(store: store, target: $0) }
            .task { await store.loadSaid() }
            .navigationTitle("Attendance \(store.presentCount ?? 0)/\(store.rosterCount)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - Note

/// A note's text with @player tagging: type @ and a name, pick from the
/// suggestions, and the player is tagged (note_player_tags) as well as named.
struct TaggedNoteField: View {
    @ObservedObject var store: LiveStore
    @Binding var text: String
    @Binding var tagged: [String]
    var placeholder = "What did you see?"
    var focused: FocusState<Bool>.Binding

    /// The @word being typed at the end of the note, if any.
    private var mentionQuery: String? {
        guard let at = text.lastIndex(of: "@") else { return nil }
        let q = text[text.index(after: at)...]
        guard q.allSatisfy({ $0.isLetter }), at == text.startIndex || text[text.index(before: at)].isWhitespace else { return nil }
        return String(q)
    }

    /// Everyone, or whoever matches the @name being typed.
    private var shown: [String] {
        guard let q = mentionQuery?.lowercased(), !q.isEmpty else { return store.roster }
        let found = store.roster.filter { store.playerName($0).lowercased().contains(q) }
        return found.isEmpty ? store.roster : found
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(placeholder, text: $text, axis: .vertical)
                .lineLimit(2...8)
                .font(.system(size: 17))
                .padding(12)
                .background(Palette.card)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .focused(focused)
            if !store.roster.isEmpty {
                LiveLabel(tagged.isEmpty ? "Tap to tag players" : "\(tagged.count) tagged")
                ScrollView {
                    FlowLayout(spacing: 7) { ForEach(shown, id: \.self) { chip($0) } }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                // Room for about three and a half rows, so it's clear there's more to scroll to.
                .frame(height: min(rows * 43, 146))
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            }
        }
    }

    @State private var width: CGFloat = 340
    /// How many lines the names take, near enough to size the list.
    private var rows: CGFloat {
        let total = shown.reduce(CGFloat(0)) { $0 + CGFloat(store.playerName($1).count) * 9 + 31 }
        return max(1, (total / max(200, width - 50)).rounded(.up))
    }

    private func chip(_ id: String) -> some View {
        let on = tagged.contains(id)
        return Button { on ? untag(id) : tag(id) } label: {
            Text(store.playerName(id)).font(.system(size: 16, weight: .semibold))
                .foregroundColor(on ? .black : .white)
                .padding(.horizontal, 12).frame(height: 36)
                .background(on ? Palette.accent : Palette.card, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Tag \(store.playerName(id))")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// Names them in the note too, in place of an @name half typed.
    private func tag(_ id: String) {
        if mentionQuery != nil, let at = text.lastIndex(of: "@") { text = String(text[..<at]) }
        else if let last = text.last, !last.isWhitespace { text += " " }
        text += "@" + store.playerName(id) + " "
        if !tagged.contains(id) { tagged.append(id) }
    }

    private func untag(_ id: String) {
        tagged.removeAll { $0 == id }
        let name = "@" + store.playerName(id)
        if let r = text.range(of: name + " ") ?? text.range(of: name) { text.removeSubrange(r) }
    }
}

struct NoteSheet: View {
    @ObservedObject var store: LiveStore
    /// The station the coach is looking at, already picked for the note.
    var station: String?
    /// A player to start with already tagged.
    var about: String?
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var tagged: [String] = []
    @State private var stationId: String?
    @State private var general = false
    @State private var saving = false
    @State private var error: String?
    @State private var notes: [NoteRow] = []
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // On this activity, or General (End of Practice Notes on the website).
                    Picker("Note is about", selection: $general) {
                        Text(store.current?.name ?? "This activity").tag(false)
                        Text("General").tag(true)
                    }
                    .pickerStyle(.segmented)
                    TaggedNoteField(store: store, text: $text, tagged: $tagged, focused: $focused)
                    if store.isBlock, !store.stations.isEmpty, !general {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("STATION (OPTIONAL)").font(.system(size: 11, weight: .heavy)).tracking(1.3).foregroundColor(Palette.muted)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(store.stations) { st in
                                        let on = stationId == st.id
                                        Button { stationId = on ? nil : st.id } label: {
                                            Text(st.name ?? "Station").font(.system(size: 14, weight: .semibold))
                                                .padding(.horizontal, 12).padding(.vertical, 7)
                                                .background(on ? Palette.field : Palette.card).clipShape(Capsule())
                                        }
                                        .foregroundColor(.white)
                                        .accessibilityAddTraits(on ? .isSelected : [])
                                    }
                                }
                            }
                        }
                    }
                    if let error { Text(error).font(.system(size: 14)).foregroundColor(Palette.danger) }
                    Button { save() } label: {
                        Text(saving ? "Saving…" : "Save note").font(.system(size: 18, weight: .heavy))
                            .frame(maxWidth: .infinity).frame(height: 52)
                    }
                    .buttonStyle(.borderedProminent).tint(Palette.field)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || saving)

                    NotesList(notes: notes, store: store).padding(.top, 8)
                }
                .padding(20)
            }
            .background(Palette.background)
            .navigationTitle("Note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                // Up here too, clear of the keyboard.
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Saving…" : "Save") { save() }.fontWeight(.bold)
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || saving)
                }
            }
            .task { notes = await store.loadNotes() }
            .onAppear {
                focused = true; stationId = station
                if let about, tagged.isEmpty { tagged = [about]; text = "@\(store.playerName(about)) " }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func save() {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, !saving else { return }
        saving = true; error = nil
        Task {
            do {
                try await store.addNote(body, playerIds: tagged, stationId: stationId, general: general)
                // Kept until it's saved: a lost note at practice is easy to miss.
                text = ""; tagged = []; stationId = nil
                notes = await store.loadNotes()
            } catch {
                self.error = "Couldn't save the note. Try again."
            }
            saving = false
        }
    }
}

/// This practice's notes, newest first, each with when and what it was on.
struct NotesList: View {
    let notes: [NoteRow]
    @ObservedObject var store: LiveStore
    var title = "THIS PRACTICE"

    var body: some View {
        if !notes.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.system(size: 12, weight: .heavy)).tracking(1.5).foregroundColor(Palette.muted)
                ForEach(notes) { n in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(n.text).font(.system(size: 15)).foregroundColor(.white)
                        let when = Timestamp.parse(n.createdAt).map { $0.formatted(date: .omitted, time: .shortened) } ?? ""
                        let act = n.practiceActivityId == nil ? "General" : store.activities.first { $0.id == n.practiceActivityId }?.name
                        let who = store.author(kind: n.authorKind, label: n.authorLabel, by: n.createdBy)
                        Text([who, when, act].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ·  "))
                            .font(.system(size: 12)).foregroundColor(Palette.muted)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.card)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }
}

// MARK: - End of practice

/// Shown when the practice ends (here or on another device): the outcome,
/// and End of Practice Notes, general notes for next time with @tags, the
/// same as the website's end screen. Done is kept apart from Save, and an
/// unsaved note asks before it is thrown away.
struct EndOfPracticeView: View {
    @ObservedObject var store: LiveStore
    @State private var text = ""
    @State private var tagged: [String] = []
    @State private var saving = false
    @State private var error: String?
    @State private var notes: [NoteRow] = []
    @State private var confirmLeave = false
    @FocusState private var focused: Bool

    private var aborted: Bool { store.session?.status == "abandoned" }
    private var unsaved: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Image(systemName: aborted ? "xmark.octagon.fill" : "checkmark.circle.fill")
                        .font(.system(size: 44)).foregroundColor(aborted ? Palette.caution : Palette.accent)
                    Text(aborted ? "Practice aborted" : "Practice complete")
                        .font(.system(size: 32, weight: .black)).foregroundColor(.white)
                    Text(aborted ? "It won't count as completed. Start a fresh run any time." : store.teamName)
                        .font(.system(size: 16)).foregroundColor(Palette.muted)
                }
                .padding(.top, 24)

                VStack(alignment: .leading, spacing: 10) {
                    Text("END OF PRACTICE NOTES").font(.system(size: 12, weight: .heavy)).tracking(1.5).foregroundColor(Palette.muted)
                    TaggedNoteField(store: store, text: $text, tagged: $tagged,
                                    placeholder: "Observations for next time…", focused: $focused)
                    if let error { Text(error).font(.system(size: 14)).foregroundColor(Palette.danger) }
                    Button { save() } label: {
                        Text(saving ? "Saving…" : "Save note").font(.system(size: 18, weight: .heavy))
                            .frame(maxWidth: .infinity).frame(height: 52)
                    }
                    .buttonStyle(.borderedProminent).tint(Palette.field)
                    .disabled(!unsaved || saving)
                }

                NotesList(notes: notes, store: store, title: "NOTES FROM THIS PRACTICE")

                Button {
                    if unsaved { confirmLeave = true } else { store.close() }
                } label: {
                    Text("Done").font(.system(size: 18, weight: .semibold)).frame(maxWidth: .infinity).frame(height: 52)
                }
                .buttonStyle(.bordered).tint(.white)
                .padding(.top, 16)
            }
            .padding(20)
        }
        .scrollDismissesKeyboard(.interactively)
        .task { notes = await store.loadNotes() }
        .ropConfirm("You have an unsaved note.", isPresented: $confirmLeave) {
            Button("Save and close") { save(thenClose: true) }
            Button("Discard note", role: .destructive) { store.close() }
        }
    }

    private func save(thenClose: Bool = false) {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, !saving else { return }
        saving = true; error = nil
        Task {
            do {
                try await store.addNote(body, playerIds: tagged, stationId: nil, general: true)
                text = ""; tagged = []
                if thenClose { store.close(); return }
                notes = await store.loadNotes()
            } catch {
                self.error = "Couldn't save the note. Try again."
            }
            saving = false
        }
    }
}
