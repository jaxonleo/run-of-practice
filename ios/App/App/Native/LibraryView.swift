import SwiftUI

// Library: my drills, searchable and filterable by sport (read-only until
// planning, phase 4).
struct LibraryView: View {
    @ObservedObject var store: AppStore
    @State private var query = ""
    @State private var sport: String?

    private var sports: [String] { Array(Set(store.data.drills.map(\.sport))).sorted() }

    private var drills: [Drill] {
        store.data.drills.filter { d in
            (sport == nil || d.sport == sport) &&
            (query.isEmpty || d.name.localizedCaseInsensitiveContains(query) || (d.description ?? "").localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                OfflineBanner(store: store)
                if sports.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            chip("All", selected: sport == nil) { sport = nil }
                            ForEach(sports, id: \.self) { s in chip(s.capitalized, selected: sport == s) { sport = s } }
                        }
                    }
                }
                if store.data.loadedAt != nil && drills.isEmpty {
                    Card { EmptyState(icon: "books.vertical", title: query.isEmpty ? "No drills yet" : "No matches") }
                }
                ForEach(drills) { d in
                    NavigationLink(value: d) {
                        HStack(alignment: .top, spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(d.name).font(.condensed(19, .bold)).foregroundStyle(ROP.ink)
                                if let desc = d.description, !desc.isEmpty {
                                    Text(desc).font(.barlow(14)).foregroundStyle(ROP.textMuted).lineLimit(2)
                                }
                            }
                            Spacer()
                            if let m = d.durationMinutes { Text("\(m) min").font(.mono(13, .medium)).foregroundStyle(ROP.field) }
                        }
                        .padding(12)
                        .background(ROP.surface, in: RoundedRectangle(cornerRadius: ROP.radiusLarge))
                        .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).stroke(ROP.border, lineWidth: 1))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
        }
        .background(ROP.canvas)
        .navigationTitle("Library")
        .searchable(text: $query, prompt: "Search drills")
        .navigationDestination(for: Drill.self) { DrillDetailView(drill: $0) }
        .refreshable { await store.refresh() }
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.condensed(15, .bold))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .foregroundStyle(selected ? .white : ROP.inkSoft)
                .background(selected ? ROP.buttonFill : ROP.surface, in: Capsule())
                .overlay(Capsule().stroke(selected ? .clear : ROP.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

struct DrillDetailView: View {
    let drill: Drill

    private var grouping: String? {
        switch drill.grouping {
        case "whole": return "Whole team"
        case "partners": return "Partners"
        case "groups": return "Groups"
        default: return nil
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(drill.name).font(.condensed(30, .black)).foregroundStyle(ROP.ink)
                HStack(spacing: 8) {
                    SectionLabel(drill.sport, color: ROP.fieldAccent)
                    if let m = drill.durationMinutes { Text("· \(m) min").font(.mono(13)).foregroundStyle(ROP.textMuted) }
                    if let grouping { Text("· \(grouping)").font(.barlow(14)).foregroundStyle(ROP.textMuted) }
                }
                if let d = drill.description, !d.isEmpty {
                    Card {
                        SectionLabel("Description")
                        Text(d).font(.barlow(16)).foregroundStyle(ROP.inkSoft)
                    }
                }
                if let cp = drill.coachingPoints, !cp.isEmpty {
                    Card {
                        SectionLabel("Coaching focus")
                        Text(cp).font(.barlow(16)).foregroundStyle(ROP.inkSoft)
                    }
                }
            }
            .padding(16)
        }
        .background(ROP.canvas)
        .navigationBarTitleDisplayMode(.inline)
    }
}
