import AVFoundation
import UIKit

/// What a coach hears during a live practice: the time's-up sound and the
/// announcer's voice. Kept on this phone, like the website's Live Practice
/// Audio setting, because the voices differ from device to device.
enum CueSound: String, CaseIterable {
    case whistle, buzzer, ding, beep

    var label: String { rawValue.capitalized }
}

enum AnnouncerVoice: String, CaseIterable {
    case daniel, samantha

    var label: String { rawValue.capitalized }

    /// The best copy of this voice on the phone (a downloaded enhanced one if
    /// there is one), or nil if it has none.
    var installed: AVSpeechSynthesisVoice? {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") && $0.name.lowercased().split(separator: " ").first.map(String.init) == rawValue }
            .max { $0.quality.rawValue < $1.quality.rawValue }
    }
}

enum CuePrefs {
    /// onKey is the live screen's speaker button: everything at once.
    static let onKey = "rop_live_audio_on", soundKey = "rop_audio_cue_pref", voiceKey = "rop_announcer_voice"
    static let soundOnKey = "rop_cue_sound_on", voiceOnKey = "rop_cue_voice_on", warningSoundKey = "rop_warning_sound"
    static let warningOnKey = "rop_warning_on", warningMinutesKey = "rop_warning_minutes"

    static var isOn: Bool { UserDefaults.standard.object(forKey: onKey) as? Bool ?? true }
    static var sound: CueSound { UserDefaults.standard.string(forKey: soundKey).flatMap(CueSound.init) ?? .whistle }
    static var voice: AnnouncerVoice { UserDefaults.standard.string(forKey: voiceKey).flatMap(AnnouncerVoice.init) ?? .daniel }
    static var warningSound: CueSound { UserDefaults.standard.string(forKey: warningSoundKey).flatMap(CueSound.init) ?? .beep }
    static var soundOn: Bool { isOn && flag(soundOnKey) }
    /// "No voice" used to be one of the voices.
    static var voiceOn: Bool { isOn && flag(voiceOnKey) && UserDefaults.standard.string(forKey: voiceKey) != "off" }

    /// The warning before time's up. The server sends the same one to a
    /// locked phone, so this is saved with the coach's reminders and kept
    /// here for the live screen and the watch.
    static let warningChoices = 1...5
    static var warningMinutes: Int { UserDefaults.standard.object(forKey: warningMinutesKey) as? Int ?? 2 }
    static var warningSeconds: Int { flag(warningOnKey) ? warningMinutes * 60 : 0 }
    static func minutesWord(_ n: Int) -> String {
        let words = ["One", "Two", "Three", "Four", "Five"]
        return "\(words.indices.contains(n - 1) ? words[n - 1] : "\(n)") minute\(n == 1 ? "" : "s")"
    }

    private static func flag(_ key: String) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    static func setAll(_ on: Bool) {
        let d = UserDefaults.standard
        d.set(on, forKey: onKey)
        // Nothing left to hear: the speaker button brings both back.
        if on, !soundOn, !voiceOn { setVoice(true); d.set(true, forKey: soundOnKey) }
        applyToLockedPhone()
    }
    static func setSound(_ on: Bool) { unmute(); UserDefaults.standard.set(on, forKey: soundOnKey); applyToLockedPhone() }
    static func setVoice(_ on: Bool) {
        unmute()
        let d = UserDefaults.standard
        if d.string(forKey: voiceKey) == "off" { d.removeObject(forKey: voiceKey) }
        d.set(on, forKey: voiceOnKey)
        applyToLockedPhone()
    }
    /// Changing one of the two while all sound is off changes only that one.
    private static func unmute() {
        guard !isOn else { return }
        let d = UserDefaults.standard
        d.set(true, forKey: onKey); d.set(false, forKey: soundOnKey); d.set(false, forKey: voiceOnKey)
    }

    /// The live screen is on screen right now.
    static var liveScreenOpen = false { didSet { applyToLockedPhone() } }

    /// Alerts on a locked phone always name beep.wav and whistle.wav, whether
    /// this app or the server sends them. iOS looks in the app's
    /// Library/Sounds before the app itself, so files there under those names
    /// play instead: the chosen sound, or silence when sounds are off or the
    /// live screen is open, which plays its own cues.
    static func applyToLockedPhone() {
        let files = FileManager.default
        guard let library = files.urls(for: .libraryDirectory, in: .userDomainMask).first else { return }
        let folder = library.appendingPathComponent("Sounds")
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        let warning = folder.appendingPathComponent("beep.wav"), time = folder.appendingPathComponent("whistle.wav")
        try? files.removeItem(at: warning)
        try? files.removeItem(at: time)
        if !soundOn || liveScreenOpen {
            try? silence.write(to: warning)
            try? silence.write(to: time)
        } else {
            for (choice, standard, file) in [(warningSound, CueSound.beep, warning), (sound, .whistle, time)] where choice != standard {
                if let source = Bundle.main.url(forResource: choice.rawValue, withExtension: "wav") { try? files.copyItem(at: source, to: file) }
            }
        }
    }

    /// Half a second of nothing, as a WAV file (8 kHz, mono, 16-bit).
    private static var silence: Data {
        let size: UInt32 = 8000
        var wav = Data("RIFF".utf8)
        func add(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { wav.append(contentsOf: $0) } }
        func add16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { wav.append(contentsOf: $0) } }
        add(size + 36)
        wav.append(Data("WAVEfmt ".utf8))
        add(16)
        add16(1)
        add16(1)
        add(8000)
        add(16000)
        add16(2)
        add16(16)
        wav.append(Data("data".utf8))
        add(size)
        wav.append(Data(count: Int(size)))
        return wav
    }
}

// The warning and time's-up, played natively: a real audio session
// that lowers (ducks) whatever else is playing while a cue sounds, plus a
// haptic. No silent looping track and no Wake Lock tricks, which the web
// needs only because a browser tab can't hold an audio session of its own.
// The sound files are copies of the web app's public/audio files, kept at the
// bundle root so locked-phone notifications (LockedCues) can use them too.
//
// This covers the screen being open; LockedCues covers the phone locked.
final class LiveCues: NSObject, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
    private var player: AVAudioPlayer?
    private let synthesizer = AVSpeechSynthesizer()
    private var toSay: String?
    /// What's being said now.
    private var utterance: AVSpeechUtterance?
    private var warnedKey: String?
    private var timeKey: String?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func activate() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.duckOthers])
    }

    func deactivate() { stopAll() }

    func stopAll() {
        toSay = nil
        player?.stop()
        player = nil
        quiet()
        release()
    }

    // Called every tick. Fires each cue once per phase, and again if time is
    // added after it. A phase that moves on by itself (a transition or an
    // intro) gets no time's-up sound, as on the website.
    func update(phaseKey: String, phaseSeconds: Int, remaining: Double, running: Bool, advancesItself: Bool) {
        guard running, phaseSeconds > 0 else { return }
        let warning = CuePrefs.warningSeconds, warnAt = Double(warning)
        if remaining > warnAt + 10 { warnedKey = nil }
        if remaining > 5 { timeKey = nil }
        if warning > 0, phaseSeconds > warning + 30, remaining <= warnAt, remaining > warnAt - 5, warnedKey != phaseKey {
            warnedKey = phaseKey
            cue(CuePrefs.warningSound, "\(CuePrefs.minutesWord(warning / 60)) remaining.")
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
        if remaining <= 0, remaining > -5, timeKey != phaseKey {
            timeKey = phaseKey
            if !advancesItself { cue(CuePrefs.sound, "Time") }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }

    func tap() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    /// The sound and the voice, whichever of them are on.
    func cue(_ sound: CueSound, _ words: String) {
        if CuePrefs.soundOn { play(sound, then: CuePrefs.voiceOn ? words : nil) }
        else if CuePrefs.voiceOn { say(words) }
    }

    /// The sound, then the voice. If the sound can't play, the voice still does.
    func play(_ sound: CueSound, then words: String? = nil) {
        quiet()
        player?.stop()
        try? AVAudioSession.sharedInstance().setActive(true)
        toSay = words
        player = Bundle.main.url(forResource: sound.rawValue, withExtension: "wav").flatMap { try? AVAudioPlayer(contentsOf: $0) }
        player?.delegate = self
        if player?.play() != true { sayNext() }
    }

    func say(_ words: String) {
        toSay = words
        player?.stop()
        player = nil
        quiet()
        try? AVAudioSession.sharedInstance().setActive(true)
        sayNext()
    }

    private func quiet() {
        utterance = nil
        synthesizer.stopSpeaking(at: .immediate)
    }

    private func sayNext() {
        guard let words = toSay else { return release() }
        toSay = nil
        let voice = CuePrefs.voice
        let u = AVSpeechUtterance(string: words)
        u.voice = voice.installed ?? AVSpeechSynthesisVoice(language: "en-US")
        u.rate = AVSpeechUtteranceDefaultSpeechRate * 0.95
        utterance = u
        synthesizer.speak(u)
        // In case iOS never says it finished.
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.finished(u) }
    }

    private func finished(_ u: AVSpeechUtterance) {
        guard u === utterance else { return }
        utterance = nil
        release()
    }

    /// Lets the coach's music come back up once nothing is sounding.
    private func release() {
        guard player?.isPlaying != true, utterance == nil, toSay == nil else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    func audioPlayerDidFinishPlaying(_ finished: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { if finished === self.player { self.player = nil; self.sayNext() } }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { self.finished(utterance) }
    }
}
