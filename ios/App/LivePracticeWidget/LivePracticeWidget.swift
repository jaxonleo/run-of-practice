import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

// The Live Activity for a running practice: lock screen banner plus the
// Dynamic Island. Data comes from LivePracticeAttributes (Shared/).
@main
struct LivePracticeWidgetBundle: WidgetBundle {
    var body: some Widget {
        LivePracticeActivityWidget()
    }
}

// The .small layout is what the Apple Watch shows for the mirrored activity
// (Smart Stack, and the card it raises at an alert). Without it, watchOS falls
// back to the Dynamic Island's compact pill. It needs iOS 18, so this
// extension targets iOS 18 (the app itself still runs on 17; on 17 there is
// no Live Activity, and the live screen and alerts work as before).
struct LivePracticeActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LivePracticeAttributes.self) { context in
            ActivityContentView(context: context)
                .activityBackgroundTint(Palette.background)
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: context.state.inTransition ? "arrow.triangle.2.circlepath" : "stopwatch")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundColor(context.state.inTransition ? Palette.caution : Palette.accent)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Clock(state: context.state, size: 26)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(context.state.phaseLabel.uppercased())
                            .font(.system(size: 12, weight: .heavy))
                            .foregroundColor(context.state.inTransition ? Palette.caution : Palette.accent)
                            .lineLimit(1)
                        Text(context.state.title)
                            .font(.system(size: 20, weight: .black))
                            .lineLimit(1)
                        PhaseProgress(state: context.state)
                        Controls(context: context)
                    }
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                Image(systemName: context.state.inTransition ? "arrow.triangle.2.circlepath" : "stopwatch")
                    .foregroundColor(context.state.inTransition ? Palette.caution : Palette.accent)
            } compactTrailing: {
                Clock(state: context.state, size: 14)
                    .frame(maxWidth: 52)
            } minimal: {
                Image(systemName: "stopwatch").foregroundColor(Palette.accent)
            }
        }
        .supplementalActivityFamilies([.small])
    }
}

// Lock screen (.medium) or the Apple Watch card (.small).
private struct ActivityContentView: View {
    let context: ActivityViewContext<LivePracticeAttributes>
    @Environment(\.activityFamily) private var family

    var body: some View {
        if family == .small {
            WatchCard(state: context.state)
        } else {
            LockScreenView(context: context)
        }
    }
}

// The watch card. Laid out like the top of the watch app's screen (status,
// drill, big clock, progress) so the two read as the same thing. It appears
// over the watch face or another app at the warning and Time alerts, so
// the status line says which alert it is; tapping it opens the watch app.
// (A Live Activity view is drawn when it is updated, so the time check here
// is right as of the alert that drew it.)
private struct WatchCard: View {
    let state: LivePracticeAttributes.ContentState

    private var status: (text: String, color: Color) {
        if state.pausedRemaining != nil { return ("PAUSED", Palette.caution) }
        if state.overtime == true { return ("TIME", Palette.danger) }
        let left = state.phaseEnd.timeIntervalSinceNow
        // The warning is 1 to 5 minutes, the coach's choice, so this says what
        // is left when the card is drawn rather than a fixed two.
        if left <= 305, left > 5, state.phaseEnd.timeIntervalSince(state.phaseStart) - left > 25 {
            return ("\(max(1, Int(((left - 5) / 60).rounded(.up)))) MIN LEFT", Palette.caution)
        }
        return (state.phaseLabel.uppercased(), state.inTransition ? Palette.caution : Palette.accent)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(status.text)
                .font(.system(size: 11, weight: .heavy))
                .foregroundColor(status.color)
                .lineLimit(1)
            Text(state.title)
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Clock(state: state, size: 30, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            PhaseProgress(state: state)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }
}

private struct LockScreenView: View {
    let context: ActivityViewContext<LivePracticeAttributes>

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if context.state.prompt == nil {
                HStack {
                    Text(context.state.phaseLabel.uppercased())
                        .font(.system(size: 12, weight: .heavy)).tracking(1.2)
                        .foregroundColor(context.state.inTransition ? Palette.caution : Palette.accent)
                        .layoutPriority(1)
                    Spacer()
                    Text(context.state.nextUp.map { "Up next: \($0)" } ?? context.attributes.teamName)
                        .font(.system(size: 12, weight: .semibold)).foregroundColor(Palette.muted)
                }
                .lineLimit(1)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(context.state.title)
                    .font(.system(size: 22, weight: .black)).foregroundColor(.white)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 12)
                Clock(state: context.state, size: 32)
            }
            if context.state.prompt == nil { PhaseProgress(state: context.state) }
            Controls(context: context)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }
}

// Pause, a minute more and Next, usable without unlocking. Next asks before
// it moves the practice (LockScreenActions). iOS doesn't let an app answer a
// press and hold on the lock screen, so the question does that job. In the
// Dynamic Island a press and hold opens the same buttons.
private struct Controls: View {
    let context: ActivityViewContext<LivePracticeAttributes>
    private var id: String { context.attributes.practiceId }

    var body: some View {
        if let prompt = context.state.prompt {
            VStack(alignment: .leading, spacing: 7) {
                Text(prompt.text).font(.system(size: 17, weight: .bold)).foregroundColor(.white).lineLimit(1).minimumScaleFactor(0.7)
                HStack(spacing: 8) {
                    // Yes is away from where Next was, so a double touch can't skip ahead.
                    if let yes = prompt.yes { button("go", from: prompt.from ?? "", fill: Palette.field) { Text(yes) } }
                    button("cancel", fill: .white.opacity(0.16)) { Text(prompt.yes == nil ? "OK" : "Not yet") }
                }
            }
        } else if context.attributes.canControl != false {
            HStack(spacing: 8) {
                button("pause", fill: .white.opacity(0.16), width: 60) {
                    Image(systemName: context.state.pausedRemaining == nil ? "pause.fill" : "play.fill")
                        .accessibilityLabel(context.state.pausedRemaining == nil ? "Pause" : "Resume")
                }
                button("add", fill: .white.opacity(0.16), width: 76) { Text("+1 min").accessibilityLabel("Add a minute") }
                button("ask", fill: Palette.field) { Label("Next", systemImage: "forward.end.fill") }
            }
        }
    }

    private func button(_ step: String, from: String = "", fill: Color, width: CGFloat? = nil, @ViewBuilder label: () -> some View) -> some View {
        Button(intent: LockScreenIntent(step, practiceId: id, from: from)) {
            label().font(.system(size: 16, weight: .bold)).foregroundColor(.white).lineLimit(1)
                .frame(maxWidth: width ?? .infinity).frame(height: 38)
                .background(fill, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

// Counts down to phaseEnd, then (once the server or the app marks the phase
// overtime) counts up past it in red, like the live screen. Both are drawn by
// the system, so they tick with the app suspended. The interval form is used
// because a date-styled timer renders as rounded text ("2 minutes") on the
// lock screen. Frozen while paused.
private struct Clock: View {
    let state: LivePracticeAttributes.ContentState
    let size: CGFloat
    var alignment: TextAlignment = .trailing

    var body: some View {
        Group {
            if let paused = state.pausedRemaining {
                Text(Self.format(paused)).foregroundColor(paused < 0 ? Palette.danger : .white)
            } else if state.overtime == true {
                // One concatenated Text, so the "+" sits right against the
                // digits (a timer Text on its own reserves its widest width,
                // which left a gap in an HStack).
                (Text("+") + Text(timerInterval: state.phaseEnd...state.phaseEnd.addingTimeInterval(24 * 3600), countsDown: false))
                    .foregroundColor(Palette.danger)
            } else {
                Text(timerInterval: state.phaseStart...max(state.phaseEnd, state.phaseStart), countsDown: true)
                    .foregroundColor(.white)
            }
        }
        .font(.system(size: size, weight: .bold, design: .rounded).monospacedDigit())
        .multilineTextAlignment(alignment)
    }

    static func format(_ seconds: Int) -> String {
        let s = abs(seconds)
        return (seconds < 0 ? "+" : "") + String(format: "%d:%02d", s / 60, s % 60)
    }
}

private struct PhaseProgress: View {
    let state: LivePracticeAttributes.ContentState

    var body: some View {
        if state.overtime == true {
            ProgressView(value: 1).tint(Palette.danger)
        } else if state.pausedRemaining == nil, state.phaseEnd > state.phaseStart {
            ProgressView(timerInterval: state.phaseStart...state.phaseEnd, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                .tint(state.inTransition ? Palette.caution : Palette.accent)
        }
    }
}

// Same colors as the app's live screen (LivePracticeView.swift).
private enum Palette {
    static let background = Color(red: 0.03, green: 0.11, blue: 0.067)
    static let field = Color(red: 0.176, green: 0.416, blue: 0.31)
    static let accent = Color(red: 0.32, green: 0.72, blue: 0.53)
    static let caution = Color(red: 0.96, green: 0.62, blue: 0.2)
    static let muted = Color(white: 0.68)
    static let danger = Color(red: 0.86, green: 0.3, blue: 0.24)
}
