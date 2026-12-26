import SwiftUI

// Set up a schedule: the website's SeriesWizard. Pick a team, days of the
// week, start time, length, date range and an optional location, review the
// dates (untick any you want to skip; clashes with another team's practice at
// the same time are flagged), then create_practice_series makes them all.
// Also here: cancelling a practice ("this one" or "this and future" in a
// series) and restoring a cancelled one, like PracticeDetail.jsx.

private struct SeriesLocation: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
}

extension AppStore {
    /// cancelPractice: "future" cancels this and later non-completed practices in the series.
    func cancelPractice(_ practice: Practice, future: Bool) async throws {
        let api = try await api()
        if future, let series = practice.seriesId, let date = practice.date {
            // UTC with "Z": a "+00:00" offset would arrive as a space in the query string.
            let at = ISO8601DateFormatter().string(from: date)
            try await api.patch("practices", filter: [
                "series_id": "eq.\(series)", "scheduled_at": "gte.\(at)", "status": "neq.completed",
            ], values: ["status": "cancelled"])
        } else {
            try await api.patch("practices", filter: ["id": "eq.\(practice.id)"], values: ["status": "cancelled"])
        }
        await refresh()
    }

    func restorePractice(_ practice: Practice) async throws {
        try await api().patch("practices", filter: ["id": "eq.\(practice.id)"], values: ["status": "scheduled"])
        await refresh()
    }
}

struct SeriesWizard: View {
    @ObservedObject var store: AppStore
    var presetTeamId: String?
    @Environment(\.dismiss) private var dismiss
    @State private var teamId = ""
    @State private var days: Set<Int> = []
    @State private var startTime = Calendar.current.date(bySettingHour: 18, minute: 0, second: 0, of: .now)!
    @State private var duration = 60
    @State private var rangeStart = Calendar.current.startOfDay(for: .now)
    @State private var rangeEnd = Calendar.current.date(byAdding: .day, value: 56, to: Calendar.current.startOfDay(for: .now))!
    @State private var locations: [SeriesLocation] = []
    @State private var locationId: String?
    @State private var addingLocation = false
    @State private var newLocation = ""
    @State private var reviewing = false
    @State private var deselected: Set<String> = []
    @State private var saving = false
    @State private var error: String?
    @State private var created: Int?

    private static let dow = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    private var myTeams: [Team] { store.data.teams.filter { store.canPlan(teamId: $0.id) } }
    private var valid: Bool { !teamId.isEmpty && !days.isEmpty && rangeEnd >= rangeStart }

    var body: some View {
        NavigationStack {
            Group {
                if let created { done(created) } else if reviewing { review } else { details }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .tint(ROP.field)
        .interactiveDismissDisabled(saving)
        .task {
            if teamId.isEmpty { teamId = presetTeamId.flatMap { id in myTeams.first { $0.id == id }?.id } ?? myTeams.first?.id ?? "" }
            if let api = try? await store.api() {
                locations = (try? await api.select("locations", ["select": "id,name", "archived_at": "is.null", "order": "name"])) ?? []
            }
        }
    }

    // MARK: Details

    private var details: some View {
        List {
            ROPSection {
                Picker("Team", selection: $teamId) {
                    ForEach(myTeams) { Text($0.name).tag($0.id) }
                }
            }
            ROPSection("Days") {
                HStack(spacing: 4) {
                    ForEach(0..<7, id: \.self) { i in
                        let on = days.contains(i)
                        Button { if on { days.remove(i) } else { days.insert(i) } } label: {
                            Text(Self.dow[i]).font(.barlow(13, .bold))
                                .frame(maxWidth: .infinity, minHeight: 36)
                                .foregroundStyle(on ? .white : ROP.ink)
                                .background(on ? ROP.buttonFill : ROP.surface, in: RoundedRectangle(cornerRadius: ROP.radiusMedium))
                                .overlay(RoundedRectangle(cornerRadius: ROP.radiusMedium).stroke(on ? .clear : ROP.border, lineWidth: 1.5))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
            ROPSection {
                DatePicker("Start time", selection: $startTime, displayedComponents: .hourAndMinute)
                Stepper("Length: \(duration) min", value: $duration, in: 15...300, step: 15)
                DatePicker("Start date", selection: $rangeStart, displayedComponents: .date)
                DatePicker("End date", selection: $rangeEnd, in: rangeStart..., displayedComponents: .date)
            }
            ROPSection("Location (optional)") {
                Picker("Location", selection: $locationId) {
                    Text("None").tag(String?.none)
                    ForEach(locations) { Text($0.name).tag(Optional($0.id)) }
                }
                if addingLocation {
                    HStack {
                        TextField("New location name", text: $newLocation)
                        Button("Add") { addLocation() }.disabled(newLocation.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                } else {
                    Button("Add a location") { addingLocation = true }
                }
            }
            if let error { ROPSection { Text(error).foregroundStyle(ROP.danger) } }
        }
        .ropForm()
        .navigationTitle("Set up a schedule")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("Next") { deselected = []; reviewing = true }.disabled(!valid) }
        }
    }

    // MARK: Review

    private var occurrences: [Date] {
        var out: [Date] = []
        let cal = Calendar.current
        var d = cal.startOfDay(for: rangeStart)
        let end = cal.startOfDay(for: rangeEnd)
        while d <= end {
            if days.contains(cal.component(.weekday, from: d) - 1) { out.append(d) }
            d = cal.date(byAdding: .day, value: 1, to: d)!
        }
        return out
    }

    private func ymd(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    private var timeString: String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: startTime)
        return String(format: "%02d:%02d", c.hour!, c.minute!)
    }

    /// Another of my teams already has a practice at this day and time.
    private func conflicts(_ day: Date) -> Bool {
        store.data.practices.contains { p in
            guard p.teamId != teamId, p.status != "cancelled", let date = p.date else { return false }
            let tz = store.team(p.teamId)?.timeZone ?? .current
            var cal = Calendar.current; cal.timeZone = tz
            let c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!) == ymd(day)
                && String(format: "%02d:%02d", c.hour!, c.minute!) == timeString
        }
    }

    private var review: some View {
        let all = occurrences
        let count = all.filter { !deselected.contains(ymd($0)) }.count
        return List {
            ROPSection {
                Text("This will create \(count) practice\(count == 1 ? "" : "s").").foregroundStyle(ROP.inkSoft)
                if count > 60 {
                    Text("That's a lot. Youth seasons typically run 20-60 practices. Double-check your date range.").foregroundStyle(ROP.caution)
                }
                if saving {
                    Text("Creating \(count) practices. This can take a few seconds for a full season.").font(.footnote).foregroundStyle(ROP.textDim)
                }
                if let error { Text(error).foregroundStyle(ROP.danger) }
            }
            ROPSection {
                ForEach(all, id: \.self) { d in
                    let key = ymd(d), off = deselected.contains(key)
                    Button { if off { deselected.remove(key) } else { deselected.insert(key) } } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(d.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())).foregroundStyle(ROP.ink)
                                if conflicts(d) && !off {
                                    Text("Conflicts with another practice at this time").font(.footnote).foregroundStyle(ROP.caution)
                                }
                            }
                            Spacer()
                            Image(systemName: off ? "circle" : "checkmark.circle.fill").font(.title3).foregroundStyle(off ? ROP.textDim : ROP.field)
                        }
                        .opacity(off ? 0.5 : 1)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .ropForm()
        .navigationTitle("Review")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Back") { reviewing = false }.disabled(saving) }
            ToolbarItem(placement: .confirmationAction) {
                Button(saving ? "Creating…" : "Create") { create() }.disabled(saving || count == 0)
            }
        }
    }

    private func done(_ count: Int) -> some View {
        VStack(spacing: 16) {
            EmptyState(icon: "calendar.badge.checkmark", title: "Schedule created",
                       message: "Added \(count) practice\(count == 1 ? "" : "s") for \(store.team(teamId)?.name ?? "the team").")
            Button("Done") { dismiss() }.buttonStyle(.ropPrimary).padding(.horizontal, 24)
            Spacer()
        }
        .padding(.top, 40)
    }

    // MARK: Actions

    private func addLocation() {
        let name = newLocation.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        Task {
            do {
                let api = try await store.api()
                var row: [String: Any] = ["name": name]
                if let org = store.team(teamId)?.organizationId { row["organization_id"] = org } else { row["owner_user_id"] = store.userId }
                let made: [SeriesLocation] = try await api.insert("locations", [row], select: "id,name")
                if let loc = made.first {
                    locations.append(loc)
                    locations.sort { $0.name < $1.name }
                    locationId = loc.id
                }
                newLocation = ""; addingLocation = false
            } catch { self.error = "Couldn't add the location. \(error.localizedDescription)" }
        }
    }

    private func create() {
        saving = true; error = nil
        struct Result: Decodable { let seriesId: String?; let count: Int? }
        let skip = occurrences.map(ymd).filter { deselected.contains($0) }
        Task {
            do {
                let api = try await store.api()
                let r: Result = try await api.rpc("create_practice_series", [
                    "p_team_id": teamId, "p_days_of_week": Array(days).sorted(), "p_start_time": timeString,
                    "p_duration_minutes": duration, "p_range_start": ymd(rangeStart), "p_range_end": ymd(rangeEnd),
                    "p_location_id": locationId ?? NSNull(), "p_sublocation_id": NSNull(), "p_deselected_dates": skip,
                ])
                await store.refresh()
                created = r.count ?? 0
            } catch {
                self.error = error.localizedDescription.isEmpty ? "Something went wrong." : error.localizedDescription
            }
            saving = false
        }
    }
}
