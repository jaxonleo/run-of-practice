#if os(iOS)
import AppIntents

// The buttons on the lock screen and in the Dynamic Island. Drawn by the
// widget, run by the app (a LiveActivityIntent runs in the app's process,
// which the system wakes for it), without unlocking the phone.
enum LockScreenControls {
    /// Set by the app as it launches; the widget never runs one.
    nonisolated(unsafe) static var handler: (@Sendable (_ step: String, _ practiceId: String, _ from: String) async -> Void)?
}

struct LockScreenIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Control Practice"
    static let isDiscoverable = false
    static let authenticationPolicy = IntentAuthenticationPolicy.alwaysAllowed

    /// ask, go, cancel, pause or add.
    @Parameter(title: "Step") var step: String
    @Parameter(title: "Practice") var practiceId: String
    /// Where the practice was when the question was asked.
    @Parameter(title: "From") var from: String

    init() {}
    init(_ step: String, practiceId: String, from: String = "") {
        self.step = step
        self.practiceId = practiceId
        self.from = from
    }

    func perform() async throws -> some IntentResult {
        await LockScreenControls.handler?(step, practiceId, from)
        return .result()
    }
}
#endif
