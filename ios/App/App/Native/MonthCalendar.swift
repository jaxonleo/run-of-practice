import SwiftUI

/// Schedule > Month: a dot per practice in its team's color, filled when
/// planned, hollow when not, grey when cancelled. A day with practices opens
/// its list. Each practice sits on its day in its team's own time zone.
struct MonthCalendar: View {
    @ObservedObject var store: AppStore
    let teamId: String?
    var onPick: (Date) -> Void
    @State private var month = Calendar.current.dateInterval(of: .month, for: Date())?.start ?? Date()

    private var cal: Calendar { .current }

    /// Whole weeks covering the month, starting on the phone's first weekday.
    private var days: [Date] {
        let lead = (cal.component(.weekday, from: month) - cal.firstWeekday + 7) % 7
        let count = cal.range(of: .day, in: .month, for: month)?.count ?? 30
        let cells = Int((Double(lead + count) / 7).rounded(.up)) * 7
        return (0..<cells).compactMap { cal.date(byAdding: .day, value: $0 - lead, to: month) }
    }
    private var weekdays: [String] {
        let s = cal.veryShortStandaloneWeekdaySymbols
        return (0..<7).map { s[($0 + cal.firstWeekday - 1) % 7] }
    }

    var body: some View {
        let byDay = store.practicesByDay(teamId: teamId)
        VStack(spacing: 10) {
            HStack {
                arrow("chevron.left", "Previous month", -1)
                Spacer()
                Text(month.formatted(.dateTime.month(.wide).year())).font(.condensed(20, .black)).foregroundStyle(ROP.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                arrow("chevron.right", "Next month", 1)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
                ForEach(0..<7, id: \.self) { i in
                    Text(weekdays[i]).font(.condensed(12, .bold)).foregroundStyle(ROP.textDim).accessibilityHidden(true)
                }
                ForEach(days, id: \.self) { d in cell(d, byDay[AppStore.dayKey(d, cal)] ?? []) }
            }
        }
    }

    private func arrow(_ icon: String, _ label: String, _ step: Int) -> some View {
        Button { month = cal.date(byAdding: .month, value: step, to: month) ?? month } label: {
            Image(systemName: icon).font(.system(size: 16, weight: .semibold)).foregroundStyle(ROP.field).frame(width: 44, height: 44)
        }
        .accessibilityLabel(label)
    }

    @ViewBuilder private func cell(_ day: Date, _ ps: [Practice]) -> some View {
        let label = "\(day.formatted(.dateTime.weekday(.wide).month().day())), \(ps.count) \(ps.count == 1 ? "practice" : "practices")"
        if ps.isEmpty {
            square(day, ps).accessibilityElement(children: .ignore).accessibilityLabel(label)
        } else {
            Button { onPick(day) } label: { square(day, ps) }.buttonStyle(.plain).accessibilityLabel(label)
        }
    }

    private func square(_ day: Date, _ ps: [Practice]) -> some View {
        VStack(spacing: 4) {
                Text("\(cal.component(.day, from: day))").font(.barlow(14, .semibold)).foregroundStyle(ROP.ink)
                HStack(spacing: 2) { ForEach(ps.prefix(4)) { PracticeDot(store: store, practice: $0) } }.frame(height: 7)
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(cal.isDateInToday(day) ? ROP.fieldTint : ROP.surface, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(ROP.border, lineWidth: 1))
            .opacity(cal.isDate(day, equalTo: month, toGranularity: .month) ? 1 : 0.35)
            .contentShape(Rectangle())
    }
}

struct PracticeDot: View {
    @ObservedObject var store: AppStore
    let practice: Practice

    var body: some View {
        let color = Color(hexString: store.team(practice.teamId)?.colorPrimary) ?? ROP.field
        let cancelled = practice.status == "cancelled"
        // Plans are only counted from this week on; an older practice reads as planned.
        let old = practice.date.map { $0 < Calendar.current.startOfDay(for: Date()) } ?? false
        let planned = old || store.activityCount(practice.id) > 0
        Circle()
            .fill(planned && !cancelled ? color : .clear)
            .overlay(Circle().stroke(cancelled ? ROP.textDim : color, lineWidth: 1.3))
            .frame(width: 6, height: 6)
            .opacity(cancelled ? 0.5 : 1)
    }
}

extension AppStore {
    static func dayKey(_ date: Date, _ cal: Calendar) -> String {
        let c = cal.dateComponents([.year, .month, .day], from: date)
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }

    /// Practices by calendar day (dayKey), each in its team's time zone, by time.
    func practicesByDay(teamId: String?) -> [String: [Practice]] {
        var out: [String: [Practice]] = [:]
        var zones: [String: Calendar] = [:]
        for p in data.practices where teamId == nil || p.teamId == teamId {
            guard let d = p.date else { continue }
            let c = zones[p.teamId] ?? {
                var c = Calendar.current
                c.timeZone = team(p.teamId)?.timeZone ?? .current
                zones[p.teamId] = c
                return c
            }()
            out[Self.dayKey(d, c), default: []].append(p)
        }
        return out.mapValues { $0.sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) } }
    }
}
