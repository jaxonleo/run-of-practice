import SwiftUI
import UIKit

// How a player is expected at one practice, set from a small icon on their
// row. Tap it and the choices open to tap; hold it and slide to a choice,
// then let go. Both use the same tray, so the quick way teaches itself.

enum PlannedStatus: String, CaseIterable, Identifiable {
    case coming, late, early, out
    var id: String { rawValue }

    var label: String {
        switch self {
        case .coming: return "Coming"
        case .late: return "Arriving late"
        case .early: return "Leaving early"
        case .out: return "Out"
        }
    }
    /// Two short lines at most, for the tray.
    var short: String {
        switch self {
        case .coming: return "Coming"
        case .late: return "Late"
        case .early: return "Leaves\u{00A0}early"
        case .out: return "Out"
        }
    }
    var icon: String {
        switch self {
        case .coming: return "checkmark"
        case .late: return "figure.walk.arrival"
        case .early: return "figure.walk.departure"
        case .out: return "xmark"
        }
    }
    var color: Color {
        switch self {
        case .coming: return ROP.field
        case .late, .early: return ROP.caution
        case .out: return ROP.danger
        }
    }
}

extension PlannedStatus {
    /// One practice's players, for the screens that run it. Nil when offline.
    static func byPlayer(_ api: LiveAPI, practiceId: String) async -> [String: PlannedStatus]? {
        struct Out: Decodable { let playerId: String }
        struct Part: Decodable { let playerId: String; let kind: String }
        guard let outs: [Out] = try? await api.select("planned_absences", ["select": "player_id", "practice_id": "eq.\(practiceId)"]) else { return nil }
        let parts: [Part] = (try? await api.select("planned_partial_attendance", ["select": "player_id,kind", "practice_id": "eq.\(practiceId)"])) ?? []
        var found: [String: PlannedStatus] = [:]
        for p in parts { found[p.playerId] = PlannedStatus(rawValue: p.kind) }
        for o in outs { found[o.playerId] = .out }
        return found
    }
}

/// The open tray: whose it is, and where their icon sits on screen.
struct StatusTray: Equatable {
    let id: String
    let icon: CGRect
    /// Set while a held finger is over a choice.
    var over: PlannedStatus?
    var held = false
}

/// One row: who (or which practice), what's been said, and the icon.
struct StatusRow: View {
    let id: String
    let title: String
    let detail: String?
    let status: PlannedStatus
    let options: [PlannedStatus]
    @Binding var tray: StatusTray?
    let pick: (PlannedStatus) -> Void
    @State private var icon = CGRect.zero
    @State private var from = CGPoint.zero
    @State private var moved = false

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).foregroundStyle(ROP.ink)
                if let detail { Text(detail).font(.barlow(13)).foregroundStyle(ROP.textMuted) }
            }
            Spacer(minLength: 4)
            if status != .coming {
                Text(status.label).font(.barlow(14, .semibold)).foregroundStyle(status.color)
            }
            Image(systemName: status.icon)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(status == .coming ? ROP.textDim : .white)
                .frame(width: 40, height: 40)
                .background(status == .coming ? ROP.surfaceSoft : status.color, in: Circle())
                .overlay(Circle().strokeBorder(tray?.id == id ? ROP.field : (status == .coming ? ROP.border : .clear), lineWidth: tray?.id == id ? 2.5 : 1))
                .frame(width: 48, height: 48)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { icon = $0 }
                .overlay { TapOrHold(onTap: open, onHold: held) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, detail].compactMap { $0 }.joined(separator: ", "))
        .accessibilityValue(status.label)
        .accessibilityHint("Swipe up or down to change")
        .accessibilityAdjustableAction { direction in
            let i = options.firstIndex(of: status) ?? 0
            pick(options[(i + (direction == .increment ? 1 : options.count - 1)) % options.count])
        }
        .accessibilityActions { ForEach(options) { o in Button(o.label) { pick(o) } } }
    }

    private func open() { tray = tray?.id == id ? nil : StatusTray(id: id, icon: icon) }

    private func held(_ state: UIGestureRecognizer.State, _ at: CGPoint) {
        switch state {
        case .began:
            from = at; moved = false
            tray = StatusTray(id: id, icon: icon, held: true)
        case .changed:
            guard tray?.id == id else { return }
            // Nothing is chosen until the finger sets off toward a choice.
            if !moved, hypot(at.x - from.x, at.y - from.y) < 14 { return }
            moved = true
            tray?.over = StatusTrayView.choice(at: at, icon: icon, options: options)
        case .ended:
            guard tray?.id == id else { return }
            if let over = tray?.over { pick(over); tray = nil }
            else if moved { tray = nil }        // slid away: no change
            else { tray?.held = false }         // just held: leave it open to tap
        default: tray = nil
        }
    }
}

/// The choices, just above the finger, across the width of the row.
struct StatusTrayView: View {
    @Binding var tray: StatusTray?
    let current: (String) -> PlannedStatus
    let options: (String) -> [PlannedStatus]
    let pick: (String, PlannedStatus) -> Void

    private static let cell: CGFloat = 82
    private static let height: CGFloat = 78

    /// Ends over the icon, so the last choice is a nudge away.
    static func frame(icon: CGRect, count: Int) -> CGRect {
        let w = CGFloat(count) * cell + 12
        let x = max(8, icon.maxX + 6 - w)
        // Above the finger, or below when there's no room.
        let above = icon.minY - height - 10
        return CGRect(x: x, y: above > 100 ? above : icon.maxY + 10, width: w, height: height)
    }

    static func choice(at p: CGPoint, icon: CGRect, options: [PlannedStatus]) -> PlannedStatus? {
        let f = frame(icon: icon, count: options.count)
        // The finger can stay low, on the row, and still choose.
        guard p.y > min(f.minY, icon.minY) - 50, p.y < max(f.maxY, icon.maxY) + 50, p.x > f.minX - 24, p.x < f.maxX + 40 else { return nil }
        return options[min(options.count - 1, max(0, Int((p.x - f.minX - 6) / cell)))]
    }

    var body: some View {
        GeometryReader { g in
            if let t = tray {
                let all = options(t.id), origin = g.frame(in: .global).origin
                let f = Self.frame(icon: t.icon, count: all.count)
                if !t.held {
                    Color.black.opacity(0.001).contentShape(Rectangle()).onTapGesture { tray = nil }
                        .accessibilityLabel("Close").accessibilityAddTraits(.isButton)
                }
                HStack(spacing: 0) {
                    ForEach(all) { o in
                        let on = t.over == o || (t.over == nil && current(t.id) == o)
                        Button { pick(t.id, o); tray = nil } label: {
                            VStack(spacing: 5) {
                                Image(systemName: o.icon).font(.system(size: 19, weight: .bold)).frame(height: 24)
                                Text(o.short).font(.condensed(14, .bold)).lineLimit(1).minimumScaleFactor(0.8)
                            }
                            .foregroundStyle(on ? .white : o.color)
                            .frame(width: Self.cell, height: Self.height - 12)
                            .background(on ? (o == .coming ? ROP.buttonFill : o.color) : .clear, in: RoundedRectangle(cornerRadius: ROP.radiusLarge))
                            .scaleEffect(t.over == o ? 1.08 : 1)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(o.label)
                    }
                }
                .padding(6)
                .background(ROP.surface, in: RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(ROP.field, lineWidth: 1.5))
                .shadow(color: .black.opacity(0.28), radius: 18, y: 6)
                .frame(width: f.width, height: f.height)
                .offset(x: f.minX - origin.x, y: f.minY - origin.y)
                .transition(.scale(scale: 0.6, anchor: .bottomTrailing).combined(with: .opacity))
                .animation(.snappy(duration: 0.14), value: t.over)
            }
        }
        // Closing, or under a held finger, it lets touches through to the rows.
        .allowsHitTesting(tray.map { !$0.held } ?? false)
        .animation(.snappy(duration: 0.2), value: tray?.id)
        .sensoryFeedback(.impact(weight: .medium), trigger: tray?.id) { _, now in now != nil }
        .sensoryFeedback(.selection, trigger: tray?.over) { _, now in now != nil }
    }
}

/// A tap, or a hold that follows the finger. UIKit's own long press, because
/// in a list SwiftUI's loses the finger to scrolling. Points are in the window.
struct TapOrHold: UIViewRepresentable {
    let onTap: () -> Void
    let onHold: (UIGestureRecognizer.State, CGPoint) -> Void

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .clear
        v.isAccessibilityElement = false
        let hold = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.held(_:)))
        hold.minimumPressDuration = 0.18
        v.addGestureRecognizer(hold)
        v.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped)))
        return v
    }
    func updateUIView(_ v: UIView, context: Context) { context.coordinator.parent = self }
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject {
        var parent: TapOrHold
        init(_ p: TapOrHold) { parent = p }
        @objc func tapped() { parent.onTap() }
        @objc func held(_ g: UILongPressGestureRecognizer) { parent.onHold(g.state, g.location(in: nil)) }
    }
}
