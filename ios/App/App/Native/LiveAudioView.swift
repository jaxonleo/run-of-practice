import SwiftUI

/// Settings > Live practice audio: the website's Time's Up Sound and
/// Announcer Voice. Choosing one plays it.
struct LiveAudioView: View {
    @AppStorage(CuePrefs.onKey) private var on = true
    @AppStorage(CuePrefs.soundKey) private var sound = CueSound.whistle
    @AppStorage(CuePrefs.voiceKey) private var voice = AnnouncerVoice.daniel
    @State private var cues = LiveCues()

    var body: some View {
        List {
            ROPSection {
                Toggle("Sounds and voice", isOn: $on)
                    .onChange(of: on) { CuePrefs.applyToLockedPhone() }
            } footer: { if !Pad.isPad { Text("Your phone still vibrates when this is off.") } }
            ROPSection("Time's up sound") {
                ForEach(CueSound.allCases, id: \.self) { s in
                    row(s.label, selected: s == sound) {
                        sound = s
                        CuePrefs.applyToLockedPhone()
                        cues.play(s)
                    }
                }
            }
            ROPSection {
                ForEach(AnnouncerVoice.allCases.filter { $0 == .off || $0 == voice || $0.installed != nil }, id: \.self) { v in
                    row(v.label, selected: v == voice) {
                        voice = v
                        if v == .off { cues.stopAll() } else { cues.say("Two minutes remaining.") }
                    }
                }
            } header: { SectionLabel("Announcer voice") } footer: {
                Text("Says \u{201C}Two minutes remaining\u{201D} and \u{201C}Time\u{201D} while the live screen is open. On a locked phone, alerts use the sound without the voice and follow your phone's silent switch.")
            }
        }
        .ropForm()
        .ropInlineTitle("Live practice audio")
        .onAppear { cues.activate() }
        .onDisappear { cues.stopAll() }
    }

    private func row(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).foregroundStyle(ROP.ink)
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(ROP.field) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint("Plays it")
    }
}
