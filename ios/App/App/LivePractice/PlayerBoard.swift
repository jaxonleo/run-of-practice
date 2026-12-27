import SwiftUI

// The player board: the running practice in type big enough to read from
// across a gym. What's on now, the clock, who goes where, what's next.
//
// Two places show it:
//  - an iPad handed to the team (PlayerBoardView). A player taps their name
//    for where to go and what to work on. There are no coach controls, and
//    leaving takes a long press so a stray tap doesn't end up in the app.
//  - a TV over AirPlay or a cable (BoardCast), which nobody can touch.
//
// A player's own focus note only ever appears after a tap on the iPad, and
// closes itself. The TV never shows one: everybody in the gym can read it.
enum BoardPrefs {
    static let focusKey = "rop.board.playerFocus"
    static let pointsKey = "rop.board.coachingPoints"
    static let tvKey = "rop.board.onTV"
}

/// What the board says about one player right now.
struct PlayerSpot {
    var station: PlanStation?
    var stationNumber: Int?
    var nextStation: PlanStation?
    var nextNumber: Int?
    /// Scrimmage: "Catcher", "Batting 3rd"; nil outside a scrimmage.
    var position: String?
    var nextPosition: String?
    var with: [String] = []
    var focus: String?
    var points: String?
}

extension LiveStore {
    var presentRoster: [String] { roster.filter { status(of: $0) == "present" } }

    func spot(for id: String) -> PlayerSpot {
        var s = PlayerSpot()
        guard let cur = current, let d = detail, d.activityId == cur.id else { return s }
        if isBlock {
            if let i = stations.indices.first(where: { playersAt(station: $0).contains(id) }) {
                s.station = stations[i]
                s.stationNumber = i + 1
                s.with = playersAt(station: i).filter { $0 != id }
                s.focus = focus(for: stations[i].id)[id]
                s.points = stations[i].coachingPoints
                if blockRotates, stations.count > 1, placementRound < stations.count - 1 {
                    let n = (i + 1) % stations.count
                    s.nextStation = stations[n]
                    s.nextNumber = n + 1
                }
            }
            return s
        }
        s.focus = focus(for: cur.id)[id]
        s.points = cur.coachingPoints
        s.with = (drillGroups.first { $0.contains(id) } ?? []).filter { $0 != id }
        if let board = scrimmageBoard, !board.rounds.isEmpty, let label = boardLabel(id) {
            let r = min(max(0, inIntro ? 0 : plan.scrimmageRound), board.rounds.count - 1)
            s.position = Self.position(of: label, in: board.rounds[r])
            if r + 1 < board.rounds.count { s.nextPosition = Self.position(of: label, in: board.rounds[r + 1]) }
        }
        return s
    }

    /// The name the server puts on a scrimmage board ("#7 Alex"). Nil when two
    /// players share it, so nobody is ever shown somebody else's position.
    private func boardLabel(_ id: String) -> String? {
        func label(_ p: LiveDetail.Person) -> String {
            let first = p.firstName ?? "Player"
            guard let n = p.jerseyNumber, !n.isEmpty else { return first }
            return "#\(n) \(first)"
        }
        guard let players = detail?.players, let me = players[id] else { return nil }
        let mine = label(me)
        return players.values.filter { label($0) == mine }.count == 1 ? mine : nil
    }

    private static let slotNames = ["P": "Pitcher", "C": "Catcher", "1B": "First base", "2B": "Second base", "SS": "Shortstop",
                                    "3B": "Third base", "LF": "Left field", "CF": "Center field", "RF": "Right field"]
    private static func position(of label: String, in round: ScrimmageBoard.Round) -> String {
        guard let slot = round.slots.first(where: { $0.value == label })?.key else { return "Sitting this one out" }
        if let i = round.hitters.firstIndex(of: slot) { return "Batting, number \(i + 1)" }
        return slotNames[slot] ?? slot
    }
}

// MARK: - The board

/// The board itself, drawn to whatever size it's given. `onPick` makes names
/// tappable (iPad); without it nothing is interactive (TV).
struct BoardContent: View {
    @ObservedObject var store: LiveStore
    var onPick: ((String) -> Void)?
    @AppStorage(BoardPrefs.pointsKey) private var showPoints = true

    var body: some View {
        GeometryReader { geo in
            let portrait = geo.size.height > geo.size.width
            // One unit: 1 on an 11-inch iPad, bigger on a TV.
            let u = portrait ? min(geo.size.width / 834, geo.size.height / 1150) : min(geo.size.width / 1180, geo.size.height / 780)
            ZStack {
                Palette.background.ignoresSafeArea()
                if let status = store.session?.status, status != "active" {
                    finished(u)
                } else if store.current == nil {
                    ProgressView().tint(Palette.accent).controlSize(.large)
                } else {
                    VStack(alignment: .leading, spacing: 20 * u) {
                        top(u, portrait)
                        middle(u, geo.size, portrait).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        if !store.upNext.isEmpty { next(u) }
                    }
                    .padding(.horizontal, 32 * u).padding(.top, 20 * u).padding(.bottom, 24 * u)
                }
            }
        }
        .foregroundColor(.white)
        .dynamicTypeSize(.large)
    }

    // MARK: Now and the clock

    private var moving: Bool { store.isBlock && store.blockRotates && store.inTransition }

    private func top(_ u: CGFloat, _ portrait: Bool) -> some View {
        VStack(spacing: 14 * u) {
            HStack(alignment: .center, spacing: 24 * u) {
                VStack(alignment: .leading, spacing: 2 * u) {
                    Text(label.uppercased())
                        .font(.custom("BarlowCondensed-Bold", fixedSize: 26 * u)).tracking(2 * u)
                        .foregroundColor(moving ? Palette.caution : Palette.accent)
                    Text(title)
                        .font(.custom("BarlowCondensed-Black", fixedSize: (portrait ? 58 : 70) * u))
                        .lineLimit(2).minimumScaleFactor(0.5)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 0) {
                    Text(clock)
                        .font(.system(size: (portrait ? 104 : 124) * u, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundColor(clockColor)
                        .lineLimit(1).minimumScaleFactor(0.5)
                    if store.isPaused || overtime {
                        Text(store.isPaused ? "PAUSED" : "TIME'S UP")
                            .font(.custom("BarlowCondensed-Bold", fixedSize: 24 * u)).tracking(2 * u)
                            .foregroundColor(store.isPaused ? Palette.caution : Palette.danger)
                    }
                }
                .layoutPriority(1)
                .accessibilityElement(children: .combine)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.card)
                    Capsule().fill(overtime ? Palette.danger : (moving ? Palette.caution : Palette.accent))
                        .frame(width: max(10 * u, g.size.width * store.progress))
                }
            }
            .frame(height: 10 * u)
            .accessibilityHidden(true)
        }
    }

    private var overtime: Bool { store.remaining < 0 && !store.isPaused }
    private var clockColor: Color { overtime ? Palette.danger : (store.remaining <= 10 && !store.isPaused ? Palette.caution : .white) }

    private var label: String {
        if store.isBlock && store.inIntro { return "Get ready" }
        if store.isScrimmage && store.inIntro { return "Get ready" }
        if moving { return "Time to move" }
        return store.isBlock || store.isScrimmage ? store.phaseLabel : "Now"
    }
    private var title: String { moving ? "Rotate!" : (store.current?.name ?? "Practice") }

    private var clock: String {
        let r = store.remaining
        let total = Int(abs(r).rounded(r >= 0 ? .up : .down))
        return (r < 0 ? "+" : "") + String(format: "%d:%02d", total / 60, total % 60)
    }

    // MARK: Who goes where

    @ViewBuilder private func middle(_ u: CGFloat, _ size: CGSize, _ portrait: Bool) -> some View {
        if store.isBlock {
            let count = store.stations.count
            grid(columns: portrait ? (count > 4 ? 2 : 1) : min(count <= 4 ? max(count, 1) : (count + 1) / 2, 4), u: u, count: count) { i, u in
                stationCard(i, u)
            }
        } else if let board = store.scrimmageBoard, !board.rounds.isEmpty {
            let r = min(max(0, store.inIntro ? 0 : store.plan.scrimmageRound), board.rounds.count - 1)
            ScrimmageBoardBig(board: board, index: r, u: u, portrait: portrait)
                .overlay(alignment: .bottomTrailing) { if onPick != nil { findMe(u).padding(16 * u) } }
        } else {
            VStack(alignment: .leading, spacing: 18 * u) {
                if showPoints, let p = store.current?.coachingPoints, !p.isEmpty { points(p, u) }
                else if let d = store.current?.description, !d.isEmpty, showPoints { points(d, u, title: "What we're doing") }
                let groups = store.drillGroups
                if !groups.isEmpty {
                    let pairs = groups.allSatisfy { $0.count <= 2 }
                    grid(columns: portrait ? (groups.count <= 3 && !pairs ? 1 : 2) : (groups.count <= 4 && !pairs ? groups.count : 4), u: u, count: groups.count) { i, u in
                        card(u) { fit(u) { u in
                            Text((pairs ? "Pair " : "Group ") + "\(i + 1)")
                                .font(.custom("BarlowCondensed-Bold", fixedSize: 24 * u)).foregroundColor(Palette.accent)
                            names(groups[i], u)
                        } }
                    }
                } else if onPick != nil {
                    // Everybody together: the names are there to tap for a focus.
                    Text("TAP YOUR NAME").font(.custom("BarlowCondensed-Bold", fixedSize: 22 * u)).tracking(2 * u).foregroundColor(Palette.muted)
                    names(store.presentRoster, u)
                } else {
                    Text("Everyone together").font(.custom("BarlowCondensed-Bold", fixedSize: 44 * u)).foregroundColor(Palette.muted)
                }
            }
        }
    }

    /// A row-major grid whose rows share the height, so cards fill a TV. The
    /// text is as big as every card has room for, the same on all of them.
    private func grid<Cell: View>(columns: Int, u: CGFloat, count: Int, @ViewBuilder cell: @escaping (Int, CGFloat) -> Cell) -> some View {
        ViewThatFits(in: .vertical) {
            ForEach([1.5, 1.3, 1.15, 1], id: \.self) { k in rows(columns, u, count) { cell($0, u * k) } }
        }
    }

    private func rows<Cell: View>(_ columns: Int, _ u: CGFloat, _ count: Int, @ViewBuilder cell: @escaping (Int) -> Cell) -> some View {
        let cols = max(1, columns)
        let rows = max(1, Int(ceil(Double(count) / Double(cols))))
        return VStack(spacing: 16 * u) {
            ForEach(0..<rows, id: \.self) { r in
                HStack(alignment: .top, spacing: 16 * u) {
                    ForEach(0..<cols, id: \.self) { c in
                        let i = r * cols + c
                        if i < count { cell(i) } else { Color.clear }
                    }
                }
            }
        }
    }

    private func card<C: View>(_ u: CGFloat, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10 * u, content: content)
            .padding(20 * u)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 20 * u))
            .overlay(RoundedRectangle(cornerRadius: 20 * u).stroke(moving ? Palette.caution : .clear, lineWidth: 4 * u))
    }

    private func stationCard(_ i: Int, _ u: CGFloat) -> some View {
        let st = store.stations[i]
        let place = [st.sublocations?.name, st.leader].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return card(u) { fit(u) { u in
            HStack(alignment: .top, spacing: 14 * u) {
                Text("\(i + 1)")
                    .font(.custom("BarlowCondensed-Black", fixedSize: 34 * u))
                    .frame(width: 52 * u, height: 52 * u)
                    .background(moving ? Palette.caution : Palette.field, in: Circle())
                    .foregroundColor(moving ? .black : .white)
                VStack(alignment: .leading, spacing: 0) {
                    Text(st.name ?? "Station \(i + 1)").font(.custom("BarlowCondensed-Bold", fixedSize: 36 * u))
                        .lineLimit(2).minimumScaleFactor(0.6)
                    if !place.isEmpty {
                        Text(place).font(.custom("Barlow-Medium", fixedSize: 20 * u)).foregroundColor(Palette.muted).lineLimit(1).minimumScaleFactor(0.7)
                    }
                }
            }
            names(store.playersAt(station: i), u)
            if showPoints, !moving, let p = st.coachingPoints, !p.isEmpty {
                Text(p).font(.custom("Barlow-Medium", fixedSize: 21 * u)).foregroundColor(Color(white: 0.85))
                    .lineLimit(4).minimumScaleFactor(0.8).padding(.top, 2 * u)
            }
        } }
    }

    /// Shrinks one crowded card so it still shows every name.
    private func fit<C: View>(_ u: CGFloat, @ViewBuilder _ content: @escaping (CGFloat) -> C) -> some View {
        ViewThatFits(in: .vertical) {
            ForEach([1, 0.85, 0.7, 0.55], id: \.self) { k in
                VStack(alignment: .leading, spacing: 12 * u * k) { content(u * k) }
            }
        }
    }

    private func names(_ ids: [String], _ u: CGFloat) -> some View {
        FlowLayout(spacing: 8 * u) {
            ForEach(ids, id: \.self) { id in
                if let onPick {
                    Button { onPick(id) } label: { chip(id, u) }
                        .buttonStyle(.plain)
                        .accessibilityHint("Shows where to go and what to work on")
                } else { chip(id, u) }
            }
        }
    }

    private func chip(_ id: String, _ u: CGFloat) -> some View {
        Text(store.playerName(id))
            .font(.custom("Barlow-SemiBold", fixedSize: 26 * u)).lineLimit(1)
            .padding(.horizontal, 15 * u).frame(minHeight: max(onPick == nil ? 0 : 44, 48 * u))
            .background(.white.opacity(onPick == nil ? 0.08 : 0.14), in: Capsule())
            .contentShape(Capsule())
    }

    private func points(_ text: String, _ u: CGFloat, title: String = "Focus on") -> some View {
        VStack(alignment: .leading, spacing: 4 * u) {
            Text(title.uppercased()).font(.custom("BarlowCondensed-Bold", fixedSize: 22 * u)).tracking(2 * u).foregroundColor(Palette.accent)
            Text(text).font(.custom("Barlow-SemiBold", fixedSize: 34 * u)).lineLimit(5).minimumScaleFactor(0.6)
        }
        .accessibilityElement(children: .combine)
    }

    private func findMe(_ u: CGFloat) -> some View {
        Menu {
            ForEach(store.presentRoster, id: \.self) { id in Button(store.playerName(id)) { onPick?(id) } }
        } label: {
            Label("Find me", systemImage: "hand.tap.fill")
                .font(.custom("BarlowCondensed-Bold", fixedSize: 26 * u))
                .padding(.horizontal, 24 * u).frame(height: max(48, 60 * u))
                .background(Palette.field, in: Capsule())
        }
        .menuOrder(.fixed)
    }

    // MARK: Next

    private func next(_ u: CGFloat) -> some View {
        HStack(spacing: 18 * u) {
            Text("NEXT").font(.custom("BarlowCondensed-Bold", fixedSize: 24 * u)).tracking(2 * u).foregroundColor(Palette.accent)
            Text(store.upNext.map { $0.name ?? "Activity" }.joined(separator: "   ›   "))
                .font(.custom("Barlow-SemiBold", fixedSize: 26 * u)).lineLimit(1).minimumScaleFactor(0.6)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 22 * u).frame(height: 60 * u)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 16 * u))
        .accessibilityElement(children: .combine)
    }

    private func finished(_ u: CGFloat) -> some View {
        VStack(spacing: 10 * u) {
            Text("That's practice!").font(.custom("BarlowCondensed-Black", fixedSize: 96 * u))
            Text(store.teamName).font(.custom("Barlow-SemiBold", fixedSize: 34 * u)).foregroundColor(Palette.accent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A scrimmage round big enough for the whole field to read.
private struct ScrimmageBoardBig: View {
    let board: ScrimmageBoard
    let index: Int
    let u: CGFloat
    let portrait: Bool

    var body: some View {
        ViewThatFits(in: .vertical) {
            ForEach([1.6, 1.4, 1.2, 1, 0.85, 0.7, 0.55], id: \.self) { k in panels(u * k) }
        }
    }

    private func panels(_ u: CGFloat) -> some View {
        let round = board.rounds[index]
        let hitters = round.hitters
        let layout = portrait ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16 * u)) : AnyLayout(HStackLayout(alignment: .top, spacing: 16 * u))
        return layout {
            panel("In the field", u) {
                ForEach(board.slots, id: \.self) { s in line(s, round.name(s), u) }
            }
            if !hitters.isEmpty {
                panel("Batting", u) {
                    ForEach(Array(hitters.enumerated()), id: \.element) { i, s in line("\(i + 1)", round.name(s), u) }
                }
            }
        }
    }

    private func panel<C: View>(_ title: String, _ u: CGFloat, @ViewBuilder _ rows: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10 * u) {
            Text(title.uppercased()).font(.custom("BarlowCondensed-Bold", fixedSize: 24 * u)).tracking(2 * u).foregroundColor(Palette.accent)
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 10 * u, content: rows)
        }
        .padding(20 * u)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 20 * u))
    }

    private func line(_ slot: String, _ name: String?, _ u: CGFloat) -> some View {
        HStack(spacing: 12 * u) {
            Text(slot).font(.custom("DMMono-Medium", fixedSize: 24 * u)).foregroundColor(Palette.accent).frame(width: 46 * u, alignment: .leading)
            Text(name ?? "Open").font(.custom("Barlow-SemiBold", fixedSize: 30 * u)).lineLimit(1).minimumScaleFactor(0.6)
                .foregroundColor(name == nil ? Palette.muted : .white)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - iPad

struct PlayerBoardView: View {
    @ObservedObject var store: LiveStore
    @Environment(\.dismiss) private var dismiss
    @State private var picked: String?
    @State private var holding = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(store.teamName).font(.custom("BarlowCondensed-Bold", fixedSize: 20)).foregroundColor(Palette.muted)
                Spacer()
                exit
            }
            .padding(.horizontal, 24).padding(.top, 8)
            .clearOfWindowButtons()
            BoardContent(store: store) { id in withAnimation(.snappy) { picked = id } }
        }
        .background(Palette.background.ignoresSafeArea())
        .overlay {
            if let id = picked {
                PlayerCard(store: store, id: id) { withAnimation(.snappy) { picked = nil } }
                    .id(id)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        // The step moved on: what the card said may no longer be true.
        .onChange(of: store.plan.phaseKey) { _, _ in withAnimation { picked = nil } }
        .persistentSystemOverlays(.hidden)
        .statusBarHidden()
        .preferredColorScheme(.dark)
    }

    private var exit: some View {
        Label(holding ? "Keep holding" : "Hold to exit", systemImage: "lock.fill")
            .font(.custom("BarlowCondensed-Bold", fixedSize: 18))
            .foregroundColor(holding ? .black : Palette.muted)
            .padding(.horizontal, 16).frame(height: 44)
            .background {
                ZStack(alignment: .leading) {
                    Palette.card
                    GeometryReader { g in Palette.accent.frame(width: holding ? g.size.width : 0) }
                }
                .clipShape(Capsule())
            }
            .contentShape(Capsule())
            .onLongPressGesture(minimumDuration: 1.5, maximumDistance: 60) { dismiss() } onPressingChanged: { on in
                withAnimation(on ? .linear(duration: 1.5) : .easeOut(duration: 0.2)) { holding = on }
            }
            .accessibilityLabel("Exit player board")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { dismiss() }
    }
}

/// One player's card: where to go, with whom, what to work on, and what's after.
private struct PlayerCard: View {
    @ObservedObject var store: LiveStore
    let id: String
    let close: () -> Void
    @AppStorage(BoardPrefs.focusKey) private var showFocus = true
    @AppStorage(BoardPrefs.pointsKey) private var showPoints = true

    var body: some View {
        let s = store.spot(for: id)
        ZStack {
            Color.black.opacity(0.65).ignoresSafeArea().onTapGesture(perform: close)
                .accessibilityHidden(true)
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        Text(store.playerName(id)).font(.custom("BarlowCondensed-Black", fixedSize: 64)).lineLimit(1).minimumScaleFactor(0.5)
                        if let n = store.detail?.players[id]?.jerseyNumber, !n.isEmpty {
                            Text("#\(n)").font(.custom("DMMono-Medium", fixedSize: 32)).foregroundColor(Palette.accent)
                        }
                    }
                    .accessibilityAddTraits(.isHeader)
                    place(s)
                    if !s.with.isEmpty { block("With", s.with.map(store.playerName).joined(separator: ", ")) }
                    if showFocus, let f = s.focus, !f.isEmpty { block("Your focus", f, color: Palette.caution) }
                    if showPoints, let p = s.points, !p.isEmpty { block("Everyone works on", p) }
                    if let n = s.nextStation { block("Then", "Station \(s.nextNumber ?? 0): \(n.name ?? "Next station")", color: Palette.muted) }
                    if let n = s.nextPosition { block("Then", n, color: Palette.muted) }
                    Button(action: close) {
                        Text("Got it").font(.custom("BarlowCondensed-Bold", fixedSize: 28)).frame(maxWidth: .infinity).frame(height: 66)
                            .background(Palette.field, in: RoundedRectangle(cornerRadius: 16))
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.defaultAction)
                }
                .padding(36)
            }
            .scrollBounceBehavior(.basedOnSize)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 640)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 28))
            .overlay(RoundedRectangle(cornerRadius: 28).stroke(Palette.accent.opacity(0.4), lineWidth: 2))
            .padding(32)
            .accessibilityAddTraits(.isModal)
        }
        .foregroundColor(.white)
        // The next player shouldn't find this one's card open.
        .task {
            try? await Task.sleep(for: .seconds(20))
            if !Task.isCancelled { close() }
        }
    }

    @ViewBuilder private func place(_ s: PlayerSpot) -> some View {
        if let st = s.station {
            HStack(spacing: 20) {
                Text("\(s.stationNumber ?? 0)").font(.custom("BarlowCondensed-Black", fixedSize: 60))
                    .frame(width: 96, height: 96).background(Palette.field, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    tag(store.inTransition || store.inIntro ? "Go to" : "You're at", Palette.accent)
                    Text(st.name ?? "Station").font(.custom("BarlowCondensed-Bold", fixedSize: 42)).lineLimit(2).minimumScaleFactor(0.6)
                    let info = [st.sublocations?.name, st.leader].compactMap { $0 }.filter { !$0.isEmpty }
                    if !info.isEmpty { Text(info.joined(separator: " · ")).font(.custom("Barlow-Medium", fixedSize: 22)).foregroundColor(Palette.muted) }
                }
            }
            .accessibilityElement(children: .combine)
        } else if let p = s.position {
            big(store.inIntro ? "You start at" : "You're playing", p)
        } else if store.isBlock {
            big("Go to", "Check with a coach")
        } else {
            let area = store.current?.sublocations?.name
            big("Now", [store.current?.name, area].compactMap { $0 }.joined(separator: " · "))
        }
    }

    private func big(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            tag(title, Palette.accent)
            Text(text).font(.custom("BarlowCondensed-Bold", fixedSize: 42)).lineLimit(3).minimumScaleFactor(0.6)
        }
        .accessibilityElement(children: .combine)
    }

    private func block(_ title: String, _ text: String, color: Color = Palette.accent) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            tag(title, color)
            Text(text).font(.custom("Barlow-SemiBold", fixedSize: 26)).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func tag(_ s: String, _ c: Color) -> some View {
        Text(s.uppercased()).font(.custom("BarlowCondensed-Bold", fixedSize: 18)).tracking(1.8).foregroundColor(c)
    }
}
