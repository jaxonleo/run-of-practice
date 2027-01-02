import SwiftUI

/// Start from something already planned: a ready-made practice, one of the
/// coach's templates, or a practice from their history.
struct PlanChooser: View {
    @ObservedObject var store: AppStore
    let teamId: String
    let sport: String?
    /// The practice being planned, which can't be copied into itself.
    let practiceId: String?
    /// The plan already has something in it, so this goes after it.
    let adding: Bool
    /// Reads a plan and fits it to this practice, ready to look over.
    let read: (Source) async -> PlanCopy?
    var onCopy: (PlanCopy) -> Void
    enum Source {
        case starter(StarterPractice), template(PracticeTemplate), practice(Practice)
    }
    private struct Opened: Hashable, Identifiable {
        let id: String
        let title: String
        let source: Source
        static func == (a: Opened, b: Opened) -> Bool { a.id == b.id }
        func hash(into h: inout Hasher) { h.combine(id) }
    }
    @State private var opened: Opened?
    @Environment(\.dismiss) private var dismiss
    private enum Kind: Hashable { case ready, templates, past }
    @State private var kind = Kind.ready
    @State private var templates: [PracticeTemplate]?
    @State private var failed = false
    @State private var query = ""

    private func matches(_ text: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty || text.localizedCaseInsensitiveContains(q)
    }

    /// Practices that had a plan, this team's first, newest first.
    private var past: [Practice] {
        store.past.filter { p in
            p.id != practiceId && (p.practiceActivities?.first?.count ?? 0) > 0
                && matches("\(PracticeFormat.title(p)) \(store.team(p.teamId)?.name ?? "") \(when(p))")
        }
        .enumerated().sorted { a, b in
            let mineA = a.element.teamId == teamId, mineB = b.element.teamId == teamId
            return mineA != mineB ? mineA : a.offset < b.offset
        }
        .map(\.element)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ROPSegmented(items: [(.ready, "Ready-made"), (.templates, "Templates"), (.past, "History")], selection: $kind)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                }
                switch kind {
                case .ready:
                    ROPSection {
                        let list = StarterPractice.forSport(sport).filter { matches($0.name) }
                        if list.isEmpty { note("No ready-made practices match.") }
                        ForEach(list) { s in
                            Button { look("s:" + s.id, s.name, .starter(s)) } label: { row(s.name, s.about, PracticeFormat.minutes(s.minutes)) }
                        }
                    } footer: { Text(end("Complete practices you can use as they are or change.")) }
                case .templates:
                    ROPSection {
                        if let templates {
                            let list = sorted(templates.filter { matches($0.name) })
                            if list.isEmpty {
                                note(templates.isEmpty ? "No templates yet. While planning, tap the three dots at the top, then Save as template."
                                    : "No templates match.")
                            }
                            ForEach(list) { t in
                                Button { look("t:" + t.id, t.name, .template(t)) } label: {
                                    row(t.name, "\(count(t.activities.count)) · \(t.sport ?? "General")", PracticeFormat.minutes(t.minutes))
                                }
                            }
                        } else if failed { note("Couldn't load your templates.") } else { ProgressView() }
                    } footer: { Text(end("Plans you saved to use again.")) }
                case .past:
                    ROPSection {
                        let list = past
                        if list.isEmpty { note(query.isEmpty ? "Practices you've planned show up here once their day has passed." : "No practices match.") }
                        ForEach(list.prefix(60)) { p in
                            Button { look("p:" + p.id, when(p), .practice(p)) } label: {
                                row(when(p), [store.team(p.teamId)?.name, count(p.practiceActivities?.first?.count ?? 0)].compactMap { $0 }.joined(separator: " · "),
                                    p.isCompleted ? "Run" : "")
                            }
                        }
                    } footer: { Text(end("Copies the activities and stations. Player groups start fresh.")) }
                }
            }
            .ropForm()
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search plans")
            .ropInlineTitle("Copy a plan")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .navigationDestination(item: $opened) { o in
                CopyPlanView(title: o.title, adding: adding, load: { await read(o.source) }, onCopy: { onCopy($0); dismiss() }, onCancel: { dismiss() })
            }
        }
        .tint(ROP.field)
        .task { do { templates = try await store.loadTemplates() } catch { failed = true } }
    }

    private func look(_ id: String, _ title: String, _ source: Source) { Keyboard.dismiss(); opened = Opened(id: id, title: title, source: source) }

    private func end(_ text: String) -> String { adding ? text + " Goes after what's already in your plan." : text }
    private func count(_ n: Int) -> String { "\(n) activit\(n == 1 ? "y" : "ies")" }

    private func when(_ p: Practice) -> String {
        guard let d = p.date else { return PracticeFormat.title(p) }
        return d.formatted(Date.FormatStyle(timeZone: store.team(p.teamId)?.timeZone ?? .current).weekday(.abbreviated).month(.abbreviated).day().year())
    }

    private func note(_ text: String) -> some View { Text(text).font(.barlow(14)).foregroundStyle(ROP.textMuted) }

    private func row(_ title: String, _ detail: String, _ trailing: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.barlow(16, .semibold)).foregroundStyle(ROP.ink)
                Text(detail).font(.barlow(13)).foregroundStyle(ROP.textMuted).multilineTextAlignment(.leading)
            }
            Spacer()
            Text(trailing).font(.mono(13)).foregroundStyle(ROP.field)
        }
    }

    private func sorted(_ ts: [PracticeTemplate]) -> [PracticeTemplate] {
        ts.sorted { a, b in
            let sa = a.sport == sport, sb = b.sport == sport
            return sa != sb ? sa : a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }
}
