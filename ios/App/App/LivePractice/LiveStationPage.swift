import SwiftUI

/// One station, filling the live screen's content while the clock and the
/// controls stay put. A coach leading a station lands here when the stations
/// start; the strip across the top goes to any other, or back to all of them.
struct LiveStationPage: View {
    @ObservedObject var store: LiveStore
    @Binding var focus: String?
    var record: (BenchmarkTarget) -> Void

    private var index: Int { store.stations.firstIndex { $0.id == focus } ?? 0 }

    var body: some View {
        if store.stations.indices.contains(index), let activityId = store.current?.id {
            let station = store.stations[index]
            let players = store.playersAt(station: index)
            VStack(alignment: .leading, spacing: 12) {
                strip
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(station.name ?? "Station \(index + 1)").font(.system(size: 24, weight: .black)).foregroundColor(.white)
                        if store.myStation?.id == station.id {
                            Text("YOURS").font(.system(size: 11, weight: .heavy)).tracking(1.2).foregroundColor(.black)
                                .padding(.horizontal, 7).padding(.vertical, 3).background(Palette.accent, in: Capsule())
                        }
                        Spacer(minLength: 0)
                        if let area = station.sublocations?.name { Text(area).font(.system(size: 15, weight: .semibold)).foregroundColor(Palette.accent) }
                    }
                    if store.changer != nil || station.leader != nil {
                        LeadControl(name: station.leader.flatMap { $0.isEmpty ? nil : $0 }, target: .station(station.id), changer: store.changer)
                    }
                }
                WaitingPlayers(store: store, activityId: activityId)
                VStack(alignment: .leading, spacing: 6) {
                    LiveLabel(store.inTransition ? "Coming here" : "Here now")
                    if players.isEmpty && store.picked == nil {
                        Text("No group here this round").font(.system(size: 15)).foregroundColor(Palette.muted)
                    }
                    GroupChips(store: store, activityId: activityId, number: store.groupNumber(atStation: index))
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 12))
                .groupTarget(store, activityId, store.groupNumber(atStation: index))
                if let b = store.benchmark(for: station.id) {
                    Button { record(b) } label: {
                        Label("Record results", systemImage: "stopwatch").font(.system(size: 16, weight: .bold)).frame(maxWidth: .infinity).frame(height: 44)
                    }
                    .buttonStyle(.borderedProminent).tint(Palette.field)
                }
                LiveWords(focus: station.coachingPoints, description: station.description)
                let notes = store.focus(for: station.id).filter { players.contains($0.key) }
                FocusList(notes: notes, store: store)
                if !station.equipmentNames.isEmpty { LiveText("Equipment", station.equipmentNames.joined(separator: ", ")) }
                if let next = nextGroup {
                    LiveText("Next group here", next)
                }
            }
        }
    }

    /// Who comes to this station after this rotation.
    private var nextGroup: String? {
        let n = store.stations.count
        guard store.blockRotates, !store.inTransition, store.rotation < n - 1, let id = store.current?.id else { return nil }
        let number = ((index - (store.rotation + 1)) % n + n) % n + 1
        let ids = (store.groups(for: id).first { $0.groupNumber == number }?.playerIds ?? []).filter { store.status(of: $0) == "present" }
        return ids.isEmpty ? nil : ids.map(store.playerName).joined(separator: ", ")
    }

    private var strip: some View {
        HStack(spacing: 8) {
            tab("All stations", on: false) { focus = nil }
            ScrollViewReader { reader in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(store.stations.enumerated()), id: \.element.id) { i, st in
                            tab("\(i + 1)  \(st.name ?? "Station \(i + 1)")", on: i == index) { focus = st.id }.id(st.id)
                        }
                    }
                }
                .onAppear { reader.scrollTo(focus, anchor: .leading) }
                .onChange(of: focus) { _, now in withAnimation { reader.scrollTo(now, anchor: .leading) } }
            }
        }
    }

    private func tab(_ title: String, on: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            HStack(spacing: 4) {
                if title == "All stations" { Image(systemName: "chevron.left").font(.system(size: 12, weight: .heavy)) }
                Text(title).font(.system(size: 15, weight: .bold)).lineLimit(1)
            }
            .padding(.horizontal, 12).frame(height: 38)
            .background(on ? Palette.field : Palette.card, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain).foregroundColor(.white)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// What to watch for, then what to do; a long description opens on a tap.
struct LiveWords: View {
    let focus: String?
    let description: String?
    /// Lines shown before More.
    var lines = 4
    @State private var open = false
    @State private var shown: CGFloat = 0
    @State private var whole: CGFloat = 0

    var body: some View {
        if let focus, !focus.isEmpty { LiveText("Coaching focus", focus) }
        if let description, !description.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                LiveLabel("Description")
                Text(description).font(.system(size: 16)).foregroundColor(.white).lineLimit(open ? nil : lines)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shown = $0 }
                    .background(alignment: .top) {
                        // The same words uncut, only to know whether any are hidden.
                        Text(description).font(.system(size: 16)).fixedSize(horizontal: false, vertical: true).hidden().accessibilityHidden(true)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { whole = $0 }
                    }
                if open || whole > shown + 1 {
                    Button(open ? "Less" : "More") { withAnimation { open.toggle() } }
                        .font(.system(size: 15, weight: .bold)).foregroundColor(Palette.accent).frame(minHeight: 30)
                }
            }
        }
    }
}

struct LiveText: View {
    let title: String, text: String
    init(_ title: String, _ text: String) { self.title = title; self.text = text }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LiveLabel(title)
            Text(text).font(.system(size: 16)).foregroundColor(.white).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A checklist's steps, ticked off as they're done.
struct LiveChecklist: View {
    @ObservedObject var store: LiveStore
    let activity: PlanActivity

    var body: some View {
        let big = activity.checklistItems.count <= 7
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(activity.checklistItems.enumerated()), id: \.offset) { i, item in
                let key = "\(activity.id)-\(i)", on = store.ticked.contains(key)
                Button { if on { store.ticked.remove(key) } else { store.ticked.insert(key) } } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundColor(on ? Palette.accent : Palette.muted)
                        Text(item).foregroundColor(on ? Palette.muted : .white).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: big ? 18 : 16, weight: .medium))
                    .frame(minHeight: big ? 42 : 34)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}
