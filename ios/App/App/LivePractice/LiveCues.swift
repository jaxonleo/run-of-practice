import AVFoundation
import UIKit

/// What a coach hears during a live practice: the time's-up sound and the
/// announcer's voice. Kept on this phone, like the website's Live Practice
/// Audio setting, because the voices differ from device to device.
enum CueSound: String, CaseIterable {
    case whistle, buzzer, ding, beep

    var label: String { rawValue.capitalized }
}

/// Daniel and Samantha, which every phone has, or any more natural English
/// voice the coach has downloaded, by its identifier. Siri's own voice isn't
/// one iOS lets other apps speak with.
struct AnnouncerVoice: RawRepresentable, Hashable {
    let rawValue: String
    init(rawValue: String) { self.rawValue = rawValue }

    static let daniel = AnnouncerVoice(rawValue: "daniel"), samantha = AnnouncerVoice(rawValue: "samantha")
    static var choices: [AnnouncerVoice] {
        let natural = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") && $0.quality != .default }
            .sorted { ($0.quality.rawValue, $1.name) > ($1.quality.rawValue, $0.name) }
        // The best copy of Daniel or Samantha is what those two already use.
        let used = [daniel, samantha].compactMap { $0.installed?.identifier }
        return [daniel, samantha].filter { $0.installed != nil } + natural.filter { !used.contains($0.identifier) }.map { AnnouncerVoice(rawValue: $0.identifier) }
    }

    var label: String {
        guard self != .daniel, self != .samantha else { return rawValue.capitalized }
        guard let v = installed else { return "A removed voice" }
        return v.name.contains("(") ? v.name : "\(v.name) (\(v.quality == .premium ? "Premium" : "Enhanced"))"
    }

    /// The best copy of this voice on the phone (a downloaded enhanced one if
    /// there is one), or nil if it has none.
    var installed: AVSpeechSynthesisVoice? {
        if self != .daniel, self != .samantha { return AVSpeechSynthesisVoice(identifier: rawValue) }
        return AVSpeechSynthesisVoice.speechVoices()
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
    static var voice: AnnouncerVoice { UserDefaults.standard.string(forKey: voiceKey).map(AnnouncerVoice.init(rawValue:)) ?? .daniel }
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
    /// play instead: the chosen sound followed by the announcer's words, either
    /// one alone, or silence when both are off or the live screen is open,
    /// which plays its own cues.
    static func applyToLockedPhone() {
        let files = FileManager.default
        guard let library = files.urls(for: .libraryDirectory, in: .userDomainMask).first else { return }
        let folder = library.appendingPathComponent("Sounds")
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        let warning = folder.appendingPathComponent("beep.wav"), time = folder.appendingPathComponent("whistle.wav")
        try? files.removeItem(at: warning)
        try? files.removeItem(at: time)
        if liveScreenOpen || (!soundOn && !voiceOn) {
            try? silence.write(to: warning)
            try? silence.write(to: time)
            return
        }
        for (choice, standard, words, file) in [(warningSound, CueSound.beep, warningWords, warning), (sound, .whistle, "Time", time)] {
            if voiceOn {
                let spoken = SpokenCue(sound: soundOn ? choice : nil, words: words, voice: voice)
                if let made = spoken.ready { try? files.copyItem(at: made, to: file); continue }
                // Made once per choice, then used from then on.
                spoken.make { if $0 { applyToLockedPhone() } }
            }
            // Until the words are ready, or with the voice off.
            if !soundOn { try? silence.write(to: file) }
            else if choice != standard, let source = Bundle.main.url(forResource: choice.rawValue, withExtension: "wav") { try? files.copyItem(at: source, to: file) }
        }
    }

    static var warningWords: String { "\(minutesWord(warningMinutes)) remaining." }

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

/// A cue's sound and the announcer's words in one short file, which is the
/// only way an alert on a locked phone can speak.
struct SpokenCue {
    let sound: CueSound?
    let words: String
    let voice: AnnouncerVoice

    /// Synthesizers at work, so each stays alive and none is started twice.
    private static var making: [URL: AVSpeechSynthesizer] = [:]

    private var file: URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let name = [sound?.rawValue ?? "voice", voice.installed?.identifier ?? "default", words].joined(separator: "-")
        return caches.appendingPathComponent("Cues").appendingPathComponent(name.map { $0.isLetter || $0.isNumber ? String($0) : "_" }.joined() + ".wav")
    }

    var ready: URL? { file.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil } }

    /// Calls back on the main queue, saying whether the file is there.
    func make(_ done: @escaping (Bool) -> Void) {
        guard let file, Self.making[file] == nil else { return }
        let synthesizer = AVSpeechSynthesizer()
        Self.making[file] = synthesizer
        let u = AVSpeechUtterance(string: words)
        u.voice = voice.installed ?? AVSpeechSynthesisVoice(language: "en-US")
        u.rate = AVSpeechUtteranceDefaultSpeechRate * 0.95
        var spoken: [AVAudioPCMBuffer] = []
        var finished = false
        synthesizer.write(u) { buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            DispatchQueue.main.async {
                if pcm.frameLength > 0 { spoken.append(pcm); return }
                // An empty buffer is the end.
                guard !finished else { return }
                finished = true
                let ok = Self.write(sound: sound, spoken: spoken, to: file)
                Self.making[file] = nil
                done(ok)
            }
        }
    }

    /// Speech comes out far quieter than the beep and whistle, too quiet for a
    /// field. Brings it up to their level, rounding off the peaks.
    private static func louder(_ words: [AVAudioPCMBuffer]) {
        func each(_ change: (UnsafeMutablePointer<Float>) -> Void) {
            for b in words { if let d = b.floatChannelData?[0] { for i in 0..<Int(b.frameLength) { change(d + i) } } }
        }
        var peak: Float = 0
        each { peak = max(peak, abs($0.pointee)) }
        guard peak > 0.01 else { return }
        each { $0.pointee = tanh($0.pointee / peak * 3.5) * 0.95 }
    }

    private static func write(sound: CueSound?, spoken: [AVAudioPCMBuffer], to file: URL) -> Bool {
        guard let rate = spoken.first?.format.sampleRate,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false) else { return false }
        func convert(_ b: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
            let room = AVAudioFrameCount(Double(b.frameLength) * rate / b.format.sampleRate) + 1024
            guard let c = AVAudioConverter(from: b.format, to: format), let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: room) else { return nil }
            var given = false
            var error: NSError?
            c.convert(to: out, error: &error) { _, status in
                status.pointee = given ? .endOfStream : .haveData
                defer { given = true }
                return given ? nil : b
            }
            return error == nil ? out : nil
        }
        var parts: [AVAudioPCMBuffer] = []
        if let sound {
            guard let url = Bundle.main.url(forResource: sound.rawValue, withExtension: "wav"), let source = try? AVAudioFile(forReading: url),
                  let whole = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: AVAudioFrameCount(source.length)),
                  (try? source.read(into: whole)) != nil, let fitted = convert(whole) else { return false }
            parts.append(fitted)
        }
        var words: [AVAudioPCMBuffer] = []
        for b in spoken { guard let fitted = convert(b) else { return false }; words.append(fitted) }
        louder(words)
        parts += words
        // Written beside its place and moved in, so a half-made file is never used.
        let files = FileManager.default, draft = file.deletingPathExtension().appendingPathExtension("part.wav")
        do {
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? files.removeItem(at: draft)
            do {
                let out = try AVAudioFile(forWriting: draft, settings: [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
                    AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
                ], commonFormat: .pcmFormatFloat32, interleaved: false)
                for p in parts { try out.write(from: p) }
            }
            try? files.removeItem(at: file)
            try files.moveItem(at: draft, to: file)
            return true
        } catch { return false }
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
