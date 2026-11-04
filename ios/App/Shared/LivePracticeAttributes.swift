import Foundation
#if os(iOS)
import ActivityKit

// What the lock screen / Dynamic Island Live Activity shows. Compiled into
// both the app (which starts and updates the activity from LiveStore) and the
// LivePracticeWidget extension (which draws it).
//
// The countdown is drawn by the system from phaseEnd, so it keeps ticking on
// the lock screen without any updates; the app only updates the activity when
// the phase itself changes (next drill, rotation, pause, +-1m).
@available(iOS 16.1, *)
struct LivePracticeAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var phaseLabel: String
        // When the current phase's planned time runs out. Moves with pauses
        // and +-1m, exactly like the live screen's own clock.
        var phaseEnd: Date
        // phaseEnd minus the phase's planned length, for the progress bar.
        var phaseStart: Date
        // Set while paused: the frozen seconds left (negative when over time).
        var pausedRemaining: Int?
        var nextUp: String?
        var inTransition: Bool
        // Past phaseEnd and still running: the clock counts up in red. The
        // server sets it with the "Time" update; optional so older payloads
        // still decode.
        var overtime: Bool?
    }

    var teamName: String
    var practiceId: String
}
#endif
