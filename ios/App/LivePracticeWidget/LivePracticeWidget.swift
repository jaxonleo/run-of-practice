import ActivityKit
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

struct LivePracticeActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LivePracticeAttributes.self) { context in
            LockScreenView(context: context)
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
                        if let next = context.state.nextUp {
                            Text("Up next: \(next)").font(.system(size: 13)).foregroundColor(Palette.muted).lineLimit(1)
                        }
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
    }
}

private struct LockScreenView: View {
    let context: ActivityViewContext<LivePracticeAttributes>

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(context.state.phaseLabel.uppercased())
                    .font(.system(size: 12, weight: .heavy)).tracking(1.2)
                    .foregroundColor(context.state.inTransition ? Palette.caution : Palette.accent)
                Spacer()
                Text(context.attributes.teamName)
                    .font(.system(size: 12, weight: .semibold)).foregroundColor(Palette.muted).lineLimit(1)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(context.state.title)
                    .font(.system(size: 22, weight: .black)).foregroundColor(.white)
                    .lineLimit(2).minimumScaleFactor(0.7)
                Spacer(minLength: 12)
                Clock(state: context.state, size: 34)
            }
            PhaseProgress(state: context.state)
            if let next = context.state.nextUp {
                Text("Up next: \(next)").font(.system(size: 14)).foregroundColor(Palette.muted).lineLimit(1)
            }
        }
        .padding(16)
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
        .multilineTextAlignment(.trailing)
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
    static let accent = Color(red: 0.32, green: 0.72, blue: 0.53)
    static let caution = Color(red: 0.96, green: 0.62, blue: 0.2)
    static let muted = Color(white: 0.68)
    static let danger = Color(red: 0.86, green: 0.3, blue: 0.24)
}
