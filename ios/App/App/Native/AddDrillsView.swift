import SwiftUI
import UIKit

// Adding drills, full screen. The plan is the green panel; the library is a
// drawer over it. Normally the drawer is up, leaving the last drill added
// showing at the top. Pull it down and the rest of the plan comes out from
// under the heartbeat line; scroll the library again and it slides back up.
// One drawer, two resting places, so a coach can go back and forth with a
// thumb while checking the plan against what it still needs.

struct AddDrillsView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var model: BuilderModel
    @ObservedObject var goals: PlanGoalsModel
    let sport: String?
    let onPick: (Drill) -> Void
    @State var category: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The plan is showing and the library is tucked away.
    @State private var open = false
    @State private var drag: CGFloat = 0
    @State private var cardHeight: CGFloat = 64
    /// How much of the plan is hidden above the panel's top edge.
    @State private var hiddenAbove: CGFloat = 0

    private static let peek: CGFloat = 176

    private var spring: Animation { reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.36, dampingFraction: 0.86) }

    private func settle(_ plan: Bool) {
        Keyboard.dismiss()
        withAnimation(spring) { open = plan; drag = 0 }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            GeometryReader { g in
                let height = g.size.height
                let up = min(height * 0.5, cardHeight + 34), down = max(up, height - Self.peek)
                let edge = place((open ? down : up) + drag, up, down)
                ZStack(alignment: .top) {
                    plan(height: edge)
                        .gesture(pull(up, down), including: open ? .subviews : .all)
                    drawer(pull(up, down))
                        .frame(height: height - up)
                        .background(alignment: .top) {
                            UnevenRoundedRectangle(topLeadingRadius: 20, topTrailingRadius: 20).fill(ROP.canvas)
                                .frame(height: height - up + 80)
                                .shadow(color: .black.opacity(0.25), radius: 10, y: -3)
                        }
                        // A drag wins over the button it started on.
                        .highPriorityGesture(pull(up, down), including: open ? .all : .subviews)
                        .offset(y: edge)
                }
            }
        }
        .background(ROP.fieldStrong.ignoresSafeArea())
        .ignoresSafeArea(.keyboard)
        .lightStatusBar()
        .tint(ROP.field)
        .sensoryFeedback(.impact(weight: .light), trigger: open)
    }

    /// Follows the finger between the two places, and resists past them.
    private func place(_ y: CGFloat, _ up: CGFloat, _ down: CGFloat) -> CGFloat {
        if y < up { return up - (up - y) * 0.15 }
        if y > down { return down + (y - down) * 0.15 }
        return y
    }

    private func pull(_ up: CGFloat, _ down: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { v in
                guard drag != 0 || abs(v.translation.height) > abs(v.translation.width) else { return }
                drag = v.translation.height
            }
            .onEnded { v in
                guard drag != 0 else { return }
                // Where it was heading, so a flick is enough.
                let end = (open ? down : up) + v.predictedEndTranslation.height
                settle(end > (up + down) / 2)
            }
    }

    // MARK: Plan

    private var header: some View {
        let total = model.planMinutes, length = model.durationMinutes, over = length > 0 && total > length
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Run of Practice").font(.condensed(22, .black)).foregroundStyle(.white).accessibilityAddTraits(.isHeader)
                Text(length > 0 ? "\(total) / \(length) min" : PracticeFormat.minutes(total))
                    .font(.mono(13, .medium)).foregroundStyle(over ? ROP.buttonFill : .white)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(over ? Color(hex: 0xFFD28A) : .white.opacity(0.16), in: Capsule())
                    .contentTransition(.numericText())
                    .accessibilityLabel(length > 0 ? "\(total) of \(length) minutes planned" : "\(total) minutes planned")
                Spacer(minLength: 0)
                Button("Done") { dismiss() }
                    .font(.condensed(17, .bold)).foregroundStyle(ROP.buttonFill)
                    .padding(.horizontal, 16).frame(minHeight: 36).background(.white, in: Capsule())
                    .frame(minHeight: 44).contentShape(Rectangle())
            }
            .padding(.leading, 16).padding(.trailing, 12).padding(.top, 6)
            if !goals.goals.isEmpty {
                GoalStrip(goals: goals.goals, mix: PlanMix(model.activities, store.data.library, borrowed: goals.borrowed),
                          length: length > 0 ? length : total, selected: category) { id in
                    withAnimation(.snappy) { category = category == id && !open ? nil : id }
                    settle(false)
                }
            }
        }
        .padding(.bottom, 4)
    }

    private func plan(height: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 8) {
                    if model.activities.isEmpty {
                        Text("Nothing planned yet. Add your first drill below.")
                            .font(.barlow(15)).foregroundStyle(.white.opacity(0.9)).frame(maxWidth: .infinity, minHeight: 60)
                    }
                    ForEach(Array(model.activities.enumerated()), id: \.element.id) { i, a in
                        PlanCard(number: i + 1, activity: a, startsAt: startTime(i), tz: store.team(model.teamId)?.timeZone ?? .current,
                                 minutes: a.isBlock ? nil : Binding(get: { model.activities.first { $0.id == a.id }?.minutes ?? a.minutes },
                                                                   set: { m in if let n = model.activities.firstIndex(where: { $0.id == a.id }) { model.activities[n].minutes = m } }),
                                 canMoveUp: i > 0, canMoveDown: i < model.activities.count - 1,
                                 onMove: { by in move(a.id, by) },
                                 onRemove: { withAnimation(.snappy) { model.activities.removeAll { $0.id == a.id } } })
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                                if a.id == model.activities.last?.id { cardHeight = h }
                            }
                            .onTapGesture { if !open { settle(true) } }
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .padding(.horizontal, 12).padding(.top, 17).padding(.bottom, 12)
                .id("plan")
                // Short plans sit at the top; long ones rest on the last drill.
                .frame(minHeight: height, alignment: .top)
                .onGeometryChange(for: CGFloat.self) { max(0, -$0.frame(in: .named("panel")).minY) } action: { hiddenAbove = $0 }
            }
            .coordinateSpace(.named("panel"))
            .defaultScrollAnchor(.bottom)
            .scrollDisabled(!open)
            .scrollIndicators(.hidden)
            .frame(height: height).clipped()
            .overlay(alignment: .top) { HeartbeatEdge(height: min(16, hiddenAbove), label: hiddenLabel) }
            .onChange(of: model.activities.last?.id) { withAnimation(spring) { proxy.scrollTo("plan", anchor: .bottom) } }
            .onChange(of: open) { _, now in if !now { withAnimation(spring) { proxy.scrollTo("plan", anchor: .bottom) } } }
        }
    }

    private var hiddenLabel: String {
        let n = model.activities.count - 1
        return open || drag != 0 || n < 1 ? "" : "\(n) more above"
    }

    private func startTime(_ i: Int) -> Date? {
        guard model.hasDate else { return nil }
        return model.start.addingTimeInterval(TimeInterval(model.activities.prefix(i).reduce(0) { $0 + $1.totalMinutes } * 60))
    }

    private func move(_ id: String, _ by: Int) {
        guard let i = model.activities.firstIndex(where: { $0.id == id }), model.activities.indices.contains(i + by) else { return }
        withAnimation(.snappy) { model.activities.swapAt(i, i + by) }
    }

    // MARK: Library

    private func drawer(_ pull: some Gesture) -> some View {
        VStack(spacing: 0) {
            Button { settle(!open) } label: {
                VStack(spacing: 6) {
                    Capsule().fill(ROP.textDim.opacity(0.6)).frame(width: 40, height: 5)
                    HStack {
                        Text("Add from library").font(.condensed(20, .bold)).foregroundStyle(ROP.ink)
                        Spacer()
                        HStack(spacing: 5) {
                            Text(open ? "Add more" : "See plan")
                            Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 11, weight: .bold))
                        }
                        .font(.condensed(15, .bold)).foregroundStyle(ROP.field)
                        .padding(.horizontal, 12).frame(minHeight: 32).background(ROP.fieldTint, in: Capsule())
                    }
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .highPriorityGesture(pull, including: open ? .subviews : .all)
            .accessibilityLabel(open ? "Add more drills" : "See the whole plan")
            DrillChooser(store: store, sport: sport, onPick: onPick, stays: true, drawer: true, tucked: open, category: $category,
                         onWake: { if open { settle(false) } }, onPullDown: { if !open { settle(true) } })
        }
    }
}

/// The edge drills slide under: a heartbeat that goes flat. Grows with the
/// scroll, as on the website, so nothing pops.
struct HeartbeatEdge: View {
    let height: CGFloat
    var label = ""

    var body: some View {
        HStack(spacing: 8) {
            Pulse().stroke(.white, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)).frame(height: height)
            if !label.isEmpty { Text(label).font(.barlow(12, .semibold)).foregroundStyle(.white).fixedSize() }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity).frame(height: height)
        .opacity(height / 16)
        .background(ROP.fieldStrong)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private struct Pulse: Shape {
        func path(in r: CGRect) -> Path {
            let points: [(CGFloat, CGFloat)] = [(0, 0.5), (0.06, 0.5), (0.075, 0.6), (0.09, 0.06), (0.105, 0.94), (0.12, 0.4), (0.135, 0.5), (1, 0.5)]
            return Path { p in p.addLines(points.map { CGPoint(x: r.minX + $0.0 * r.width, y: r.minY + $0.1 * r.height) }) }
        }
    }
}

private struct PlanCard: View {
    let number: Int
    let activity: BuilderActivity
    let startsAt: Date?
    let tz: TimeZone
    let minutes: Binding<Int>?
    let canMoveUp: Bool
    let canMoveDown: Bool
    let onMove: (Int) -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text("\(number)").font(.condensed(15, .bold)).foregroundStyle(.white)
                .frame(minWidth: 26, minHeight: 26).background(ROP.buttonFill, in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                if let startsAt { Text(PracticeFormat.time(startsAt, in: tz)).font(.mono(12)).foregroundStyle(ROP.textDim) }
                Text(activity.label).font(.condensed(18, .bold)).foregroundStyle(ROP.ink).lineLimit(2)
                if activity.isBlock {
                    Text(activity.stations.map { $0.name.nilIfBlank ?? "Station" }.joined(separator: " · ")).font(.barlow(13)).foregroundStyle(ROP.textMuted).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if let minutes { MinutesChip(title: "\(activity.label), length", minutes: minutes) }
            else { Text(PracticeFormat.minutes(activity.totalMinutes)).font(.mono(14, .medium)).foregroundStyle(ROP.field) }
            Menu {
                if canMoveUp { Button { onMove(-1) } label: { Label("Move up", systemImage: "arrow.up") } }
                if canMoveDown { Button { onMove(1) } label: { Label("Move down", systemImage: "arrow.down") } }
                Button(role: .destructive, action: onRemove) { Label("Take out of plan", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 15, weight: .bold)).foregroundStyle(ROP.textMuted)
                    .frame(width: 36, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("More for \(activity.label)")
        }
        .padding(.leading, 12).padding(.trailing, 4).padding(.vertical, 6)
        .frame(minHeight: 58)
        .background(ROP.surface, in: RoundedRectangle(cornerRadius: ROP.radiusLarge))
        .contentShape(Rectangle())
    }
}
