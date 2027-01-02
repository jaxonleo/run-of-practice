import SwiftUI

/// Any activity in the plan, looked at while another one runs: what it is,
/// who leads it and who's with whom, all of which can be changed ahead of
/// time. Nothing moves unless the coach asks to start it.
struct ActivityPreview: View {
    @ObservedObject var store: LiveStore
    let activityId: String
    var onStart: () -> Void = {}
    @State private var confirmStart = false

    private var act: PlanActivity? { store.activities.first { $0.id == activityId } }
    private var isNow: Bool { store.current?.id == activityId }

    var body: some View {
        ScrollView {
            if let act {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(isNow ? "HAPPENING NOW" : "PREVIEW").font(.system(size: 12, weight: .heavy)).tracking(1.5).foregroundColor(Palette.accent)
                        Text(act.name ?? "Untitled").font(.system(size: 28, weight: .black)).foregroundColor(.white)
                        let facts = ["\(LiveSheets.seconds(act) / 60) min", act.isBlock ? "\(act.liveStations.count) stations" : nil, act.sublocations?.name]
                        Text(facts.compactMap { $0 }.joined(separator: "  ·  ")).font(.system(size: 15, weight: .medium)).foregroundColor(Palette.muted)
                    }
                    if !act.isBlock, store.changer != nil || act.leader != nil {
                        LeadControl(name: act.leader.flatMap { $0.isEmpty ? nil : $0 }, target: .activity(act.id), changer: store.changer, needed: false)
                    }
                    if !act.checklistItems.isEmpty { LiveChecklist(store: store, activity: act) }
                    LiveWords(focus: act.coachingPoints, description: act.description)
                    if !act.equipmentNames.isEmpty { LiveText("Equipment", act.equipmentNames.joined(separator: ", ")) }
                    if act.isBlock { stations(act) } else { GroupEditor(store: store, activity: act) }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Palette.background)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                MovingBar(store: store, activityId: activityId)
                if !isNow, store.isController {
                    Button { confirmStart = true } label: {
                        Text("Start this now").font(.system(size: 18, weight: .heavy)).frame(maxWidth: .infinity).frame(height: 50)
                    }
                    .buttonStyle(.bordered).tint(.white)
                    .padding(.horizontal, 20).padding(.vertical, 10)
                    .background(Palette.background)
                    .confirmationDialog("Start \(act?.name ?? "this") now?", isPresented: $confirmStart, titleVisibility: .visible) {
                        Button("Start now") { store.jump(to: activityId); onStart() }
                    } message: { Text("The practice moves here and its clock starts, for everyone.") }
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task { await store.loadPlanGroups(activityId) }
        .onAppear { store.picked = nil }
        .onDisappear { store.picked = nil }
    }

    @ViewBuilder private func stations(_ act: PlanActivity) -> some View {
        WaitingPlayers(store: store, activityId: act.id)
        LiveLabel(act.rotates ? "Who starts where" : "Who's where")
        ForEach(Array(act.liveStations.enumerated()), id: \.element.id) { i, st in
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(i + 1)").font(.system(size: 15, weight: .heavy)).foregroundColor(Palette.accent)
                    Text(st.name ?? "Station \(i + 1)").font(.system(size: 18, weight: .bold)).foregroundColor(.white)
                    Spacer(minLength: 0)
                    if let area = st.sublocations?.name { Text(area).font(.system(size: 14, weight: .semibold)).foregroundColor(Palette.accent) }
                }
                if store.changer != nil || st.leader != nil {
                    LeadControl(name: st.leader.flatMap { $0.isEmpty ? nil : $0 }, target: .station(st.id), changer: store.changer)
                }
                // The block being run shows who is there this round.
                GroupChips(store: store, activityId: act.id, number: isNow ? store.groupNumber(atStation: i) : i + 1)
                LiveWords(focus: st.coachingPoints, description: st.description)
                if !st.equipmentNames.isEmpty { LiveText("Equipment", st.equipmentNames.joined(separator: ", ")) }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 12))
            .groupTarget(store, act.id, isNow ? store.groupNumber(atStation: i) : i + 1)
        }
    }
}
