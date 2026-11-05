import SwiftUI

// The scrimmage board on the live screen: the current round up top (who
// pitches, catches, plays where, bats, and the coach roles), and the whole
// board a tap away. Same layout as ScrimmageBoardView on the web: infield
// down the left, outfield down the right, hitters in order. Names come
// resolved from live_session_detail; the session's own board (edited on the
// web mid-practice) wins over the plan's.

struct ScrimmageRoundCard: View {
    let board: ScrimmageBoard
    let index: Int
    var highlighted = false
    var compact = false

    private static let infield = ["1B", "2B", "SS", "3B"]
    private static let outfield = ["LF", "CF", "RF"]

    var body: some View {
        let round = board.rounds[index]
        let slots = board.slots
        let other = slots.filter { $0 != "P" && $0 != "C" }
        let left = Self.infield.filter(other.contains) + other.filter { !Self.infield.contains($0) && !Self.outfield.contains($0) }
        let right = Self.outfield.filter(other.contains)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(board.label) \(index + 1)")
                    .font(.system(size: compact ? 16 : 18, weight: .heavy))
                    .foregroundColor(Palette.accent)
                if slots.contains("P") {
                    battery("P", round.name("P"))
                }
                if slots.contains("C") {
                    battery("C", round.name("C"))
                }
                if !slots.contains("P") {
                    Text("Coach Pitch").font(.system(size: 14, weight: .semibold)).foregroundColor(Palette.muted)
                }
                Spacer(minLength: 0)
            }
            if !left.isEmpty || !right.isEmpty {
                HStack(alignment: .top, spacing: 16) {
                    column(left, round)
                    if !right.isEmpty { column(right, round) }
                }
            }
            let hitters = round.hitters
            if !hitters.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("HITTING" + (board.config.absPerHitter.map { "  ·  \($0) AB\($0 == 1 ? "" : "s") each" } ?? ""))
                        .font(.system(size: 11, weight: .heavy)).tracking(1.3).foregroundColor(Palette.muted)
                    LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                              alignment: .leading, spacing: 4) {
                        ForEach(Array(hitters.enumerated()), id: \.element) { i, slot in
                            HStack(spacing: 6) {
                                Text("\(i + 1)").font(.system(size: 13, weight: .bold).monospacedDigit())
                                    .foregroundColor(Palette.muted).frame(width: 20, alignment: .trailing)
                                Text(round.name(slot) ?? "Open")
                                    .font(.system(size: compact ? 14 : 16, weight: .medium))
                                    .foregroundColor(round.name(slot) == nil ? Palette.muted : .white)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }
            let roles = board.config.coachRoles ?? []
            if !roles.isEmpty {
                Text(roles.map { "\($0.label): \((round.coachRoles[$0.id] ?? nil) ?? "Open")" }.joined(separator: "  ·  "))
                    .font(.system(size: 13)).foregroundColor(Palette.muted)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(highlighted ? Palette.accent : .clear, lineWidth: 2))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }

    private func battery(_ slot: String, _ name: String?) -> some View {
        (Text("\(slot) ").foregroundColor(Palette.muted) + Text(name ?? "Open").foregroundColor(name == nil ? Palette.muted : .white))
            .font(.system(size: compact ? 15 : 17, weight: .bold))
    }

    private func column(_ slots: [String], _ round: ScrimmageBoard.Round) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(slots, id: \.self) { s in
                HStack(spacing: 8) {
                    Text(s).font(.system(size: 13, weight: .bold, design: .monospaced)).foregroundColor(Palette.muted)
                        .frame(width: 28, alignment: .leading)
                    Text(round.name(s) ?? "Open")
                        .font(.system(size: compact ? 14 : 16, weight: .medium))
                        .foregroundColor(round.name(s) == nil ? Palette.muted : .white)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Live screen section: the round being played now (or first up, during
/// the intro), and a button for the whole board.
struct ScrimmageNowSection: View {
    @ObservedObject var store: LiveStore
    let board: ScrimmageBoard
    let showAll: () -> Void

    var body: some View {
        let idx = min(max(0, store.inIntro ? 0 : store.plan.scrimmageRound), board.rounds.count - 1)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text((store.inIntro ? "First up" : "Now").uppercased())
                    .font(.system(size: 12, weight: .heavy)).tracking(1.5).foregroundColor(Palette.muted)
                Spacer()
                Button(action: showAll) {
                    Label("Whole board", systemImage: "square.grid.3x3")
                        .font(.system(size: 14, weight: .semibold))
                }
                .tint(Palette.accent)
            }
            ScrimmageRoundCard(board: board, index: idx)
            if idx + 1 < board.rounds.count && !store.inIntro {
                Text("UP NEXT").font(.system(size: 12, weight: .heavy)).tracking(1.5).foregroundColor(Palette.muted)
                    .padding(.top, 4)
                ScrimmageRoundCard(board: board, index: idx + 1, compact: true)
                    .opacity(0.8)
            }
        }
    }
}

struct ScrimmageBoardSheet: View {
    @ObservedObject var store: LiveStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let board = store.scrimmageBoard, !board.rounds.isEmpty {
                    let cur = store.inIntro ? -1 : store.plan.scrimmageRound
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(spacing: 10) {
                                ForEach(board.rounds.indices, id: \.self) { i in
                                    ScrimmageRoundCard(board: board, index: i, highlighted: i == cur, compact: true)
                                        .opacity(i < cur ? 0.55 : 1)
                                        .id(i)
                                }
                            }
                            .padding(16)
                        }
                        .onAppear { if cur > 0 { proxy.scrollTo(cur, anchor: .top) } }
                    }
                } else {
                    Text("No board for this scrimmage.").foregroundColor(Palette.muted)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(Palette.background)
            .navigationTitle(store.current?.name ?? "Scrimmage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }
}
