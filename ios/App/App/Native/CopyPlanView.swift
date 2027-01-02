import SwiftUI

/// A plan about to be copied in, already fitted to this practice.
struct PlanCopy {
    var title: String
    var activities: [BuilderActivity]
    /// What early players do. Only offered when this practice has none.
    var warmup: String?
    /// How long the whole thing was made to run.
    var minutes: Int?
}

/// What's in a plan before it's copied: everything comes unless it's
/// unticked.
struct CopyPlanView: View {
    let title: String
    let adding: Bool
    let load: () async -> PlanCopy?
    let onCopy: (PlanCopy) -> Void
    let onCancel: () -> Void
    @State private var plan: PlanCopy?
    @State private var failed = false
    @State private var skipped: Set<String> = []
    private static let warmupId = "warmup"

    private var picked: [BuilderActivity] { plan?.activities.filter { !skipped.contains($0.id) } ?? [] }
    private var takesWarmup: Bool { plan?.warmup != nil && !skipped.contains(Self.warmupId) }

    private var action: String {
        if skipped.isEmpty { return "Copy all" }
        let n = picked.count
        if n == 0 { return takesWarmup ? "Copy the warmup" : "Nothing selected" }
        let drills = picked.allSatisfy { $0.type == "activity" }
        return "Copy \(n) " + (drills ? "drill\(n == 1 ? "" : "s")" : "activit\(n == 1 ? "y" : "ies")")
    }

    var body: some View {
        List {
            if let plan {
                ROPSection {
                    if let w = plan.warmup { row(Self.warmupId, nil, "Pre-Practice Warmup", w, nil) }
                    ForEach(Array(plan.activities.enumerated()), id: \.element.id) { i, a in
                        row(a.id, i + 1, a.label, detail(a), a.totalMinutes)
                    }
                } header: {
                    HStack {
                        Text("Tap anything you don\u{2019}t want.").font(.barlow(15)).foregroundStyle(ROP.textMuted)
                        Spacer()
                        Button(skipped.isEmpty ? "Select none" : "Select all") {
                            withAnimation(.snappy) { skipped = skipped.isEmpty ? Set(plan.activities.map(\.id) + [Self.warmupId]) : [] }
                        }
                        .buttonStyle(.ropSmallGhost)
                    }
                } footer: { if adding { Text("Goes after what\u{2019}s already in your plan.") } }
            } else if failed {
                EmptyState(icon: "wifi.exclamationmark", title: "Couldn\u{2019}t open that plan", message: "Check your connection and try again.")
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120).listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
        }
        .ropForm()
        .ropInlineTitle(title)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Cancel", action: onCancel) } }
        .safeAreaInset(edge: .bottom) {
            if let plan {
                VStack(spacing: 6) {
                    Text("\(picked.reduce(0) { $0 + $1.totalMinutes }) min").font(.mono(13)).foregroundStyle(ROP.textMuted).contentTransition(.numericText())
                    Button(action) {
                        onCopy(PlanCopy(title: plan.title, activities: picked, warmup: takesWarmup ? plan.warmup : nil, minutes: skipped.isEmpty ? plan.minutes : nil))
                    }
                    .buttonStyle(.ropPrimary)
                    .disabled(picked.isEmpty && !takesWarmup)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(ROP.canvas).overlay(alignment: .top) { Rectangle().fill(ROP.border).frame(height: 1) }
            }
        }
        .task {
            guard plan == nil else { return }
            plan = await load()
            failed = plan == nil
        }
    }

    private func detail(_ a: BuilderActivity) -> String? {
        if a.isBlock { return a.stations.map { $0.name.nilIfBlank ?? "Station" }.joined(separator: " · ").nilIfBlank }
        return a.description?.nilIfBlank ?? a.items.joined(separator: " · ").nilIfBlank
    }

    private func row(_ id: String, _ number: Int?, _ name: String, _ detail: String?, _ minutes: Int?) -> some View {
        let on = !skipped.contains(id)
        return Button { withAnimation(.snappy(duration: 0.15)) { if on { skipped.insert(id) } else { skipped.remove(id) } } } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 24)).foregroundStyle(on ? ROP.field : ROP.textDim)
                VStack(alignment: .leading, spacing: 2) {
                    Text((number.map { "\($0). " } ?? "") + name).font(.condensed(18, .bold)).foregroundStyle(ROP.ink).multilineTextAlignment(.leading)
                    if let detail { Text(detail).font(.barlow(14)).foregroundStyle(ROP.textMuted).lineLimit(2).multilineTextAlignment(.leading) }
                }
                Spacer(minLength: 4)
                if let minutes { Text("\(minutes) min").font(.mono(13)).foregroundStyle(ROP.field) }
            }
            .opacity(on ? 1 : 0.5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityHint(on ? "Leaves it behind" : "Brings it along")
    }
}
