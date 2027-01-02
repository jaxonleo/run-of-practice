import SwiftUI

// The native live practice screen: what's happening now, the clock, and big
// Back / Next controls. Closing it (the chevron) goes back to the app's tabs
// and leaves the practice running; Home shows it as live to reopen. Groups,
// who's at each station and players' focus notes come from
// live_session_detail; Plan / Note / Attendance open LiveSheets.
struct LivePracticeView: View {
    @ObservedObject var store: LiveStore
    @State private var confirmEnd = false
    @State private var sheet: LiveSheet?
    @State private var showingBoard = false
    /// The station filling the screen, or nil for all of them.
    @State private var station: String?
    @AppStorage(BoardPrefs.tvKey) private var boardOnTV = true
    @AppStorage(BoardPrefs.focusKey) private var boardFocus = true
    @AppStorage(BoardPrefs.pointsKey) private var boardPoints = true
    @ObservedObject private var cast = BoardCast.shared

    enum LiveSheet: Identifiable {
        case overview, note, attendance, scrimmage
        case benchmark(BenchmarkTarget)
        case preview(PlanActivity)
        case player(PlayerCardTarget)
        var id: String {
            switch self {
            case .overview: return "overview"
            case .note: return "note"
            case .attendance: return "attendance"
            case .scrimmage: return "scrimmage"
            case .benchmark(let t): return "benchmark-\(t.id)"
            case .preview(let a): return "preview-\(a.id)"
            case .player(let t): return "player-\(t.id)"
            }
        }
    }

    var body: some View {
        ZStack {
            Palette.background.ignoresSafeArea()
            if store.session == nil || store.current == nil {
                ProgressView().tint(Palette.accent)
            } else if store.session?.status != "active" {
                if store.showsEndScreen { EndOfPracticeView(store: store) } else { ended }
            } else {
                content
            }
        }
        .background(BoardCaster(store: store, enabled: boardOnTV).frame(width: 1, height: 1).accessibilityHidden(true))
        .fullScreenCover(isPresented: $showingBoard) { PlayerBoardView(store: store) }
        .preferredColorScheme(.dark)
        // A coach leading a station is taken to it when the stations start, and
        // stays wherever they go after that.
        .onChange(of: stationsKey, initial: true) { _, _ in station = nil; goToMyStation() }
        .onChange(of: store.myStation?.id) { _, _ in if station == nil { goToMyStation() } }
        .onChange(of: store.current?.id) { _, _ in store.picked = nil }
        .onChange(of: store.cardRequest?.id) { _, id in
            if id != nil, let t = store.cardRequest { sheet = .player(t); store.cardRequest = nil }
        }
        .alert("End practice?", isPresented: $confirmEnd) {
            Button("End Practice", role: .destructive) { store.endPractice() }
            Button("Keep going", role: .cancel) {}
        } message: {
            Text(store.isSample ? "This finishes the sample." : "This finishes the practice for everyone.")
        }
        .sheet(item: $sheet) { which in
            switch which {
            case .overview: OverviewSheet(store: store)
            case .note: NoteSheet(store: store, station: station)
            case .attendance: AttendanceSheet(store: store)
            case .scrimmage: ScrimmageBoardSheet(store: store)
            case .player(let t): LivePlayerCard(store: store, target: t)
            case .benchmark(let t): BenchmarkSheet(store: store, target: t, teamId: store.detail?.teamId ?? "")
            case .preview(let a):
                NavigationStack {
                    ActivityPreview(store: store, activityId: a.id) { sheet = nil }
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { sheet = nil } } }
                }
                .preferredColorScheme(.dark)
            }
        }
        .alert("Something went wrong", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.errorMessage ?? "")
        }
    }

    private var stationsKey: String { "\(store.current?.id ?? "") \(store.inIntro)" }

    private func goToMyStation() {
        if store.isBlock, !store.inIntro, let mine = store.myStation { station = mine.id }
    }

    @ViewBuilder private var content: some View {
        if Pad.isPad {
            GeometryReader { geo in
                if geo.size.width >= 1000 { wideLayout(geo.size.width) }
                else if geo.size.width >= 700 { tallLayout }
                else { phoneLayout }
            }
        } else { phoneLayout }
    }

    // MARK: iPad

    /// Landscape: the plan, the clock and its controls, and who's where, all
    /// on screen at once.
    private func wideLayout(_ width: CGFloat) -> some View {
        VStack(spacing: 0) {
            header
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    sectionTitle("Run of Practice").padding(.leading, 20).padding(.top, 10)
                    OverviewList(store: store) { sheet = .preview($0) }.padding(.trailing, 14)
                }
                .frame(width: min(320, width * 0.25))
                divider
                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 16) { nowPlaying; clock }.padding(20)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) { detailsText }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 20).padding(.bottom, 20)
                    }
                    controls
                }
                .frame(maxWidth: .infinity)
                divider
                VStack(spacing: 0) {
                    actionBar(showsPlan: false).padding(.top, 10)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            if store.isBlock { stationArea } else { detailsPeople }
                        }
                        .padding(20)
                    }
                }
                .frame(width: width * 0.36)
            }
        }
    }

    /// Portrait: the clock across the top, then stations two across.
    private var tallLayout: some View {
        VStack(spacing: 0) {
            header
            actionBar(showsPlan: true)
            VStack(alignment: .leading, spacing: 16) { nowPlaying; clock }.padding(.horizontal, 24).padding(.vertical, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if store.isBlock { stationArea } else { detailsText; detailsPeople }
                    upNext
                }
                .padding(.horizontal, 24).padding(.bottom, 24)
            }
            controls
        }
    }

    private var divider: some View { Rectangle().fill(.white.opacity(0.1)).frame(width: 1) }

    /// What's on, the clock and the buttons never leave the screen; only what
    /// is between them scrolls, when there's more than fits.
    private var phoneLayout: some View {
        VStack(spacing: 0) {
            header
            actionBar(showsPlan: true)
            VStack(alignment: .leading, spacing: 8) { nowPlaying; phoneClock }
                .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if store.isBlock { stationArea } else {
                        detailsNow
                        detailsText
                        detailsGroups
                    }
                    upNext
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 16)
            }
            controls
        }
    }

    private var phoneClock: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Text(clockText)
                    .font(.system(size: 60, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundColor(store.remaining < 0 ? Palette.danger : .white)
                    .minimumScaleFactor(0.5).lineLimit(1)
                Spacer(minLength: 0)
                if store.isController {
                    roundButton("-1", "Take away a minute") { store.removeMinute() }
                    Button { store.togglePause() } label: {
                        Image(systemName: store.isPaused ? "play.fill" : "pause.fill").font(.system(size: 22, weight: .bold))
                            .frame(width: 56, height: 56).background(Palette.field, in: Circle())
                    }
                    .foregroundColor(.white)
                    .accessibilityLabel(store.isPaused ? "Resume" : "Pause")
                    roundButton("+1", "Add a minute") { store.addMinute() }
                }
            }
            ProgressView(value: store.progress).tint(store.remaining < 0 ? Palette.danger : Palette.accent)
            HStack {
                if store.isPaused { Text("PAUSED").font(.system(size: 13, weight: .heavy)).tracking(1.5).foregroundColor(Palette.caution) }
                PaceLine(store: store, compact: true)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 16))
    }

    private func roundButton(_ title: String, _ label: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(title).font(.system(size: 17, weight: .heavy).monospacedDigit()).frame(width: 46, height: 46)
                .background(.white.opacity(0.12), in: Circle())
        }
        .foregroundColor(.white)
        .accessibilityLabel(label)
    }

    // MARK: Header

    @AppStorage(CuePrefs.onKey) private var audioOn = true
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var header: some View {
        HStack(spacing: 10) {
            Button { store.close() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 16, weight: .bold))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.bordered)
            .tint(.white)
            .accessibilityLabel("Close live screen")
            Button { store.toggleAudio() } label: {
                Image(systemName: audioOn ? "speaker.wave.2.fill" : "speaker.slash.fill")
                    .font(.system(size: 15, weight: .bold))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.bordered)
            .tint(.white)
            .accessibilityLabel("Sounds and voice")
            .accessibilityValue(audioOn ? "On" : "Off")
            // On iPhone it's only about a TV, so it waits for one; still there
            // when switched off, to switch it back on.
            if Pad.isPad || cast.onTV || !boardOnTV { boardButton }
            Spacer()
            Circle()
                .fill(store.syncHealthy ? Palette.accent : Palette.caution)
                .frame(width: 8, height: 8)
            Text("LIVE").font(.system(size: 13, weight: .heavy)).tracking(1.5).foregroundColor(Palette.accent)
            Text(store.teamName).font(.system(size: 14, weight: .semibold)).foregroundColor(Palette.muted).lineLimit(1)
        }
        .padding(.horizontal, Pad.isPad ? 20 : 16)
        .padding(.vertical, Pad.isPad ? 10 : 5)
        .clearOfWindowButtons()
    }

    /// The player board on this iPad, and what a TV shows.
    private var boardButton: some View {
        Menu {
            if Pad.isPad {
                Button { showingBoard = true } label: { Label("Open player board", systemImage: "rectangle.inset.filled.and.person.filled") }
            }
            Section("On a TV (AirPlay or cable)") {
                Toggle("Show the player board", isOn: $boardOnTV)
            }
            Section("Players can see") {
                Toggle("Coaching focus", isOn: $boardPoints)
                if Pad.isPad { Toggle("Their own focus, after tapping their name", isOn: $boardFocus) }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: cast.onTV ? "tv.fill" : "tv").font(.system(size: 15, weight: .bold)).frame(height: 22)
                if Pad.isPad && sizeClass == .regular { Text("Player board").font(.system(size: 15, weight: .semibold)) }
            }
            .frame(minWidth: 22)
        }
        .menuActionDismissBehavior(.automatic)
        .buttonStyle(.bordered)
        .tint(cast.onTV ? Palette.accent : .white)
        .accessibilityLabel("Player board")
        .accessibilityValue(cast.onTV ? "On the TV" : "")
    }

    // MARK: Actions

    private func actionBar(showsPlan: Bool) -> some View {
        HStack(spacing: 8) {
            if showsPlan { actionButton("Plan", "list.bullet") { sheet = .overview } }
            if !store.isSample { actionButton("Note", "square.and.pencil") { sheet = .note } }
            actionButton(store.presentCount.map { "\($0)/\(store.rosterCount)" } ?? "Attendance", "person.2") { sheet = .attendance }
                .accessibilityLabel("Attendance")
        }
        .padding(.horizontal, Pad.isPad ? 20 : 16)
        .padding(.bottom, 6)
    }

    private func actionButton(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 15, weight: .semibold))
                .frame(maxWidth: .infinity).frame(height: Pad.isPad ? 40 : 30)
        }
        .buttonStyle(.bordered)
        .tint(.white)
    }

    // MARK: Now

    private var nowPlaying: some View {
        VStack(alignment: .leading, spacing: Pad.isPad ? 6 : 2) {
            Text(store.phaseLabel.uppercased())
                .font(.system(size: 13, weight: .heavy)).tracking(1.5)
                .foregroundColor(store.inTransition ? Palette.caution : Palette.accent)
            Text(titleText)
                .font(.system(size: Pad.isPad ? 34 : 28, weight: .black))
                .foregroundColor(.white)
                .minimumScaleFactor(0.6)
                .lineLimit(2)
            if let sub = subtitle {
                Text(sub).font(.system(size: 16, weight: .medium)).foregroundColor(Palette.muted)
            }
            if store.isSample {
                Text("Made-up players on this phone only. Nothing is saved. Tap Next to move along.")
                    .font(.system(size: 14, weight: .medium)).foregroundColor(Palette.muted).padding(.top, 4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if store.noSignal { noSignalBanner.padding(.top, 8) }
            if !store.isController {
                controllerBanner.padding(.top, 8)
            }
        }
    }

    private var titleText: String {
        guard let cur = store.current else { return "" }
        if store.isBlock && store.inTransition, store.stations.indices.contains(store.rotation + 1) {
            return "Rotate to \(store.stations[store.rotation + 1].name ?? "next station")"
        }
        return cur.name ?? "Untitled"
    }

    private var subtitle: String? {
        guard let cur = store.current else { return nil }
        let parts = [cur.leader.map { "Coach: \($0)" }, cur.sublocations?.name].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "  ·  ")
    }

    private var noSignalBanner: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "wifi.slash").font(.system(size: 14, weight: .bold)).foregroundColor(Palette.caution)
            Text(store.isController
                 ? "No signal. Keep running practice from this phone. Everyone else catches up when you're back."
                 : "No signal. This is the last update from the coach running practice.")
                .font(.system(size: 14, weight: .medium)).foregroundColor(.white)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Palette.card)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }

    private var controllerBanner: some View {
        HStack {
            Text("Another coach is running this practice.")
                .font(.system(size: 14, weight: .medium)).foregroundColor(.white)
            Spacer()
            Button("Take control") { store.takeControl() }
                .buttonStyle(.borderedProminent).tint(Palette.field)
        }
        .padding(12)
        .background(Palette.card)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    // MARK: Clock

    private var clock: some View {
        VStack(spacing: 14) {
            HStack(alignment: .center) {
                Text(clockText)
                    .font(.system(size: 84, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundColor(store.remaining < 0 ? Palette.danger : .white)
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                Spacer()
                if store.isController {
                    Button { store.togglePause() } label: {
                        Image(systemName: store.isPaused ? "play.fill" : "pause.fill")
                            .font(.system(size: 26, weight: .bold))
                            .frame(width: 68, height: 68)
                            .background(Palette.card)
                            .clipShape(Circle())
                    }
                    .foregroundColor(.white)
                    .accessibilityLabel(store.isPaused ? "Resume" : "Pause")
                    .keyboardShortcut(.space, modifiers: [])
                }
            }
            ProgressView(value: store.progress)
                .tint(store.remaining < 0 ? Palette.danger : Palette.accent)
            if store.isController {
                HStack(spacing: 12) {
                    smallButton("+1 min") { store.addMinute() }
                    smallButton("-1 min") { store.removeMinute() }
                }
            }
            PaceLine(store: store)
            if store.isPaused {
                Text("PAUSED").font(.system(size: 13, weight: .heavy)).tracking(1.5).foregroundColor(Palette.caution)
            }
        }
        .padding(18)
        .background(Palette.card)
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }

    private var clockText: String {
        let r = store.remaining
        let total = Int(abs(r).rounded(r >= 0 ? .up : .down))
        return (r < 0 ? "+" : "") + String(format: "%02d:%02d", total / 60, total % 60)
    }

    private func smallButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 15, weight: .bold)).frame(maxWidth: .infinity).frame(height: 44)
        }
        .buttonStyle(.bordered)
        .tint(.white)
    }

    // MARK: Stations

    @ViewBuilder private var stationArea: some View {
        if station != nil { LiveStationPage(store: store, focus: $station) { sheet = .benchmark($0) } } else { stationList }
    }

    private var stationList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle(store.inTransition ? "Heading to" : "Stations")
                Spacer()
                presentBadge
            }
            if let id = store.current?.id { WaitingPlayers(store: store, activityId: id) }
            LazyVGrid(columns: stationColumns, alignment: .leading, spacing: 8) {
                ForEach(Array(store.stations.enumerated()), id: \.element.id) { i, st in
                    StationCard(index: i, station: st, store: store, full: Pad.isPad,
                                record: store.benchmark(for: st.id).map { b in { sheet = .benchmark(b) } }) { station = st.id }
                }
            }
        }
    }

    /// One across on iPhone and in the landscape column, two in portrait iPad.
    private var stationColumns: [GridItem] {
        Pad.isPad ? [GridItem(.adaptive(minimum: 320), spacing: 10, alignment: .top)] : [GridItem(.flexible())]
    }

    @ViewBuilder private var presentBadge: some View {
        if let n = store.presentCount {
            Label("\(n) here", systemImage: "person.2.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Palette.muted)
                .accessibilityLabel("\(n) players here")
        }
    }

    // MARK: Details

    /// Recording, lineups, groups and focus notes.
    @ViewBuilder private var detailsPeople: some View {
        detailsNow
        detailsGroups
    }

    @ViewBuilder private var detailsGroups: some View {
        if let cur = store.current, !store.isBlock {
            GroupEditor(store: store, activity: cur)
            FocusList(notes: store.focus(for: cur.id), store: store)
        }
    }

    @ViewBuilder private var detailsNow: some View {
        if let cur = store.current, !store.isBlock {
            if let b = store.benchmark(for: cur.id) {
                recordButton(b.title ?? "benchmark") { sheet = .benchmark(b) }
            }
            if let board = store.scrimmageBoard, !board.rounds.isEmpty {
                ScrimmageNowSection(store: store, board: board) { sheet = .scrimmage }
            }
        }
    }

    @ViewBuilder private var detailsText: some View {
        if let cur = store.current, !store.isBlock {
            if !cur.checklistItems.isEmpty { LiveChecklist(store: store, activity: cur) }
            // Short when there are partners to fit under it.
            LiveWords(focus: cur.coachingPoints, description: cur.description, lines: Pad.isPad ? 6 : store.groups(for: cur.id).isEmpty ? 4 : 2).id(cur.id)
            if !cur.equipmentNames.isEmpty {
                LiveText("Equipment", cur.equipmentNames.joined(separator: ", "))
            }
        }
    }

    private func recordButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "stopwatch").font(.system(size: 22, weight: .semibold))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Record results").font(.system(size: 17, weight: .bold))
                    Text(title).font(.system(size: 14)).foregroundColor(Color(white: 0.85)).lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 14, weight: .bold))
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .background(Palette.field)
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .foregroundColor(.white)
    }

    @ViewBuilder private var upNext: some View {
        if !store.upNext.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("Up next")
                ForEach(store.upNext) { act in
                    HStack {
                        Text(act.name ?? "Untitled").font(.system(size: 16, weight: .medium))
                        Spacer()
                        Text(minutesText(act)).font(.system(size: 14, weight: .semibold).monospacedDigit()).foregroundColor(Palette.muted)
                    }
                    .padding(.vertical, 10).padding(.horizontal, 12)
                    .background(Palette.card)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }

    // Same total as actSecs() on the web for a station block.
    private func minutesText(_ act: PlanActivity) -> String {
        if act.isBlock {
            let n = act.liveStations.count
            let secs = n * act.stationSeconds + max(0, n - 1) * (act.rotates ? act.transitionSeconds : 0)
            return "\(secs / 60)m"
        }
        return "\(act.durationMinutes ?? 0)m"
    }

    private func sectionTitle(_ s: String) -> some View {
        Text(s.uppercased()).font(.system(size: 12, weight: .heavy)).tracking(1.5).foregroundColor(Palette.muted)
    }

    // MARK: Controls

    private var controls: some View {
        VStack(spacing: 0) {
            MovingBar(store: store, activityId: store.current?.id)
            buttons
        }
        .background(Palette.background.shadow(radius: 8))
    }

    private var buttons: some View {
        HStack(spacing: 12) {
            Button { store.back() } label: {
                Image(systemName: "chevron.left").font(.system(size: 22, weight: .bold)).frame(width: 64, height: 64)
            }
            .buttonStyle(.bordered).tint(.white)
            .disabled(!store.isController || !store.canGoBack || store.sending)
            .accessibilityLabel("Back")
            .keyboardShortcut(.leftArrow, modifiers: [])

            Button {
                if store.isFinalStep { confirmEnd = true } else { store.next() }
            } label: {
                VStack(spacing: 1) {
                    Text(store.nextLabel).font(.system(size: 22, weight: .heavy))
                    if let next = store.nextDetail { Text(next).font(.system(size: 14, weight: .semibold)).opacity(0.85).lineLimit(1) }
                }
                .frame(maxWidth: .infinity).frame(height: 64)
            }
            .buttonStyle(.borderedProminent)
            .tint(store.isFinalStep ? Palette.danger : Palette.field)
            .disabled(!store.isController || store.sending)
            .keyboardShortcut(.rightArrow, modifiers: [])
        }
        .padding(.horizontal, Pad.isPad ? 20 : 16)
        .padding(.top, 10)
        .padding(.bottom, Pad.isPad ? 8 : 4)
    }

    private var ended: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 56)).foregroundColor(Palette.accent)
            Text(store.isSample ? "That's a full practice" : "Practice complete").font(.system(size: 28, weight: .black)).foregroundColor(.white)
            if store.isSample {
                Text("With your own team, your assistants see the same screen, groups come from who showed up, and the practice is saved.")
                    .font(.system(size: 16)).foregroundColor(Palette.muted).multilineTextAlignment(.center)
                Button("Done") { store.close() }.buttonStyle(.borderedProminent).tint(Palette.field).controlSize(.large).padding(.top, 8)
            }
        }
        .padding(28)
    }
}

enum Palette {
    static let background = Color(red: 0.03, green: 0.11, blue: 0.067)   // #081c11, the app's dark field
    static let card = Color(red: 0.07, green: 0.16, blue: 0.11)
    static let field = Color(red: 0.176, green: 0.416, blue: 0.31)        // --field #2d6a4f
    static let accent = Color(red: 0.32, green: 0.72, blue: 0.53)
    static let caution = Color(red: 0.96, green: 0.62, blue: 0.2)
    static let danger = Color(red: 0.86, green: 0.3, blue: 0.24)
    static let muted = Color(white: 0.68)
}

// One station of a block: what it is, who leads it, and who's there now (or
// heading there, during a rotation). Its heading opens the station.
private struct StationCard: View {
    let index: Int
    let station: PlanStation
    @ObservedObject var store: LiveStore
    /// With room (iPad), what to watch for is here too.
    let full: Bool
    /// Opens the recorder when this station is a benchmark.
    var record: (() -> Void)?
    var open: () -> Void

    var body: some View {
        let activityId = store.current?.id ?? ""
        let number = store.groupNumber(atStation: index)
        VStack(alignment: .leading, spacing: 6) {
            Button(action: open) {
                HStack(spacing: 10) {
                    Text("\(index + 1)").font(.system(size: 14, weight: .heavy)).frame(width: 26, height: 26).background(Palette.field, in: Circle())
                    VStack(alignment: .leading, spacing: 1) {
                        Text(station.name ?? "Station \(index + 1)").font(.system(size: 17, weight: .bold)).lineLimit(1)
                        let info = [station.leader, station.sublocations?.name].compactMap { $0 }.filter { !$0.isEmpty }
                        if !info.isEmpty { Text(info.joined(separator: "  ·  ")).font(.system(size: 14)).foregroundColor(Palette.muted).lineLimit(1) }
                    }
                    Spacer(minLength: 0)
                    if record != nil { Image(systemName: "stopwatch").foregroundColor(Palette.accent).accessibilityLabel("Has results to record") }
                    Image(systemName: "chevron.right").font(.system(size: 13, weight: .bold)).foregroundColor(Palette.muted)
                }
                .foregroundColor(.white)
                .frame(minHeight: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens this station")
            if store.playersAt(station: index).isEmpty, store.picked == nil, let detail = store.detail {
                // With no signal, groups are only known for drills already opened.
                Text(detail.activityId == activityId ? "No group here this round" : store.noSignal ? "Groups show when you're back online" : "Loading groups…")
                    .font(.system(size: 14)).foregroundColor(Palette.muted)
            }
            GroupChips(store: store, activityId: activityId, number: number)
            if full {
                if let c = station.coachingPoints, !c.isEmpty { LiveText("Coaching focus", c) }
                if !station.equipmentNames.isEmpty { LiveText("Equipment", station.equipmentNames.joined(separator: ", ")) }
                if let record {
                    Button(action: record) {
                        Label("Record results", systemImage: "stopwatch").font(.system(size: 15, weight: .bold)).frame(maxWidth: .infinity).frame(height: 42)
                    }
                    .buttonStyle(.borderedProminent).tint(Palette.field)
                }
                let here = store.playersAt(station: index)
                FocusList(notes: store.focus(for: station.id).filter { here.contains($0.key) }, store: store)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .groupTarget(store, activityId, number)
    }
}

// A drill's player focus notes: present players whose focus areas match
// the drill's skill categories.
struct FocusList: View {
    let notes: [String: String]
    @ObservedObject var store: LiveStore

    var body: some View {
        let rows = notes.map { (id: $0.key, name: store.playerName($0.key), note: $0.value) }.sorted { $0.name < $1.name }
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("PLAYER FOCUS").font(.system(size: 12, weight: .heavy)).tracking(1.5).foregroundColor(Palette.muted)
                ForEach(rows, id: \.id) { r in
                    Button { store.cardRequest = PlayerCardTarget(playerId: r.id, activityId: store.current?.id) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.name).font(.system(size: 16, weight: .bold)).foregroundColor(.white)
                                Text(r.note).font(.system(size: 15)).foregroundColor(Color(white: 0.85)).multilineTextAlignment(.leading)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.system(size: 13, weight: .bold)).foregroundColor(Palette.muted)
                        }
                        .padding(.vertical, 8).padding(.horizontal, 12)
                        .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens their player card")
                }
            }
        }
    }
}

/// Under the clock: how far behind the scheduled end the plan is running, and
/// how much the coach has to make up. Quiet when there's nothing to do.
struct PaceLine: View {
    @ObservedObject var store: LiveStore
    /// One line, for the phone.
    var compact = false

    var body: some View {
        if let pace = store.pace {
            let end = pace.end.formatted(date: .omitted, time: .shortened)
            if pace.minutesBehind > 0, compact {
                Label("\(pace.minutesBehind) min behind to end at \(end)", systemImage: "clock.badge.exclamationmark")
                    .font(.system(size: 14, weight: .semibold)).foregroundColor(Palette.caution).lineLimit(1).minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if pace.minutesBehind > 0 {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: "clock.badge.exclamationmark").font(.system(size: 17, weight: .bold))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(pace.minutesBehind) min behind schedule").font(.system(size: 17, weight: .bold))
                        Text(store.index >= store.activities.count - 1
                             ? "This is the last activity. It should end at \(end)."
                             : "Make up \(pace.minutesBehind) min in the rest of the plan to end at \(end).")
                            .font(.system(size: 14)).foregroundColor(.white.opacity(0.85))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .foregroundColor(Palette.caution)
                .padding(12)
                .background(Palette.caution.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityElement(children: .combine)
            } else {
                Text(pace.minutesBehind == 0 ? "On time to end at \(end)" : "\(-pace.minutesBehind) min ahead, to end at \(end)")
                    .font(.system(size: 14, weight: .medium)).foregroundColor(Palette.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
