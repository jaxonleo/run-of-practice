import SwiftUI

// The live screen's three sheets: the whole plan (jump to any activity),
// attendance during practice, and a quick note with @player tags.

// MARK: - Overview

struct OverviewSheet: View {
    @ObservedObject var store: LiveStore
    @Environment(\.dismiss) private var dismiss
    @State private var jumpTarget: PlanActivity?

    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(store.activities.enumerated()), id: \.element.id) { i, act in
                    Button {
                        if i != store.index && store.isController { jumpTarget = act }
                    } label: {
                        row(i, act)
                    }
                    .listRowBackground(i == store.index ? Palette.field.opacity(0.35) : Palette.card)
                    .disabled(i == store.index || !store.isController)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.background)
            .navigationTitle("Run of practice")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                if !store.isController {
                    Text("Only the coach running the practice can jump.")
                        .font(.system(size: 13)).foregroundColor(Palette.muted).padding(10)
                }
            }
            .confirmationDialog("Jump to \(jumpTarget?.name ?? "this activity")?", isPresented: Binding(
                get: { jumpTarget != nil }, set: { if !$0 { jumpTarget = nil } }), titleVisibility: .visible) {
                Button("Jump") {
                    if let t = jumpTarget { store.jump(to: t.id) }
                    jumpTarget = nil
                    dismiss()
                }
            } message: {
                Text("Its clock starts now, for everyone.")
            }
        }
        .preferredColorScheme(.dark)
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
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityHint(i != store.index && store.isController ? "Jumps to this activity" : "")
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
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if store.roster.isEmpty {
                    Text("Loading the roster…").foregroundColor(Palette.muted).listRowBackground(Palette.card)
                }
                ForEach(store.roster, id: \.self) { id in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(store.playerName(id)).font(.system(size: 17, weight: .semibold)).foregroundColor(.white)
                            if let n = store.detail?.players[id]?.jerseyNumber, !n.isEmpty {
                                Text("#\(n)").font(.system(size: 12)).foregroundColor(Palette.muted)
                            }
                        }
                        Spacer()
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
            .navigationTitle("Attendance \(store.presentCount ?? 0)/\(store.rosterCount)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - Note

struct NoteSheet: View {
    @ObservedObject var store: LiveStore
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var tagged: [String] = []
    @State private var stationId: String?
    @State private var saving = false
    @State private var error: String?
    @State private var notes: [NoteRow] = []
    @FocusState private var focused: Bool

    /// The @word being typed at the end of the note, if any.
    private var mentionQuery: String? {
        guard let at = text.lastIndex(of: "@") else { return nil }
        let q = text[text.index(after: at)...]
        guard q.allSatisfy({ $0.isLetter }), at == text.startIndex || text[text.index(before: at)].isWhitespace else { return nil }
        return String(q)
    }

    private var matches: [String] {
        guard let q = mentionQuery?.lowercased() else { return [] }
        return store.roster.filter { q.isEmpty || store.playerName($0).lowercased().contains(q) }.prefix(8).map { $0 }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let cur = store.current {
                        Text("On \(cur.name ?? "this activity")").font(.system(size: 13, weight: .semibold)).foregroundColor(Palette.muted)
                    }
                    TextField("What did you see? Type @ to tag a player.", text: $text, axis: .vertical)
                        .lineLimit(3...8)
                        .font(.system(size: 17))
                        .padding(12)
                        .background(Palette.card)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .focused($focused)
                    if !matches.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(matches, id: \.self) { id in
                                    Button { pick(id) } label: {
                                        Text("@\(store.playerName(id))").font(.system(size: 15, weight: .semibold))
                                            .padding(.horizontal, 12).padding(.vertical, 8)
                                            .background(Palette.field).clipShape(Capsule())
                                    }
                                    .foregroundColor(.white)
                                }
                            }
                        }
                    }
                    if !tagged.isEmpty {
                        HStack(spacing: 6) {
                            Text("Tagged:").font(.system(size: 13)).foregroundColor(Palette.muted)
                            ForEach(tagged, id: \.self) { id in
                                Button { tagged.removeAll { $0 == id } } label: {
                                    Label(store.playerName(id), systemImage: "xmark").font(.system(size: 13, weight: .semibold))
                                        .labelStyle(TrailingIcon())
                                        .padding(.horizontal, 10).padding(.vertical, 5)
                                        .background(Palette.card).clipShape(Capsule())
                                }
                                .foregroundColor(.white)
                                .accessibilityLabel("Remove tag \(store.playerName(id))")
                            }
                        }
                    }
                    if store.isBlock, !store.stations.isEmpty {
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

                    if !notes.isEmpty {
                        Text("THIS PRACTICE").font(.system(size: 12, weight: .heavy)).tracking(1.5).foregroundColor(Palette.muted)
                            .padding(.top, 8)
                        ForEach(notes) { n in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(n.text).font(.system(size: 15)).foregroundColor(.white)
                                let when = Timestamp.parse(n.createdAt).map { $0.formatted(date: .omitted, time: .shortened) } ?? ""
                                let act = store.activities.first { $0.id == n.practiceActivityId }?.name
                                Text([when, act].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ·  "))
                                    .font(.system(size: 12)).foregroundColor(Palette.muted)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Palette.card)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                    }
                }
                .padding(20)
            }
            .background(Palette.background)
            .navigationTitle("Note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .task { notes = await store.loadNotes() }
            .onAppear { focused = true }
        }
        .preferredColorScheme(.dark)
    }

    private func pick(_ id: String) {
        guard let at = text.lastIndex(of: "@") else { return }
        text = String(text[..<at]) + "@" + store.playerName(id) + " "
        if !tagged.contains(id) { tagged.append(id) }
    }

    private func save() {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, !saving else { return }
        saving = true; error = nil
        Task {
            do {
                try await store.addNote(body, playerIds: tagged, stationId: stationId)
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

private struct TrailingIcon: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.title; configuration.icon }
    }
}
