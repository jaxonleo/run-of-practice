import SwiftUI
import HealthKit
import WatchKit

// The phone opens the app into practice mode (HKHealthStore.startWatchApp)
// when a practice goes live; that arrives here, possibly in the background.
final class WatchAppDelegate: NSObject, WKApplicationDelegate {
    func handle(_ workoutConfiguration: HKWorkoutConfiguration) {
        Task { @MainActor in WatchStore.shared.launchedForPractice() }
    }
}

@main
struct RunOfPracticeWatchApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @WKApplicationDelegateAdaptor(WatchAppDelegate.self) private var delegate
    @StateObject private var store = WatchStore.shared

    init() {
        WatchStore.shared.activate()
    }

    var body: some Scene {
        WindowGroup {
            WatchLiveView(store: store)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { store.becameActive() } else { store.resignedActive() }
        }
    }
}

// One screen: what's happening, the clock, and a big Next, with Back and
// pause alongside. Everything else lives on the phone.
struct WatchLiveView: View {
    @ObservedObject var store: WatchStore
    @ObservedObject private var workout = WatchStore.shared.workout
    @State private var confirmEnd = false
    // Wrist down in practice mode (always-on): a calm, glanceable version.
    @Environment(\.isLuminanceReduced) private var dimmed

    var body: some View {
        Group {
            if !store.hasPractice {
                waiting
            } else if store.session == nil || store.plan.current == nil {
                ProgressView()
            } else if store.session?.status != "active" {
                VStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill").font(.title).foregroundStyle(Palette.accent)
                    Text("Practice complete").font(.headline)
                }
            } else if dimmed {
                glance
            } else {
                live
            }
        }
        .onAppear { store.becameActive() }
        .alert("End practice?", isPresented: $confirmEnd) {
            Button("End", role: .destructive) { store.send("end", ["status": "completed"]) }
            Button("Keep going", role: .cancel) {}
        }
    }

    private var waiting: some View {
        VStack(spacing: 8) {
            Image(systemName: "stopwatch").font(.title2).foregroundStyle(Palette.accent)
            Text("Start or open a practice on your iPhone to run it from here.")
                .font(.footnote).multilineTextAlignment(.center).foregroundStyle(.secondary)
            Label(store.phoneReachable ? "iPhone connected" : "iPhone not connected",
                  systemImage: store.phoneReachable ? "iphone" : "iphone.slash")
                .font(.caption2).foregroundStyle(store.phoneReachable ? Palette.accent : Palette.caution)
        }
        .padding()
    }

    // Always-on (wrist down): what's on and the minutes left, no buttons.
    private var glance: some View {
        let p = store.plan
        let mins = Int((max(0, p.remaining) / 60).rounded(.up))
        return VStack(alignment: .leading, spacing: 4) {
            Text(p.phaseLabel.uppercased())
                .font(.system(size: 11, weight: .heavy)).foregroundStyle(.secondary).lineLimit(1)
            Text(p.displayTitle).font(.system(size: 16, weight: .bold)).lineLimit(2)
            Text(p.isPaused ? "Paused" : (p.remaining < 0 ? "Over time" : "\(mins) min left"))
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .foregroundStyle(p.remaining < 0 ? Palette.danger : (p.isPaused ? Palette.caution : Palette.accent))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // Fits one screen without scrolling: label, title, clock with pause,
    // progress, then Back beside a wide Next.
    private var live: some View {
        let p = store.plan
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(p.phaseLabel.uppercased())
                    .font(.system(size: 11, weight: .heavy))
                    .foregroundStyle(p.inTransition ? Palette.caution : Palette.accent)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if workout.running {
                    // Practice mode is on (keeps running with the wrist down).
                    Image(systemName: "figure.run").font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Palette.accent)
                        .accessibilityLabel("Practice mode on")
                }
            }
            Text(p.displayTitle)
                .font(.system(size: 16, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            HStack(alignment: .center) {
                Text(clockText(p.remaining))
                    .font(.system(size: 34, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(p.remaining < 0 ? Palette.danger : (p.isPaused ? Palette.caution : .white))
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if p.isController {
                    Button { store.send("toggle_play") } label: {
                        Image(systemName: p.isPaused ? "play.fill" : "pause.fill").font(.system(size: 15, weight: .bold))
                    }
                    .frame(width: 40, height: 40)
                    .clipShape(Circle())
                    .disabled(store.sending)
                    .accessibilityLabel(p.isPaused ? "Resume" : "Pause")
                }
            }
            ProgressView(value: p.progress)
                .tint(p.remaining < 0 ? Palette.danger : Palette.accent)
            if p.isController {
                HStack(spacing: 6) {
                    Button { store.send("go_back") } label: {
                        Image(systemName: "chevron.left").font(.system(size: 15, weight: .bold))
                    }
                    .frame(width: 40)
                    .disabled(!p.canGoBack || store.sending)
                    .accessibilityLabel("Back")
                    Button {
                        if p.isFinalStep { confirmEnd = true } else { store.send("advance") }
                    } label: {
                        Text(p.nextLabel).font(.system(size: 16, weight: .heavy)).lineLimit(1).minimumScaleFactor(0.6)
                            .frame(maxWidth: .infinity)
                    }
                    .tint(p.isFinalStep ? Palette.danger : Palette.field)
                    .buttonStyle(.borderedProminent)
                    .disabled(store.sending)
                }
                .padding(.top, 2)
            } else {
                Text("Another coach is running this practice.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func clockText(_ r: Double) -> String {
        let total = Int(abs(r).rounded(r >= 0 ? .up : .down))
        return (r < 0 ? "+" : "") + String(format: "%d:%02d", total / 60, total % 60)
    }
}

// Same colors as the phone's live screen.
private enum Palette {
    static let field = Color(red: 0.176, green: 0.416, blue: 0.31)
    static let accent = Color(red: 0.32, green: 0.72, blue: 0.53)
    static let caution = Color(red: 0.96, green: 0.62, blue: 0.2)
    static let danger = Color(red: 0.86, green: 0.3, blue: 0.24)
}
