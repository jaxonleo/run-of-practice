import SwiftUI

/// Settings > Reminders and sounds, "During live practice": the warning
/// before time's up and when it comes, the sounds, and the announcer's voice,
/// each switched on its own. Choosing a sound or voice plays it.
struct LiveCuesSection: View {
    @Binding var warningOn: Bool
    @Binding var minutes: Int
    /// Once the coach's saved choice has loaded.
    var canChangeWarning: Bool
    /// The warning itself is saved to the coach's account; the rest is this device's.
    var onChange: () -> Void

    // Watched so the switches redraw when CuePrefs changes them.
    @AppStorage(CuePrefs.onKey) private var allOn = true
    @AppStorage(CuePrefs.soundOnKey) private var soundOn = true
    @AppStorage(CuePrefs.voiceOnKey) private var voiceOn = true
    @AppStorage(CuePrefs.warningSoundKey) private var warningSound = CueSound.beep
    @AppStorage(CuePrefs.soundKey) private var timeSound = CueSound.whistle
    @AppStorage(CuePrefs.voiceKey) private var voice = AnnouncerVoice.daniel
    @State private var cues = LiveCues()

    private var warningWords: String { "\(CuePrefs.minutesWord(minutes)) remaining." }

    var body: some View {
        Group {
            ROPSection {
                Toggle(isOn: Binding(get: { warningOn }, set: { warningOn = $0; onChange() })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Warning before time\u{2019}s up").font(.barlow(16, .semibold)).foregroundStyle(ROP.ink)
                        Text("On every drill long enough for one.").font(.barlow(13)).foregroundStyle(ROP.textMuted)
                    }
                }
                .disabled(!canChangeWarning)
                if warningOn {
                    Stepper(value: Binding(get: { minutes }, set: { minutes = $0; onChange() }), in: CuePrefs.warningChoices) {
                        Text("\(minutes) min before")
                    }
                    .disabled(!canChangeWarning)
                }
            } header: { SectionLabel("During live practice") }
            ROPSection {
                Toggle("Sounds", isOn: Binding(get: { allOn && soundOn }, set: { CuePrefs.setSound($0); if !$0 { cues.stopAll() } }))
                    .font(.barlow(16, .semibold))
                if allOn && soundOn {
                    if warningOn { picker("Warning", $warningSound) }
                    picker("Time\u{2019}s up", $timeSound)
                }
            }
            ROPSection {
                Toggle("Voice", isOn: Binding(get: { CuePrefs.voiceOn && allOn && voiceOn }, set: { CuePrefs.setVoice($0); if !$0 { cues.stopAll() } }))
                    .font(.barlow(16, .semibold))
                if allOn && voiceOn {
                    Picker("Announcer", selection: Binding(get: { voice }, set: { voice = $0; cues.say(warningWords) })) {
                        ForEach(AnnouncerVoice.allCases.filter { $0 == voice || $0.installed != nil }, id: \.self) { Text($0.label).tag($0) }
                    }
                    Button { cues.cue(warningOn ? warningSound : timeSound, warningOn ? warningWords : "Time") } label: {
                        Label("Hear it", systemImage: "play.circle")
                    }
                }
            } footer: {
                Text("Your \(Pad.deviceName) says how long is left while the live screen is open. When it\u{2019}s locked, alerts play the sound without the voice and follow the silent switch.")
            }
        }
        .onAppear { cues.activate() }
        .onDisappear { cues.stopAll() }
    }

    private func picker(_ title: String, _ choice: Binding<CueSound>) -> some View {
        Picker(title, selection: Binding(get: { choice.wrappedValue }, set: { s in
            choice.wrappedValue = s
            CuePrefs.applyToLockedPhone()
            cues.play(s)
        })) {
            ForEach(CueSound.allCases, id: \.self) { Text($0.label).tag($0) }
        }
    }
}
