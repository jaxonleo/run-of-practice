import SwiftUI

// iPad layout. The same screens as iPhone, arranged for the room there is: a
// sidebar instead of the bottom bar, a list beside what's open, a two-column
// Home, and the Builder's plan beside its editor. In a narrow window (Split
// View, Slide Over) everything falls back to the iPhone arrangement.
enum Pad {
    static let isPad = UIDevice.current.userInterfaceIdiom == .pad
    /// For copy that names the device in the coach's hands.
    static let deviceName = isPad ? "iPad" : "iPhone"
    /// Window widths where the sidebar appears, and where it has labels.
    static let railWidth: CGFloat = 760
    static let sidebarWidth: CGFloat = 1000
}

enum SidebarStyle { case hidden, rail, full
    init(width: CGFloat) {
        self = !Pad.isPad || width < Pad.railWidth ? .hidden : (width < Pad.sidebarWidth ? .rail : .full)
    }
}

/// The iPad's navigation: the four tabs, anything live, and Settings.
struct ROPSidebar: View {
    @ObservedObject var store: AppStore
    @ObservedObject var live: LivePresenter
    @Binding var tab: AppTab
    let style: SidebarStyle
    var onReselect: (AppTab) -> Void
    var onSettings: () -> Void

    static let color = Color(hex: 0x0A1D15)
    private var full: Bool { style == .full }

    var body: some View {
        VStack(alignment: full ? .leading : .center, spacing: 6) {
            Group {
                if full {
                    VStack(alignment: .leading, spacing: -4) {
                        Text("RUN OF").foregroundStyle(.white.opacity(0.7))
                        Text("PRACTICE").foregroundStyle(.white)
                    }
                    .font(.custom("BarlowCondensed-Black", fixedSize: 27))
                } else {
                    Text("ROP").font(.custom("BarlowCondensed-Black", fixedSize: 23)).foregroundStyle(.white)
                }
            }
            .accessibilityElement(children: .ignore).accessibilityLabel("Run of Practice")
            .padding(.horizontal, full ? 12 : 0).padding(.top, 18).padding(.bottom, 20)
            item(.home, "Home", "house", "1")
            item(.schedule, "Schedule", "calendar", "2")
            item(.teams, "Teams", "person.2", "3")
            item(.library, "Library", "books.vertical", "4")
            Spacer(minLength: 12)
            ForEach(store.liveNow, id: \.session.id) { liveRow($0.session, $0.practice) }
            row("Settings", "gearshape", on: false, action: onSettings).keyboardShortcut(",", modifiers: .command)
        }
        .padding(.horizontal, full ? 12 : 8).padding(.bottom, 14)
        .frame(width: full ? 212 : 84)
        .frame(maxHeight: .infinity)
        .clearOfWindowButtons(.top)
        .background(Self.color.ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sidebar")
    }

    private func item(_ t: AppTab, _ label: String, _ icon: String, _ key: KeyEquivalent) -> some View {
        row(label, icon, on: tab == t) { if tab == t { onReselect(t) } else { tab = t } }
            .keyboardShortcut(key, modifiers: .command)
    }

    private func row(_ label: String, _ icon: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if full {
                    HStack(spacing: 12) {
                        Image(systemName: icon).font(.system(size: 18, weight: .medium)).frame(width: 26)
                        Text(label).font(.custom("BarlowCondensed-Bold", fixedSize: 19)).tracking(0.3)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12).frame(height: 48)
                } else {
                    VStack(spacing: 4) {
                        Image(systemName: icon).font(.system(size: 20, weight: .medium)).frame(height: 24)
                        Text(label).font(.custom("BarlowCondensed-Bold", fixedSize: 13))
                    }
                    .frame(maxWidth: .infinity).frame(height: 60)
                }
            }
            .foregroundStyle(on ? .white : .white.opacity(0.72))
            .background(on ? ROP.buttonFill : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(RoundedRectangle(cornerRadius: 10))
            .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityShowsLargeContentViewer { Label(label, systemImage: icon) }
    }

    /// A running practice is one tap away from any screen.
    private func liveRow(_ session: LiveSessionSummary, _ practice: Practice) -> some View {
        let name = store.team(practice.teamId)?.name ?? "Practice"
        return Button { Task { await live.open(session: session, practice: practice, store: store) } } label: {
            VStack(alignment: full ? .leading : .center, spacing: 3) {
                HStack(spacing: 6) {
                    Circle().fill(Color(hex: 0x52B788)).frame(width: 8, height: 8)
                    Text(session.inSetup ? "SETUP" : "LIVE").font(.custom("BarlowCondensed-Bold", fixedSize: 13)).tracking(1.2)
                        .foregroundStyle(Color(hex: 0x74C69D))
                }
                if full { Text(name).font(.custom("BarlowCondensed-Bold", fixedSize: 17)).foregroundStyle(.white).lineLimit(2) }
            }
            .padding(full ? 12 : 8)
            .frame(maxWidth: .infinity, alignment: full ? .leading : .center)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(hex: 0x52B788).opacity(0.5)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel("Open live practice, \(name)")
        .padding(.bottom, 6)
    }
}

/// A tab's navigation. On iPad the list stays put on the left and whatever is
/// picked opens beside it; on iPhone it's a plain stack.
struct TabStack<Content: View, Start: View>: View {
    var split = false
    @ViewBuilder var content: Content
    /// What the right side shows before anything is picked.
    @ViewBuilder var start: Start
    @State private var open = OpenItem()

    var body: some View {
        if split && Pad.isPad {
            NavigationSplitView(columnVisibility: .constant(.doubleColumn)) {
                content
                    .background(SideBySide())
                    .toolbar(removing: .sidebarToggle)
                    .navigationSplitViewColumnWidth(min: 320, ideal: 372, max: 420)
            } detail: {
                NavigationStack {
                    start
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(ROP.canvas)
                }
                .overlay(alignment: .leading) { Rectangle().fill(ROP.border).frame(width: 1).ignoresSafeArea() }
            }
            .navigationSplitViewStyle(.balanced)
            .environment(open)
        } else {
            NavigationStack { content }
        }
    }
}

/// Left alone, iPadOS lays the list over a dimmed detail in portrait. This
/// keeps the two beside each other whenever the window isn't phone-narrow.
private struct SideBySide: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Host { Host() }
    func updateUIViewController(_ host: Host, context: Context) { host.tile() }

    final class Host: UIViewController {
        private var triedWidth: CGFloat = 0

        override func didMove(toParent parent: UIViewController?) { super.didMove(toParent: parent); tile() }
        override func viewIsAppearing(_ animated: Bool) { super.viewIsAppearing(animated); tile() }
        override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); tile() }

        func tile() {
            guard let split = splitViewController else { return }
            apply(split)
            // The first request is dropped if it lands during layout, so ask
            // once more after it, once per window width.
            DispatchQueue.main.async { [weak self, weak split] in
                guard let self, let split, !split.isCollapsed, split.splitBehavior != .tile,
                      split.view.bounds.width != self.triedWidth else { return }
                self.triedWidth = split.view.bounds.width
                self.apply(split)
            }
        }

        private func apply(_ split: UISplitViewController) {
            if #available(iOS 26.0, *) { split.minimumSecondaryColumnWidth = 320 }
            split.preferredSplitBehavior = .tile
            split.preferredDisplayMode = .oneBesideSecondary
        }
    }
}

extension View {
    /// In a resized iPad window the system's window buttons sit in the top
    /// left corner. Moves a header clear of them; does nothing full screen.
    @ViewBuilder func clearOfWindowButtons(_ edges: Edge.Set = .leading) -> some View {
        if #available(iOS 26.0, *), Pad.isPad { containerCornerOffset(edges, sizeToFit: true) } else { self }
    }

    /// Keeps a detail screen's lines a comfortable length on a wide window.
    func readableWidth(_ max: CGFloat = 780) -> some View {
        frame(maxWidth: Pad.isPad ? max : .infinity).frame(maxWidth: .infinity)
    }
}

extension View {
    /// A question asked by a whole screen rather than one button. iPad would
    /// hang the phone's action sheet off the screen's edge, so there it's a
    /// centered alert.
    /// Pass ownCancel when the actions already include a way out.
    @ViewBuilder func ropConfirm<A: View, M: View>(_ title: String, isPresented: Binding<Bool>, ownCancel: Bool = false,
                                                   @ViewBuilder actions: @escaping () -> A, @ViewBuilder message: @escaping () -> M) -> some View {
        if Pad.isPad {
            alert(title, isPresented: isPresented) {
                actions()
                if !ownCancel { Button("Cancel", role: .cancel) {} }
            } message: { message() }
        } else {
            confirmationDialog(title, isPresented: isPresented, titleVisibility: .visible, actions: actions, message: message)
        }
    }

    func ropConfirm<A: View>(_ title: String, isPresented: Binding<Bool>, @ViewBuilder actions: @escaping () -> A) -> some View {
        ropConfirm(title, isPresented: isPresented, actions: actions) { EmptyView() }
    }

    @ViewBuilder func ropConfirm<T, A: View, M: View>(_ title: String, isPresented: Binding<Bool>, presenting: T?,
                                                      @ViewBuilder actions: @escaping (T) -> A, @ViewBuilder message: @escaping (T) -> M) -> some View {
        if Pad.isPad {
            alert(title, isPresented: isPresented, presenting: presenting) {
                actions($0)
                Button("Cancel", role: .cancel) {}
            } message: { message($0) }
        } else {
            confirmationDialog(title, isPresented: isPresented, titleVisibility: .visible, presenting: presenting, actions: actions, message: message)
        }
    }

    func ropConfirm<T, A: View>(_ title: String, isPresented: Binding<Bool>, presenting: T?, @ViewBuilder actions: @escaping (T) -> A) -> some View {
        ropConfirm(title, isPresented: isPresented, presenting: presenting, actions: actions) { _ in EmptyView() }
    }
}

/// Which row of a side-by-side list is open on the right.
/// Kept per kind, so a practice opened inside a team leaves the team marked.
@Observable final class OpenItem {
    enum Kind { case practice, team, drill, template, benchmark }
    var ids: [Kind: String] = [:]
}

private struct OpenDetail: ViewModifier {
    let kind: OpenItem.Kind
    let id: String
    @Environment(OpenItem.self) private var open: OpenItem?
    func body(content: Content) -> some View {
        content.onAppear { open?.ids[kind] = id }
    }
}

private struct OpenRow: ViewModifier {
    let kind: OpenItem.Kind
    let id: String
    @Environment(OpenItem.self) private var open: OpenItem?
    func body(content: Content) -> some View {
        let on = open?.ids[kind] == id
        content
            .overlay { if on { RoundedRectangle(cornerRadius: ROP.radiusLarge).strokeBorder(ROP.field, lineWidth: 2) } }
            .accessibilityAddTraits(on ? .isSelected : [])
    }
}

extension View {
    /// Marks this screen as the one its list row (openRow) points at.
    func openDetail(_ kind: OpenItem.Kind, _ id: String) -> some View { modifier(OpenDetail(kind: kind, id: id)) }
    func openRow(_ kind: OpenItem.Kind, _ id: String) -> some View { modifier(OpenRow(kind: kind, id: id)) }

    /// On iPad a team opens in a column of its own, out of reach of the
    /// destinations its list declares.
    @ViewBuilder func practiceDestination(store: AppStore, live: LivePresenter) -> some View {
        if Pad.isPad {
            navigationDestination(for: Practice.self) { PracticeDetailView(store: store, live: live, practice: $0) }
        } else { self }
    }
}
