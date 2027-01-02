import SwiftUI
import UIKit

// The controls planning is made of: minutes you slide, step or type, a checklist
// you type straight down, the description and coaching focus that come first
// on every drill, and the extra settings folded away under More options.

enum Keyboard {
    /// Puts the keyboard away. Called before opening a screen on top of a
    /// field: otherwise iOS brings the keyboard back on the way out.
    @MainActor static func dismiss() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

extension View {
    /// Two easy ways to put the keyboard away while filling in a form: tap
    /// anywhere that isn't a field, or the button above the keys. Notes have no
    /// return key to finish with, and a short form has nothing to scroll.
    func easyKeyboard() -> some View {
        scrollDismissesKeyboard(.interactively)
            .background(TapAway())
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    // Not "Done": the screen has one of those, and it saves.
                    Button { Keyboard.dismiss() } label: { Image(systemName: "keyboard.chevron.compact.down") }
                        .accessibilityLabel("Hide keyboard")
                }
            }
    }
}

/// Watches the window for taps outside a field while its screen is showing.
/// Never takes the tap, so whatever was tapped still works.
struct TapAway: UIViewRepresentable {
    func makeUIView(context: Context) -> Watcher { Watcher() }
    func updateUIView(_ v: Watcher, context: Context) {}

    final class Watcher: UIView, UIGestureRecognizerDelegate {
        private lazy var tap: UITapGestureRecognizer = {
            let t = UITapGestureRecognizer(target: self, action: #selector(tapped))
            t.cancelsTouchesInView = false
            t.delegate = self
            return t
        }()
        override init(frame: CGRect) { super.init(frame: frame); isUserInteractionEnabled = false }
        required init?(coder: NSCoder) { fatalError() }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            tap.view?.removeGestureRecognizer(tap)
            window?.addGestureRecognizer(tap)
        }
        @objc private func tapped() { Keyboard.dismiss() }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var v = touch.view
            while let now = v {
                if now is UITextField || now is UITextView { return false }
                v = now.superview
            }
            return true
        }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith o: UIGestureRecognizer) -> Bool { true }
    }
}

// MARK: - Minutes

/// How long something takes: slide to get close, minus and plus to be exact,
/// or tap the number to type it.
struct MinutesField: View {
    let title: String
    @Binding var minutes: Int
    var range = 1...240
    /// Off in a small pop-up, where the keyboard would cover it.
    var types = true
    @State private var top: Int
    @State private var text = ""
    @State private var typing = false
    @FocusState private var focused: Bool

    init(title: String, minutes: Binding<Int>, range: ClosedRange<Int> = 1...240, types: Bool = true) {
        self.title = title; _minutes = minutes; self.range = range; self.types = types
        _top = State(initialValue: Self.top(for: minutes.wrappedValue, range))
    }

    /// An hour covers almost everything. Longer things get a longer slider.
    private static func top(for m: Int, _ range: ClosedRange<Int>) -> Int {
        min(range.upperBound, m <= 60 ? 60 : m <= 120 ? 120 : range.upperBound)
    }

    private func set(_ m: Int) {
        minutes = min(max(m, range.lowerBound), range.upperBound)
        let needed = Self.top(for: minutes, range)
        if needed > top { top = needed }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(title).foregroundStyle(ROP.ink).accessibilityHidden(true)
                Spacer(minLength: 8)
                step("minus", -1)
                number
                step("plus", 1)
            }
            Slider(value: Binding(get: { Double(min(minutes, top)) }, set: { now in
                if typing { focused = false }
                set(Int(now.rounded()))
            }), in: Double(range.lowerBound)...Double(top), step: 1)
                .tint(ROP.field)
                .accessibilityLabel(title)
                .accessibilityValue("\(minutes) minutes")
            HStack {
                Text("\(range.lowerBound)")
                Spacer()
                Text("\(top) min")
            }
            .font(.mono(11)).foregroundStyle(ROP.textDim).accessibilityHidden(true)
        }
        .buttonStyle(.borderless)
        .sensoryFeedback(.selection, trigger: minutes)
    }

    private func step(_ icon: String, _ by: Int) -> some View {
        Button { if typing { focused = false }; set(minutes + by) } label: {
            Image(systemName: icon).font(.system(size: 15, weight: .bold)).foregroundStyle(ROP.field)
                .frame(width: 38, height: 38).background(ROP.fieldTint, in: Circle())
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonRepeatBehavior(.enabled)
        .disabled(by < 0 ? minutes <= range.lowerBound : minutes >= range.upperBound)
        .accessibilityLabel(by < 0 ? "One minute less" : "One minute more")
    }

    @ViewBuilder private var number: some View {
        if typing {
            TextField("0", text: $text)
                .keyboardType(.numberPad).multilineTextAlignment(.center)
                .font(.mono(18, .medium)).foregroundStyle(ROP.field)
                .frame(width: 74, height: 38)
                .overlay(RoundedRectangle(cornerRadius: ROP.radiusMedium).strokeBorder(ROP.field, lineWidth: 1.5))
                .focused($focused)
                .onAppear {
                    focused = true
                    // Typing replaces the number that's there.
                    DispatchQueue.main.async { UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil) }
                }
                .onChange(of: text) { _, now in if let n = Int(now), n > 0 { set(n) } }
                .onChange(of: focused) { _, now in if !now { typing = false } }
                .accessibilityLabel(title)
        } else {
            Button { if types { text = "\(minutes)"; typing = true } } label: {
                Text("\(minutes) min").font(.mono(18, .medium)).monospacedDigit().foregroundStyle(ROP.field)
                    .frame(width: 74, height: 44).lineLimit(1).minimumScaleFactor(0.7).contentShape(Rectangle())
            }
            .allowsHitTesting(types)
            .accessibilityLabel("\(title), \(minutes) minutes")
            .accessibilityHint(types ? "Type a number" : "")
        }
    }
}

/// The minutes on a row of the plan. Tap for the same controls.
struct MinutesChip: View {
    let title: String
    @Binding var minutes: Int
    @State private var open = false

    var body: some View {
        Button { Keyboard.dismiss(); open = true } label: {
            HStack(spacing: 5) {
                Text("\(minutes) min").font(.mono(15, .medium)).monospacedDigit()
                Image(systemName: "slider.horizontal.3").font(.system(size: 11, weight: .bold))
            }
            .foregroundStyle(open ? .white : ROP.field)
            .padding(.horizontal, 12).frame(minHeight: 36)
            .background(open ? ROP.buttonFill : ROP.fieldTint, in: Capsule())
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .popover(isPresented: $open) {
            MinutesField(title: "Minutes", minutes: $minutes, types: false)
                .font(.barlow(16, .medium))
                .padding(.horizontal, 18).padding(.vertical, 12).frame(width: 320)
                .presentationCompactAdaptation(.popover)
        }
        .accessibilityLabel(title)
        .accessibilityValue("\(minutes) minutes")
        .accessibilityHint("Changes how long it takes")
    }
}

// MARK: - Notes that come first

/// What a drill is, ahead of its settings.
struct DrillWords: View {
    @Binding var description: String?
    @Binding var focus: String?

    var body: some View {
        ROPSection("Description") {
            TextField("What the players do", text: Binding(get: { description ?? "" }, set: { description = $0 }), axis: .vertical).lineLimit(2...8)
        }
        ROPSection("Coaching focus") {
            TextField("What you're watching for", text: Binding(get: { focus ?? "" }, set: { focus = $0 }), axis: .vertical).lineLimit(2...8)
        }
    }
}

/// Everything else, folded up with a line saying what's set. Stays the way
/// the coach last left it.
struct MoreOptions<Content: View>: View {
    /// What's in there, until something is set.
    let about: String
    let set: [String]
    @ViewBuilder var content: Content
    @AppStorage("builder.moreOptions") private var open = false

    var body: some View {
        ROPSection {
            Button { Keyboard.dismiss(); withAnimation(.snappy) { open.toggle() } } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("More options").foregroundStyle(ROP.ink)
                        Text(set.isEmpty ? about : set.joined(separator: " · ")).font(.barlow(14))
                            .foregroundStyle(set.isEmpty ? ROP.textMuted : ROP.field).lineLimit(2)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.down").font(.system(size: 13, weight: .bold)).foregroundStyle(ROP.field)
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? "Open" : "Closed")
        }
        if open { content }
    }
}

// MARK: - Checklist

/// Steps typed one after another: Return opens the next line, and Return on
/// an empty line finishes.
struct ChecklistSteps: View {
    @Binding var items: [String]
    @State private var step: Int?
    @State private var carry = StepField.Carry()

    var body: some View {
        ROPSection {
            ForEach(items.indices, id: \.self) { i in
                HStack {
                    StepField(prompt: "Step \(i + 1)",
                              text: Binding(get: { items.indices.contains(i) ? items[i] : "" },
                                            set: { if items.indices.contains(i) { items[i] = $0 } }),
                              index: i, cursor: $step, carry: carry) { next(after: i) }
                        .frame(minHeight: 44)
                    Button { remove(i) } label: {
                        Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(ROP.textDim)
                            .frame(width: 36, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Delete step \(i + 1)")
                }
            }
            .onDelete { items.remove(atOffsets: $0) }
            .onMove { items.move(fromOffsets: $0, toOffset: $1) }
            Button { add(at: items.count) } label: { Label("Add a step", systemImage: "plus") }
        } header: { SectionLabel("Checklist") } footer: {
            Text("Press return to go to the next step.")
        }
    }

    private func next(after i: Int) {
        guard items.indices.contains(i), items[i].nilIfBlank != nil else { Keyboard.dismiss(); return }
        // An empty line already waiting below is used first.
        if items.indices.contains(i + 1), items[i + 1].nilIfBlank == nil { step = i + 1 } else { add(at: i + 1) }
    }

    private func add(at i: Int) {
        items.insert("", at: i)
        step = i
    }

    private func remove(_ i: Int) {
        guard items.indices.contains(i) else { return }
        Keyboard.dismiss()
        step = nil
        items.remove(at: i)
    }
}

/// One line of a list typed straight down (checklist steps, areas). SwiftUI's own field closes the keyboard on Return
/// and opens it again for the next line, and loses what's typed in between.
/// This one keeps the cursor until the next line takes it.
struct StepField: UIViewRepresentable {
    /// Letters typed after Return, before the next line has the cursor.
    final class Carry { var waiting = false; var text = "" }

    let prompt: String
    @Binding var text: String
    let index: Int
    @Binding var cursor: Int?
    let carry: Carry
    let onReturn: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextField {
        let f = UITextField()
        f.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: UIFont(name: "Barlow-Medium", size: 16) ?? .systemFont(ofSize: 16))
        f.adjustsFontForContentSizeCategory = true
        f.textColor = UIColor.label
        f.tintColor = UIColor.tintColor
        f.returnKeyType = .next
        f.delegate = context.coordinator
        f.addTarget(context.coordinator, action: #selector(Coordinator.edited), for: .editingChanged)
        f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return f
    }

    func updateUIView(_ f: UITextField, context: Context) {
        context.coordinator.parent = self
        f.placeholder = prompt
        if f.text != text { f.text = text }
        guard cursor == index, !f.isFirstResponder else { return }
        DispatchQueue.main.async { // once the row is on screen
            guard context.coordinator.parent.cursor == context.coordinator.parent.index, !f.isFirstResponder else { return }
            f.becomeFirstResponder()
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: StepField
        init(_ parent: StepField) { self.parent = parent }

        @objc func edited(_ f: UITextField) { parent.text = f.text ?? "" }

        func textFieldDidBeginEditing(_ f: UITextField) {
            if parent.cursor != parent.index { parent.cursor = parent.index }
            let typed = parent.carry.text
            parent.carry.waiting = false
            parent.carry.text = ""
            guard let end = typed.firstIndex(of: "\n") else {
                if !typed.isEmpty { f.insertText(typed) }
                return
            }
            // Return was pressed again already: finish this line, pass on the rest.
            f.insertText(String(typed[..<end]))
            parent.carry.text = String(typed[typed.index(after: end)...])
            DispatchQueue.main.async { _ = self.goOn(f) }
        }

        func textFieldDidEndEditing(_ f: UITextField) {
            if parent.cursor == parent.index { parent.cursor = nil }
        }

        func textField(_ f: UITextField, shouldChangeCharactersIn range: NSRange, replacementString typed: String) -> Bool {
            guard parent.carry.waiting else { return true }
            parent.carry.text += typed
            return false
        }

        func textFieldShouldReturn(_ f: UITextField) -> Bool {
            if parent.carry.waiting { parent.carry.text += "\n"; return false }
            return goOn(f)
        }

        private func goOn(_ f: UITextField) -> Bool {
            parent.text = f.text ?? ""
            if parent.text.nilIfBlank != nil { parent.carry.waiting = true }
            parent.onReturn()
            // Never leave typing stuck if the next line can't take the cursor.
            let carry = parent.carry
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { carry.waiting = false; carry.text = "" }
            return false
        }
    }
}

// MARK: - Who goes where

/// Puts players into groups (or at stations) before practice: drag a player
/// by the handle, or tap their name. Nothing changes until it's saved.
struct GroupBoard: View {
    let title: String
    let names: [String]
    let players: [Player]
    let out: Set<String>
    let sport: String?
    /// Two for pairs.
    var maxSize: Int?
    let footer: String
    @Binding var groups: [GroupMaker.Result]
    @State private var draft: [GroupMaker.Result]
    @State private var asking = false
    @Environment(\.dismiss) private var dismiss

    init(title: String, names: [String], players: [Player], out: Set<String>, sport: String?, maxSize: Int? = nil,
         footer: String, groups: Binding<[GroupMaker.Result]>) {
        self.title = title; self.names = names; self.players = players; self.out = out; self.sport = sport
        self.maxSize = maxSize; self.footer = footer
        _groups = groups
        _draft = State(initialValue: names.indices.map { groups.wrappedValue.indices.contains($0) ? groups.wrappedValue[$0] : .init(ids: []) })
    }

    private var available: [Player] { players.filter { !out.contains($0.id) } }
    private var changed: Bool {
        draft.map(\.ids) != names.indices.map { groups.indices.contains($0) ? groups[$0].ids : [] }
    }

    /// One list, so a player can be dragged from any group to any other.
    private enum Line: Identifiable {
        case heading(Int?), player(Player, Int?)
        var id: String {
            switch self {
            case .heading(let g): return "heading:\(g ?? -1)"
            case .player(let p, _): return p.id
            }
        }
    }

    private var lines: [Line] {
        let byId = Dictionary(available.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [Line] = []
        for g in names.indices {
            out.append(.heading(g))
            out += draft[g].ids.compactMap { byId[$0] }.map { .player($0, g) }
        }
        let placed = Set(draft.flatMap(\.ids))
        out.append(.heading(nil))
        out += available.filter { !placed.contains($0.id) }.map { .player($0, nil) }
        return out
    }

    var body: some View {
        let away = players.filter { out.contains($0.id) }
        List {
            ROPSection {
                HStack(spacing: 8) {
                    Button("Shuffle") { withAnimation { draft = GroupMaker.random(available, count: names.count) } }.buttonStyle(.ropSmall)
                    Menu {
                        Button("Position") { group { $0.positions?.first } label: { $0 } }
                        ForEach(RosterRules.handFields(sport), id: \.key) { f in
                            Button(f.label) {
                                group { f.key == "bats" ? $0.bats : $0.throwHand } label: { ["L": "Lefties", "R": "Righties", "S": "Switch"][$0] ?? $0 }
                            }
                        }
                    } label: { Text("Group by") }
                    .buttonStyle(.ropSmallOutline)
                    Spacer()
                    Button("Clear") { withAnimation { draft = names.map { _ in .init(ids: []) } } }.buttonStyle(.ropSmallGhost)
                        .disabled(draft.allSatisfy(\.ids.isEmpty))
                }
            } footer: { Text("Drag a player by the lines on the right, or tap a name to pick. " + footer) }
            Section {
                ForEach(lines) { line in
                    switch line {
                    // Not moveDisabled: iOS then won't let a player be dropped past it.
                    case .heading(let g): heading(g).background(NoHandle())
                    case .player(let p, let g): row(p, in: g).ropRow(handle: true)
                    }
                }
                .onMove(perform: drag)
            }
            if !away.isEmpty {
                ROPSection("Out for this practice") {
                    ForEach(away) { Text($0.name).foregroundStyle(ROP.textDim) }
                }
            }
        }
        .ropForm()
        .environment(\.defaultMinListRowHeight, 48)
        // Always on: the handles are how players move.
        .environment(\.editMode, .constant(.active))
        .ropInlineTitle(title)
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button { if changed { asking = true } else { dismiss() } } label: { Image(systemName: "chevron.left").fontWeight(.semibold) }
                    .accessibilityLabel("Back")
            }
        }
        .safeAreaInset(edge: .bottom) {
            if changed {
                Button("Save changes") { save() }.buttonStyle(.ropPrimary)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(ROP.canvas)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: changed)
        .interactiveDismissDisabled(changed)
        .ropConfirm("Save your changes?", isPresented: $asking, ownCancel: true) {
            Button("Save changes") { save() }
            Button("Discard changes", role: .destructive) { dismiss() }
            Button("Keep editing", role: .cancel) {}
        } message: { Text("You moved players and haven't saved yet.") }
    }

    private func save() { groups = draft; dismiss() }

    private func heading(_ g: Int?) -> some View {
        let count = g.map { i in available.filter { draft[i].ids.contains($0.id) }.count }
        let label = g.map { i in [names[i], draft[i].label.nilIfBlank].compactMap { $0 }.joined(separator: " · ") } ?? "Not assigned"
        let left = available.count - Set(draft.flatMap(\.ids)).intersection(available.map(\.id)).count
        return HStack {
            SectionLabel("\(label) (\(count ?? left))", color: g == nil ? ROP.textDim : ROP.field)
            Spacer()
            if count == 0 { Text("Drag players here").font(.barlow(13)).foregroundStyle(ROP.textDim) }
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 2, trailing: 20))
        .accessibilityAddTraits(.isHeader)
    }

    private func row(_ p: Player, in g: Int?) -> some View {
        Menu {
            ForEach(names.indices, id: \.self) { i in
                Button { move(p.id, to: i) } label: { if i == g { Label(names[i], systemImage: "checkmark") } else { Text(names[i]) } }
            }
            if g != nil { Divider(); Button("Not assigned") { move(p.id, to: nil) } }
        } label: {
            HStack {
                if let n = p.jerseyNumber?.nilIfBlank { Text("#\(n)").font(.mono(13)).foregroundStyle(ROP.textDim) }
                Text(p.name).foregroundStyle(ROP.ink)
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .accessibilityLabel("\(p.name), \(g.map { names[$0] } ?? "not assigned")")
        .accessibilityHint("Moves this player")
    }

    private func group(_ value: (Player) -> String?, label: (String) -> String) {
        withAnimation { draft = GroupMaker.by(available, count: names.count, maxSize: maxSize, value: value, label: label) }
    }

    /// Reads the groups back off the list after a drag. A player dropped
    /// above the first heading joins the first group.
    private func drag(_ from: IndexSet, _ to: Int) {
        var now = lines
        // A heading stays where it is.
        if let i = from.first, case .heading = now[i] { return }
        now.move(fromOffsets: from, toOffset: to)
        var next = names.map { _ in [String]() }
        var g: Int? = names.isEmpty ? nil : 0
        for line in now {
            switch line {
            case .heading(let i): g = i
            case .player(let p, _): if let g { next[g].append(p.id) }
            }
        }
        // Players who are out keep the place they were given.
        let hidden = Set(players.map(\.id)).subtracting(available.map(\.id))
        for i in draft.indices {
            let ids = next[i] + draft[i].ids.filter(hidden.contains)
            // A label like "Lefties" stops being true once a group is changed by hand.
            if Set(ids) != Set(draft[i].ids) { draft[i].label = "" }
            draft[i].ids = ids
        }
    }

    private func move(_ id: String, to g: Int?) {
        withAnimation {
            for i in draft.indices where draft[i].ids.contains(id) && i != g { draft[i].ids.removeAll { $0 == id }; draft[i].label = "" }
            if let g, !draft[g].ids.contains(id) { draft[g].ids.append(id); draft[g].label = "" }
        }
    }
}

/// Takes the drag handle off the list row it's in.
private struct NoHandle: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView { Finder() }
    func updateUIView(_ v: UIView, context: Context) { v.setNeedsLayout() }

    private final class Finder: UIView {
        override init(frame: CGRect) { super.init(frame: frame); isUserInteractionEnabled = false }
        required init?(coder: NSCoder) { fatalError() }
        override func didMoveToWindow() { super.didMoveToWindow(); clear() }
        override func layoutSubviews() { super.layoutSubviews(); clear() }

        private func clear() {
            DispatchQueue.main.async { [weak self] in
                var v = self?.superview
                while let now = v, !(now is UICollectionViewListCell) { v = now.superview }
                if let cell = v as? UICollectionViewListCell, !cell.accessories.isEmpty { cell.accessories = [] }
            }
        }
    }
}
