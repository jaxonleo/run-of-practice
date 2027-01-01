import SwiftUI

// Pieces of a practice's plan shared by the practice page and Practice Setup:
// what early players do, a drill's words, and who leads what, which can be
// changed right there (as on the website's Practice Setup).

/// What players do when they arrive early (practices.pre_practice_notes, the
/// website's Pre-Practice Warmup). Not an activity: it has no minutes.
struct WarmupCard: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("Pre-Practice Warmup", systemImage: "figure.walk.arrival")
                .font(.condensed(16, .bold)).foregroundStyle(ROP.field)
            Text(text).font(.barlow(16)).foregroundStyle(ROP.ink).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background(ROP.fieldTint, in: RoundedRectangle(cornerRadius: ROP.radiusLarge))
        .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).strokeBorder(ROP.fieldAccent, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
        .accessibilityElement(children: .combine)
    }
}

/// Writing the warmup, in the Builder and on a template.
struct WarmupSection: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding?

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 5) {
                Label("Pre-Practice Warmup", systemImage: "figure.walk.arrival").font(.condensed(17, .bold)).foregroundStyle(ROP.field)
                Text("What should players do if they arrive early? Shown on Practice Setup.")
                    .font(.barlow(14)).foregroundStyle(ROP.textMuted).fixedSize(horizontal: false, vertical: true)
                TextField("e.g. Grab a ball and start dribbling", text: $text, axis: .vertical)
                    .font(.barlow(16)).lineLimit(1...6).padding(.vertical, 6)
                    .accessibilityLabel("Pre-Practice Warmup")
                    .modifier(MaybeFocused(focused: focused))
            }
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 14, leading: 26, bottom: 12, trailing: 26))
            .listRowBackground(
                RoundedRectangle(cornerRadius: ROP.radiusLarge).fill(ROP.fieldTint)
                    .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).strokeBorder(ROP.fieldAccent, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
                    .padding(.horizontal, 10).padding(.vertical, 3))
        }
    }
}

/// Changing who leads a drill or a station. Like the website's, it says who
/// is running it, not who may edit the plan.
struct LeadChanger {
    enum Target { case activity(String), station(String) }
    let coaches: [StaffMember]
    /// Coaches who aren't there, or have said they won't be.
    var away: Set<String> = []
    /// Returns what went wrong, if anything.
    let save: (Target, _ staffId: String?, _ helper: String?) async -> String?

    static func name(_ s: StaffMember) -> String { s.name.nilIfBlank ?? s.inviteEmail?.nilIfBlank ?? "Coach" }

    static func write(_ api: LiveAPI, _ target: Target, staffId: String?, helper: String?) async -> String? {
        struct Row: Decodable { let id: String }
        let table: String, id: String
        switch target {
        case .activity(let x): table = "practice_activities"; id = x
        case .station(let x): table = "stations"; id = x
        }
        do {
            let rows: [Row] = try await api.update(table, filter: ["id": "eq.\(id)", "select": "id"],
                values: ["team_staff_id": orNull(staffId), "helper_name": staffId == nil ? orNull(helper?.nilIfBlank) : NSNull()])
            // Nothing matched: it's gone, or this coach may not change it.
            return rows.isEmpty ? "That couldn't be changed. The plan may have been edited by another coach." : nil
        } catch { return "Couldn't save that. Check your connection." }
    }
}

/// Who leads something, and a menu to change it when that's allowed.
struct LeadControl: View {
    let name: String?
    let target: LeadChanger.Target
    let changer: LeadChanger?
    /// A station with no one is worth a warning; a drill with no one isn't.
    var needed = true
    /// Used when nobody can change it.
    var out = false
    @State private var saving = false
    @State private var askingHelper = false
    @State private var helper = ""
    @State private var problem: String?

    private var isAway: Bool {
        guard let changer, let name else { return out }
        return changer.coaches.contains { changer.away.contains($0.id) && LeadChanger.name($0) == name }
    }

    var body: some View {
        if let changer {
            Menu {
                ForEach(changer.coaches) { c in
                    let n = LeadChanger.name(c)
                    Button { set(changer, c.id, nil) } label: {
                        let label = changer.away.contains(c.id) ? "\(n) (not here)" : n
                        if n == name { Label(label, systemImage: "checkmark") } else { Text(label) }
                    }
                }
                Button { helper = ""; askingHelper = true } label: { Label("A helper\u{2026}", systemImage: "person.badge.plus") }
                if name != nil {
                    Divider()
                    Button(role: .destructive) { set(changer, nil, nil) } label: { Label("No one", systemImage: "person.slash") }
                }
            } label: {
                HStack(spacing: 6) {
                    if name == nil && !needed {
                        Label("Assign someone", systemImage: "person.badge.plus").font(.barlow(14, .semibold)).foregroundStyle(ROP.field)
                    } else {
                        LeadLine(name: name, out: isAway)
                    }
                    if saving { ProgressView().controlSize(.mini) }
                    else { Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(ROP.field) }
                }
                .padding(.horizontal, 10).frame(minHeight: 44)
                .background(ROP.surface, in: RoundedRectangle(cornerRadius: ROP.radiusMedium))
                .overlay(RoundedRectangle(cornerRadius: ROP.radiusMedium).stroke(ROP.border))
                .contentShape(Rectangle())
            }
            .disabled(saving)
            .accessibilityLabel(name.map { "Led by \($0)" } ?? "No one assigned yet")
            .accessibilityHint("Choose who leads this")
            .alert("Who's helping?", isPresented: $askingHelper) {
                TextField("Helper's name", text: $helper).textInputAutocapitalization(.words)
                Button("Cancel", role: .cancel) {}
                Button("Assign") { if let h = helper.nilIfBlank { set(changer, nil, h) } }
            } message: { Text("A parent or anyone else not on the team's coaching staff.") }
            .alert("Not saved", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(problem ?? "") }
        } else if name != nil || needed {
            LeadLine(name: name, out: out)
        }
    }

    private func set(_ changer: LeadChanger, _ staffId: String?, _ helperName: String?) {
        saving = true
        Task {
            problem = await changer.save(target, staffId, helperName)
            saving = false
        }
    }
}

/// What to do and what to watch for.
struct PlanWords: View {
    let description: String?
    let focus: String?

    var body: some View {
        if let d = description?.nilIfBlank {
            Text(d).font(.barlow(15)).foregroundStyle(ROP.inkSoft).fixedSize(horizontal: false, vertical: true)
        }
        if let f = focus?.nilIfBlank {
            VStack(alignment: .leading, spacing: 3) {
                SectionLabel("Coaching focus")
                Text(f).font(.barlow(15)).foregroundStyle(ROP.inkSoft).fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ROP.fieldTint, in: RoundedRectangle(cornerRadius: ROP.radiusMedium))
        }
    }
}

struct PlanSteps: View {
    let items: [String]

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    Label(item, systemImage: "circle").font(.barlow(15)).foregroundStyle(ROP.inkSoft).labelStyle(ChecklistLabelStyle())
                }
            }
        }
    }
}

/// One station of a block: where, who leads it, and, opened, what happens there.
struct PlanStationRow: View {
    let station: PlanStation
    let number: Int
    let changer: LeadChanger?
    /// Say so when nobody leads it (not on a practice that's over).
    var ahead = true
    var out = false
    @State private var open = false

    private var hasWords: Bool { station.description?.nilIfBlank != nil || station.coachingPoints?.nilIfBlank != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(.snappy) { open.toggle() } } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(station.name?.nilIfBlank ?? "Station \(number)").font(.barlow(16, .semibold)).foregroundStyle(ROP.ink).multilineTextAlignment(.leading)
                    if let area = station.sublocations?.name?.nilIfBlank {
                        Text(area).font(.barlow(13, .semibold)).foregroundStyle(ROP.fieldAccent).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if hasWords { OpenChevron(open: open) }
                }
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .allowsHitTesting(hasWords)
            .accessibilityValue(hasWords ? (open ? "Open" : "Closed") : "")
            if open { PlanWords(description: station.description, focus: station.coachingPoints) }
            if ahead || station.leader?.nilIfBlank != nil {
                LeadControl(name: station.leader?.nilIfBlank, target: .station(station.id), changer: changer, out: out)
            }
            if !station.equipmentNames.isEmpty { TagChips(names: station.equipmentNames) }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ROP.canvas, in: RoundedRectangle(cornerRadius: ROP.radiusMedium))
        .overlay(RoundedRectangle(cornerRadius: ROP.radiusMedium).stroke(ROP.border))
    }
}

struct OpenChevron: View {
    let open: Bool
    var body: some View {
        Image(systemName: "chevron.down").font(.system(size: 12, weight: .bold)).foregroundStyle(ROP.field)
            .rotationEffect(.degrees(open ? 180 : 0)).accessibilityHidden(true)
    }
}

private struct MaybeFocused: ViewModifier {
    let focused: FocusState<Bool>.Binding?
    func body(content: Content) -> some View { if let focused { content.focused(focused) } else { content } }
}
