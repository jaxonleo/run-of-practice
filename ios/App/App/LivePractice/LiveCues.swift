import AVFoundation
import UIKit

// Two-minute warning and time's-up, played natively: a real audio session
// that lowers (ducks) whatever else is playing, plus a haptic. No silent
// looping track and no Wake Lock tricks, which the web needs only because a
// browser tab can't hold an audio session of its own. The sound files are
// the web app's own (bundled under public/audio by `cap sync`).
//
// This covers the screen being open. Cues with the phone locked will come
// from the Live Activity / scheduled notifications work.
final class LiveCues {
    private var players: [String: AVAudioPlayer] = [:]
    private var warnedKey: String?
    private var timeKey: String?

    func activate() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.duckOthers])
        for name in ["beep", "whistle"] {
            if let url = Bundle.main.url(forResource: name, withExtension: "wav", subdirectory: "public/audio"),
               let player = try? AVAudioPlayer(contentsOf: url) {
                player.prepareToPlay()
                players[name] = player
            }
        }
    }

    func deactivate() {
        stopAll()
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    func stopAll() {
        players.values.forEach { $0.stop() }
    }

    // Called every tick. Fires each cue at most once per phase.
    func update(phaseKey: String, phaseSeconds: Int, remaining: Double, running: Bool) {
        guard running, phaseSeconds > 0 else { return }
        if phaseSeconds > 150, remaining <= 120, remaining > 115, warnedKey != phaseKey {
            warnedKey = phaseKey
            play("beep")
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
        if remaining <= 0, remaining > -5, timeKey != phaseKey {
            timeKey = phaseKey
            play("whistle")
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }

    func tap() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    private func play(_ name: String) {
        guard let player = players[name] else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        player.currentTime = 0
        player.play()
    }
}
