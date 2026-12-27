import AppIntents
import Foundation

// Siri and Shortcuts. "What's my next practice" answers from the cached
// schedule without opening the app; "Start practice" opens Practice Setup for
// today's practice (the same route a tapped reminder takes); the live
// controls (next activity, pause or resume, add a minute) act on the
// practice running on this device through the same live_session_command path
// as the buttons, so the server's controller rules still apply.

private enum ShortcutSchedule {
    /// Practices not cancelled or completed, from the start of today, soonest first.
    static func upcoming(_ s: Snapshot) -> [Practice] {
        let start = Calendar.current.startOfDay(for: Date())
        return s.practices
            .filter { !$0.isCompleted && !$0.isCancelled && ($0.date ?? .distantPast) >= start }
            .sorted { ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture) }
    }

    static func canRun(_ s: Snapshot, userId: String, teamId: String) -> Bool {
        if s.teams.first(where: { $0.id == teamId })?.isPaused == true { return false }
        if s.teams.first(where: { $0.id == teamId })?.ownerUserId?.lowercased() == userId { return true }
        return s.staff.contains {
            $0.teamId == teamId && $0.userId?.lowercased() == userId && ["head_coach", "assistant_coach"].contains($0.role ?? "")
        }
    }

    static func describe(_ p: Practice, in s: Snapshot) -> String {
        let team = s.teams.first { $0.id == p.teamId }
        let tz = team?.timeZone ?? .current
        var line = team?.name ?? PracticeFormat.title(p)
        if let d = p.date {
            let today = Calendar.current.isDateInToday(d), tomorrow = Calendar.current.isDateInTomorrow(d)
            let day = today ? "today" : tomorrow ? "tomorrow" : PracticeFormat.day(d, in: tz)
            line += ", \(day) at \(PracticeFormat.time(d, in: tz))"
        }
        if let loc = p.locationNameSnapshot, !loc.isEmpty { line += " at \(loc)" }
        return line
    }
}

struct NextPracticeIntent: AppIntent {
    static let title: LocalizedStringResource = "Next Practice"
    static let description = IntentDescription("Tells you when and where your next practice is.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let (_, s) = AppStore.cachedSnapshot() else {
            return .result(dialog: "Open Run of Practice and sign in first.")
        }
        guard let p = ShortcutSchedule.upcoming(s).first else {
            return .result(dialog: "You don't have any practices scheduled.")
        }
        return .result(dialog: "Your next practice: \(ShortcutSchedule.describe(p, in: s)).")
    }
}

struct StartPracticeIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Practice"
    static let description = IntentDescription("Opens Practice Setup for today's practice.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let (userId, s) = AppStore.cachedSnapshot() else {
            return .result(dialog: "Sign in to Run of Practice first.")
        }
        // A practice already running on this device: just bring it up.
        if let live = LiveStore.current {
            PushRouter.shared.pending = .live(live.practiceId)
            return .result(dialog: "Opening your practice.")
        }
        let today = ShortcutSchedule.upcoming(s).filter {
            ($0.date.map { Calendar.current.isDateInToday($0) } ?? false) && ShortcutSchedule.canRun(s, userId: userId, teamId: $0.teamId)
        }
        // One already started elsewhere first, then the soonest.
        let started = Set(s.liveSessions.map(\.practiceId))
        guard let p = today.first(where: { started.contains($0.id) }) ?? today.first else {
            return .result(dialog: "You don't have a practice to run today.")
        }
        PushRouter.shared.pending = .setup(p.id)
        return .result(dialog: "Starting \(s.teams.first { $0.id == p.teamId }?.name ?? "practice").")
    }
}

/// The live controls share this: no practice running here, no command.
@MainActor
private func withLivePractice(_ act: (LiveStore) -> String) -> String {
    guard let live = LiveStore.current, live.session != nil else {
        return "No practice is running on this device."
    }
    return act(live)
}

struct NextActivityIntent: AppIntent {
    static let title: LocalizedStringResource = "Next Activity"
    static let description = IntentDescription("Moves the practice running on this device to the next activity.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let reply = withLivePractice { live in live.next(); return "Moving on." }
        return .result(dialog: "\(reply)")
    }
}

struct PausePracticeIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause or Resume Practice"
    static let description = IntentDescription("Pauses the practice running on this device, or resumes it if it's paused.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let reply = withLivePractice { live in
            let paused = live.session?.pausedAt != nil
            live.togglePause()
            return paused ? "Resuming." : "Paused."
        }
        return .result(dialog: "\(reply)")
    }
}

struct AddMinuteIntent: AppIntent {
    static let title: LocalizedStringResource = "Add a Minute"
    static let description = IntentDescription("Adds a minute to the current activity of the practice running on this device.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let reply = withLivePractice { live in live.addMinute(); return "Added a minute." }
        return .result(dialog: "\(reply)")
    }
}

struct RunOfPracticeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: NextPracticeIntent(), phrases: [
            "When is my next practice in \(.applicationName)",
            "Next practice in \(.applicationName)",
            "What's my next \(.applicationName) practice",
        ], shortTitle: "Next Practice", systemImageName: "calendar")
        AppShortcut(intent: StartPracticeIntent(), phrases: [
            "Start practice in \(.applicationName)",
            "Start my \(.applicationName) practice",
        ], shortTitle: "Start Practice", systemImageName: "play.circle")
        AppShortcut(intent: NextActivityIntent(), phrases: [
            "Next activity in \(.applicationName)",
            "Move on in \(.applicationName)",
        ], shortTitle: "Next Activity", systemImageName: "forward.end")
        AppShortcut(intent: PausePracticeIntent(), phrases: [
            "Pause \(.applicationName)",
            "Pause practice in \(.applicationName)",
            "Resume practice in \(.applicationName)",
        ], shortTitle: "Pause or Resume", systemImageName: "pause.circle")
        AppShortcut(intent: AddMinuteIntent(), phrases: [
            "Add a minute in \(.applicationName)",
            "More time in \(.applicationName)",
        ], shortTitle: "Add a Minute", systemImageName: "plus.circle")
    }
}
