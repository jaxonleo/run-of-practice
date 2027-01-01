import SwiftUI

// The website's screen furniture in SwiftUI: tab bar, screen header, tab
// strip, segmented track, search field and form styling. Screens use these
// instead of the stock iOS versions so the app reads as Run of Practice.

// MARK: - Tab bar

/// The website's .tabbar: flat, line icons, small upper-case labels, and a
/// green underline on the active tab.
struct ROPTabBar: View {
    @Binding var tab: AppTab
    /// Tapping the active tab again goes back to its first screen.
    var onReselect: (AppTab) -> Void

    var body: some View {
        HStack(spacing: 0) {
            item(.home, "Home", "house")
            item(.schedule, "Schedule", "calendar")
            item(.teams, "Teams", "person.2")
            item(.library, "Library", "checkmark.square")
        }
        .frame(height: 56)
        .background(ROP.surface.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(ROP.border).frame(height: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tab bar")
    }

    private func item(_ t: AppTab, _ label: String, _ icon: String) -> some View {
        let on = tab == t
        return Button { if on { onReselect(t) } else { tab = t } } label: {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 20, weight: .regular)).frame(height: 24).accessibilityHidden(true)
                // Fixed size, like the system tab bar: the label has nowhere to grow.
                Text(label.uppercased()).font(.custom("BarlowCondensed-Bold", fixedSize: 11)).tracking(0.9)
            }
            .symbolVariant(.none)
            .foregroundStyle(on ? ROP.field : ROP.textMuted)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) {
                if on { RoundedRectangle(cornerRadius: 1).fill(ROP.field).frame(height: 3).padding(.horizontal, 10) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
        // The checkmark symbol otherwise reads as selected.
        .accessibilityRemoveTraits(on ? [] : .isSelected)
        .accessibilityShowsLargeContentViewer { Label(label, systemImage: icon) }
    }
}

// MARK: - Screen header

/// A tab's own title row: heavy condensed title, labelled action on the right.
struct ScreenHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(title)
                .font(.condensed(30, .black, relativeTo: .largeTitle))
                .foregroundStyle(ROP.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            trailing
        }
        .frame(minHeight: 44)
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 10)
        .clearOfWindowButtons()
    }
}

extension View {
    /// Pins a header (and anything under it) above a tab's scrolling content,
    /// in place of the system navigation bar.
    func screenHeader<H: View>(@ViewBuilder _ header: () -> H) -> some View {
        let h = header()
        return safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) { h }
                .frame(maxWidth: .infinity)
                .background(ROP.canvas.ignoresSafeArea(edges: .top))
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// The round header buttons on Home (Help, Settings).
struct HeaderCircle: View {
    let systemImage: String
    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(ROP.field)
            .frame(width: 42, height: 42)
            .background(ROP.surfaceSoft, in: Circle())
            .overlay(Circle().stroke(ROP.border, lineWidth: 1.5))
            .contentShape(Circle())
    }
}

// MARK: - Tabs within a screen

/// The website's workspace tabs: words with a green underline.
struct ROPTabStrip<T: Hashable>: View {
    let items: [(value: T, label: String)]
    @Binding var selection: T
    var uppercase = false

    var body: some View {
        ScrollViewReader { proxy in
            strip
                // A tab picked half off the edge slides fully into view.
                .onChange(of: selection) { _, now in withAnimation { proxy.scrollTo(now, anchor: .center) } }
                .onAppear { proxy.scrollTo(selection, anchor: .center) }
        }
    }

    private var strip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(items, id: \.value) { item in
                    let on = item.value == selection
                    Button { selection = item.value } label: {
                        Text(uppercase ? item.label.uppercased() : item.label)
                            .font(.condensed(16, .bold)).tracking(uppercase ? 0.7 : 0.3)
                            .foregroundStyle(on ? ROP.field : ROP.textMuted)
                            .padding(.horizontal, 8).frame(minHeight: 44)
                            .overlay(alignment: .bottom) { Rectangle().fill(on ? ROP.field : .clear).frame(height: 3) }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? [.isSelected] : [])
                    .id(item.value)
                }
            }
            .padding(.horizontal, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The website's .segtrack: a soft track with a raised white segment.
struct ROPSegmented<T: Hashable>: View {
    let items: [(value: T, label: String)]
    @Binding var selection: T

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.value) { item in
                let on = item.value == selection
                Button { selection = item.value } label: {
                    Text(item.label.uppercased())
                        .font(.condensed(15, .bold)).tracking(0.5)
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .foregroundStyle(on ? ROP.ink : ROP.textMuted)
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background(on ? ROP.surface : .clear, in: RoundedRectangle(cornerRadius: ROP.radiusLarge - 2))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? [.isSelected] : [])
            }
        }
        .padding(3)
        .background(ROP.surfaceSoft, in: RoundedRectangle(cornerRadius: ROP.radiusLarge))
    }
}

/// The website's search box: a bordered field, not the system search pill.
struct ROPSearchField: View {
    let prompt: String
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            TextField(prompt, text: $text)
                .font(.barlow(16))
                .focused($focused)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(ROP.textDim) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 13).frame(minHeight: 44)
        .background(ROP.surface, in: RoundedRectangle(cornerRadius: ROP.radiusMedium))
        .overlay(RoundedRectangle(cornerRadius: ROP.radiusMedium).stroke(focused ? ROP.field : ROP.border, lineWidth: 1.5))
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
    }
}

// MARK: - Forms

/// A form or list section: the website's small upper-case label, then each
/// row as its own bordered card.
struct ROPSection<Header: View, Content: View, Footer: View>: View {
    private let content: Content
    private let header: Header
    private let footer: Footer

    init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header, @ViewBuilder footer: () -> Footer) {
        self.content = content(); self.header = header(); self.footer = footer()
    }

    var body: some View {
        Section {
            content.ropRow()
        } header: {
            header.textCase(nil)
        } footer: {
            footer.font(.barlow(13)).foregroundStyle(ROP.textMuted)
        }
    }
}

extension ROPSection where Header == EmptyView, Footer == EmptyView {
    init(@ViewBuilder content: () -> Content) { self.init(content: content, header: { EmptyView() }, footer: { EmptyView() }) }
}
extension ROPSection where Header == SectionLabel, Footer == EmptyView {
    init(_ title: String, @ViewBuilder content: () -> Content) { self.init(content: content, header: { SectionLabel(title) }, footer: { EmptyView() }) }
}
extension ROPSection where Header == EmptyView {
    init(@ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) { self.init(content: content, header: { EmptyView() }, footer: footer) }
}
extension ROPSection where Footer == EmptyView {
    init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header) { self.init(content: content, header: header, footer: { EmptyView() }) }
}

private struct ROPRowBackground: View {
    /// How far the card stops short of the right edge.
    var trailing: CGFloat = 16
    var body: some View {
        RoundedRectangle(cornerRadius: ROP.radiusLarge)
            .fill(ROP.surface)
            .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).strokeBorder(ROP.border, lineWidth: 1))
            .padding(.leading, 16).padding(.trailing, trailing).padding(.vertical, 4)
    }
}

extension View {
    /// One list row drawn as a card.
    /// handle: the row has a drag handle, which iOS draws nearer the edge.
    func ropRow(handle: Bool = false) -> some View {
        listRowBackground(ROPRowBackground(trailing: handle ? 6 : 16))
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 12, leading: 30, bottom: 12, trailing: 30))
    }

    /// A Form or List on the app's canvas, for sections built with ROPSection.
    func ropForm() -> some View {
        listStyle(.grouped)
            .scrollContentBackground(.hidden)
            .background(ROP.canvas)
            .font(.barlow(16, .medium))
            .tint(ROP.field)
            .listSectionSpacing(6)
            .environment(\.defaultMinListRowHeight, 58)
    }
}

// MARK: - Status bar

/// White status bar text over a team's color. SwiftUI only passes the bar's
/// color scheme on some of the time, so screens ask for it here.
final class RootHostingController: UIHostingController<RootView> {
    private static weak var current: RootHostingController?
    private static var lightRequests = 0

    static func requestLight(_ on: Bool) {
        lightRequests = max(0, lightRequests + (on ? 1 : -1))
        current?.setNeedsStatusBarAppearanceUpdate()
    }

    override func viewDidLoad() { super.viewDidLoad(); Self.current = self }
    override var childForStatusBarStyle: UIViewController? { Self.lightRequests > 0 ? nil : super.childForStatusBarStyle }
    override var preferredStatusBarStyle: UIStatusBarStyle { Self.lightRequests > 0 ? .lightContent : super.preferredStatusBarStyle }
}

extension View {
    func lightStatusBar() -> some View {
        onAppear { RootHostingController.requestLight(true) }
            .onDisappear { RootHostingController.requestLight(false) }
    }
}

extension View {
    /// An inline title in the app's own type. The system drops the custom font
    /// on screens opened from a team's colored bar.
    func ropInlineTitle(_ title: String) -> some View {
        navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(title).font(.condensed(20, .bold)).foregroundStyle(ROP.ink).lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                }
            }
    }
}
