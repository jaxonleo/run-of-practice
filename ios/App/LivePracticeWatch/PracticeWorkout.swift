import Foundation
import HealthKit

// Practice mode: a workout session for the length of a practice, so the
// watch app keeps running with the wrist down. The clock keeps ticking, the
// two-minute and time's-up taps arrive on time, timed transitions still move
// on, and raising the wrist shows the practice instead of the watch face.
//
// Only the session runs: there is no workout builder, so nothing (workout,
// calories, heart rate) is written to or read from Health, and the coach's
// Activity rings are untouched. Asking for workout permission is still
// required to start one; if the coach says no, the app works as before,
// on screen only.
@MainActor
final class PracticeWorkout: NSObject, ObservableObject {
    @Published private(set) var running = false
    /// Permission refused or the session failed; don't keep asking this practice.
    @Published private(set) var unavailable = false

    private let health = HKHealthStore()
    private var session: HKWorkoutSession?
    private var starting = false

    func start() async {
        guard session == nil, !starting, !unavailable, HKHealthStore.isHealthDataAvailable() else { return }
        starting = true
        defer { starting = false }
        do {
            try await health.requestAuthorization(toShare: [HKObjectType.workoutType()], read: [])
            switch health.authorizationStatus(for: HKObjectType.workoutType()) {
            case .sharingAuthorized: break
            case .sharingDenied: unavailable = true; return   // the coach said no: on-screen only
            default: return   // prompt closed unanswered: ask again next time the app opens
            }
            let config = HKWorkoutConfiguration()
            config.activityType = .other
            config.locationType = .outdoor
            let s = try HKWorkoutSession(healthStore: health, configuration: config)
            s.delegate = self
            session = s
            s.startActivity(with: Date())
            running = true
        } catch {
            unavailable = true
        }
    }

    func stop() {
        session?.end()
        session = nil
        running = false
    }

    /// A new practice gets a fresh try.
    func reset() {
        stop()
        unavailable = false
    }
}

extension PracticeWorkout: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                                    from fromState: HKWorkoutSessionState, date: Date) {
        Task { @MainActor in
            if toState == .ended || toState == .stopped {
                if self.session === workoutSession { self.session = nil }
                self.running = false
            }
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        Task { @MainActor in
            if self.session === workoutSession { self.session = nil }
            self.running = false
            self.unavailable = true
        }
    }
}
