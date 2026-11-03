import SwiftUI

@main
struct RunOfPracticeWatchApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var store = WatchStore.shared

    init() {
        WatchStore.shared.activate()
    }

    var body: some Scene {
        WindowGroup {
            WatchLiveView(store: store)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { store.resume() } else { store.pause() }
        }
    }
}

// One screen: what's happening, the clock, and a big Next, with Back and
// pause alongside. Everything else lives on the phone.
struct WatchLiveView: View {
    @ObservedObject var store: WatchStore
    @State private var confirmEnd = false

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
            } else {
                live
            }
        }
        .onAppear { store.resume() }
        .alert("End practice?", isPresented: $confirmEnd) {
            Button("End", role: .destructive) { store.send("end", ["status": "completed"]) }
            Button("Keep going", role: .cancel) {}
        }
    }

    private var waiting: some View {
        VStack(spacing: 8) {
            Image(systemName: "stopwatch").font(.title2).foregroundStyle(Palette.accent)
            Text("Start a practice on your iPhone to run it from here.")
                .font(.footnote).multilineTextAlignment(.center).foregroundStyle(.secondary)
        }
        .padding()
    }

    // Fits one screen without scrolling: label, title, clock with pause,
    // progress, then Back beside a wide Next.
    private var live: some View {
        let p = store.plan
        return VStack(alignment: .leading, spacing: 4) {
            Text(p.phaseLabel.uppercased())
                .font(.system(size: 11, weight: .heavy))
                .foregroundStyle(p.inTransition ? Palette.caution : Palette.accent)
                .lineLimit(1)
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
