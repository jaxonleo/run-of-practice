import SwiftUI

// Home: anything live right now, the next practice, then what's coming up.
struct HomeView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var live: LivePresenter
    @Binding var tab: AppTab

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(greeting)
                    .font(.barlow(16, .medium))
                    .foregroundStyle(ROP.textMuted)
                OfflineBanner(store: store)
                ForEach(store.liveNow, id: \.session.id) { item in
                    LiveNowCard(store: store, live: live, session: item.session, practice: item.practice)
                }
                if let next = store.upcoming.first(where: { store.liveSession(for: $0.id) == nil }) {
                    SectionLabel("Next practice")
                    NavigationLink(value: next) { NextPracticeCard(store: store, practice: next) }
                        .buttonStyle(.plain)
                }
                let later = Array(store.upcoming.filter { store.liveSession(for: $0.id) == nil }.dropFirst().prefix(5))
                if !later.isEmpty {
                    HStack {
                        SectionLabel("Coming up")
                        Spacer()
                        Button("See all") { tab = .schedule }
                            .font(.condensed(14, .bold)).tint(ROP.field)
                    }
                    .padding(.top, 6)
                    VStack(spacing: 8) {
                        ForEach(later) { p in
                            NavigationLink(value: p) { PracticeRow(store: store, practice: p) }.buttonStyle(.plain)
                        }
                    }
                }
                if store.data.loadedAt != nil, store.upcoming.isEmpty, store.liveNow.isEmpty {
                    Card {
                        EmptyState(icon: "calendar.badge.clock", title: "Nothing scheduled",
                                   message: store.data.teams.isEmpty ? "You're not on a team yet. When a head coach adds you, their team shows up here."
                                                                     : "Practices you schedule show up here.")
                    }
                }
                if let error = store.errorMessage, store.data.loadedAt == nil {
                    Card { EmptyState(icon: "wifi.exclamationmark", title: "Can't load", message: error) }
                }
            }
            .padding(16)
        }
        .background(ROP.canvas)
        .navigationTitle("Home")
        .navigationDestination(for: Practice.self) { PracticeDetailView(store: store, live: live, practice: $0) }
        .refreshable { await store.refresh() }
        .overlay { if store.data.loadedAt == nil && store.isLoading { ProgressView() } }
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        let part = hour < 12 ? "Good morning" : (hour < 17 ? "Good afternoon" : "Good evening")
        if let first = store.data.profile?.firstName, !first.isEmpty { return "\(part), \(first)" }
        return part
    }
}

struct OfflineBanner: View {
    @ObservedObject var store: AppStore
    var body: some View {
        if store.offline, let when = store.data.loadedAt {
            HStack(spacing: 8) {
                Image(systemName: "wifi.slash")
                Text("Offline. Showing what was saved \(when.formatted(.relative(presentation: .named))).")
            }
            .font(.barlow(14, .medium))
            .foregroundStyle(ROP.caution)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ROP.cautionTint, in: RoundedRectangle(cornerRadius: ROP.radiusMedium))
        }
    }
}

private struct LiveNowCard: View {
    @ObservedObject var store: AppStore
    @ObservedObject var live: LivePresenter
    let session: LiveSessionSummary
    let practice: Practice
    @State private var opening = false

    var body: some View {
        let team = store.team(practice.teamId)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle().fill(session.inSetup ? Color(hex: 0xF59E3A) : Color(hex: 0x74C69D)).frame(width: 9, height: 9)
                Text(session.inSetup ? "SETTING UP" : "LIVE NOW").font(.condensed(14, .black)).tracking(1.6)
                Spacer()
                Text(team?.name ?? "").font(.barlow(14, .medium)).opacity(0.85).lineLimit(1)
            }
            Text(PracticeFormat.title(practice)).font(.condensed(26, .black)).lineLimit(2)
            Button {
                opening = true
                Task {
                    await live.open(session: session, practice: practice, store: store)
                    opening = false
                }
            } label: {
                Text(opening ? "Opening…" : (session.inSetup ? "Continue setup"
                      : (session.controllerUserId.lowercased() == store.userId ? "Open live screen" : "Follow along")))
                    .font(.condensed(17, .bold)).tracking(0.9).textCase(.uppercase)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .foregroundStyle(Color(hex: 0x0A1D15))
                    .background(.white, in: RoundedRectangle(cornerRadius: ROP.radiusMedium))
            }
            .disabled(opening)
        }
        .foregroundStyle(.white)
        .padding(16)
        .background(ROP.buttonFill, in: RoundedRectangle(cornerRadius: ROP.radiusLarge))
    }
}

private struct NextPracticeCard: View {
    @ObservedObject var store: AppStore
    let practice: Practice

    var body: some View {
        let team = store.team(practice.teamId)
        let tz = team?.timeZone ?? .current
        Card(padding: 16) {
            HStack(spacing: 12) {
                if let team { TeamBadge(team: team, size: 44) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(team?.name ?? "Team").font(.condensed(22, .black)).foregroundStyle(ROP.ink).lineLimit(1)
                    Text(PracticeFormat.title(practice)).font(.barlow(15)).foregroundStyle(ROP.textMuted).lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(ROP.textDim)
            }
            if let date = practice.date {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(PracticeFormat.day(date, in: tz)).font(.condensed(20, .bold)).foregroundStyle(ROP.ink)
                    Text(PracticeFormat.time(date, in: tz)).font(.condensed(20, .bold)).monospacedDigit().foregroundStyle(ROP.field)
                }
                .padding(.top, 4)
            }
            if let place = practice.locationNameSnapshot, !place.isEmpty {
                Label(place, systemImage: "mappin.and.ellipse").font(.barlow(14)).foregroundStyle(ROP.textMuted)
            }
            PlanStatusChip(count: store.activityCount(practice.id), minutes: practice.scheduledDurationMinutes)
        }
    }
}

struct PlanStatusChip: View {
    let count: Int
    let minutes: Int?
    var body: some View {
        let planned = count > 0
        HStack(spacing: 6) {
            Image(systemName: planned ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
            Text(planned ? "\(count) \(count == 1 ? "activity" : "activities")" + (minutes.map { " · \(PracticeFormat.minutes($0))" } ?? "")
                         : "Not planned yet")
        }
        .font(.condensed(14, .bold))
        .foregroundStyle(planned ? ROP.field : ROP.caution)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(planned ? ROP.fieldTint : ROP.cautionTint, in: Capsule())
    }
}

struct PracticeRow: View {
    @ObservedObject var store: AppStore
    let practice: Practice
    var showPlanStatus = true

    var body: some View {
        let team = store.team(practice.teamId)
        let tz = team?.timeZone ?? .current
        HStack(spacing: 12) {
            if let team { TeamBadge(team: team) }
            VStack(alignment: .leading, spacing: 2) {
                Text(team?.name ?? "Team").font(.condensed(18, .bold)).foregroundStyle(ROP.ink).lineLimit(1)
                if let date = practice.date {
                    Text("\(PracticeFormat.day(date, in: tz)) · \(PracticeFormat.time(date, in: tz))")
                        .font(.barlow(14)).foregroundStyle(ROP.textMuted)
                } else {
                    Text("No date").font(.barlow(14)).foregroundStyle(ROP.textMuted)
                }
            }
            Spacer(minLength: 8)
            if store.liveSession(for: practice.id) != nil {
                Text("LIVE").font(.condensed(13, .black)).tracking(1.2).foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 3).background(ROP.buttonFill, in: Capsule())
            } else if practice.isCompleted {
                Image(systemName: "checkmark.circle").foregroundStyle(ROP.textDim).accessibilityLabel("Completed")
            } else if showPlanStatus && store.activityCount(practice.id) == 0 {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(ROP.caution).accessibilityLabel("Not planned yet")
            }
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(ROP.textDim)
        }
        .padding(12)
        .background(ROP.surface, in: RoundedRectangle(cornerRadius: ROP.radiusLarge))
        .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).stroke(ROP.border, lineWidth: 1))
        .contentShape(Rectangle())
    }
}
