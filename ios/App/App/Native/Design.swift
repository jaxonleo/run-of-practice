import SwiftUI
import UIKit

// ROP Design System v1 in SwiftUI: the same semantic tokens as the website's
// :root block (App.jsx), plus dark-mode values the website doesn't have yet.
// Type: Barlow (body), Barlow Condensed (titles, labels, buttons), DM Mono
// (clocks and numbers), bundled in Native/Fonts (SIL OFL).
enum ROP {
    static let canvas = dynamic(light: 0xF7F8F6, dark: 0x0A1D15)
    static let surface = dynamic(light: 0xFFFFFF, dark: 0x11281E)
    static let surfaceSoft = dynamic(light: 0xF0F2EE, dark: 0x173327)
    static let surfacePressed = dynamic(light: 0xE6E9E2, dark: 0x1E3D30)
    static let border = dynamic(light: 0xD8DDD3, dark: 0x274536)
    static let field = dynamic(light: 0x2D6A4F, dark: 0x52B788)
    static let fieldAccent = dynamic(light: 0x40916C, dark: 0x74C69D)
    static let fieldTint = dynamic(light: 0xEAF4EF, dark: 0x16392A)
    static let fieldTintBorder = dynamic(light: 0xB7D5C8, dark: 0x2D6A4F)
    static let ink = dynamic(light: 0x111714, dark: 0xEEF3F0)
    static let inkSoft = dynamic(light: 0x2C3830, dark: 0xCBD6CF)
    static let danger = dynamic(light: 0xC0392B, dark: 0xE5675A)
    static let dangerTint = dynamic(light: 0xFDF0EF, dark: 0x3A1C18)
    static let caution = dynamic(light: 0xB45309, dark: 0xF59E3A)
    static let cautionTint = dynamic(light: 0xFFFBEB, dark: 0x3A2A12)
    static let textMuted = dynamic(light: 0x5A6B62, dark: 0xA3B3AA)
    static let textDim = dynamic(light: 0x8A9E94, dark: 0x7D9187)
    /// The Run of Practice panel (the website's --field-strong).
    static let fieldStrong = dynamic(light: 0x2D6A4F, dark: 0x1B4332)
    /// Solid brand green for buttons in both modes (white text on it).
    static let buttonFill = Color(hex: 0x2D6A4F)

    static let radiusLarge: CGFloat = 12
    static let radiusMedium: CGFloat = 8

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
}

extension Color {
    init(hex: UInt32) { self.init(uiColor: UIColor(hex: hex)) }

    /// Team colors are stored as "#RRGGBB".
    init?(hexString: String?) {
        guard var s = hexString?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(hex: v)
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

extension Font {
    /// Body text. Scales with Dynamic Type.
    static func barlow(_ size: CGFloat, _ weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        let name: String
        switch weight {
        case .semibold, .bold, .heavy, .black: name = "Barlow-SemiBold"
        case .medium: name = "Barlow-Medium"
        default: name = "Barlow-Regular"
        }
        return .custom(name, size: size, relativeTo: style)
    }

    /// Titles, labels and buttons.
    static func condensed(_ size: CGFloat, _ weight: Font.Weight = .bold, relativeTo style: Font.TextStyle = .headline) -> Font {
        let name: String
        switch weight {
        case .black, .heavy: name = "BarlowCondensed-Black"
        case .semibold, .medium, .regular: name = "BarlowCondensed-SemiBold"
        default: name = "BarlowCondensed-Bold"
        }
        return .custom(name, size: size, relativeTo: style)
    }

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom(weight == .regular ? "DMMono-Regular" : "DMMono-Medium", size: size, relativeTo: style)
    }
}

// MARK: - Building blocks

/// The website's .clbl: small, tracked, upper-case section label.
struct SectionLabel: View {
    let text: String
    var color: Color = ROP.textDim
    init(_ text: String, color: Color = ROP.textDim) { self.text = text; self.color = color }
    var body: some View {
        Text(text.uppercased())
            .font(.condensed(12, .bold, relativeTo: .caption))
            .tracking(1.6)
            .foregroundStyle(color)
    }
}

/// The website's .card.
struct Card<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ROP.surface, in: RoundedRectangle(cornerRadius: ROP.radiusLarge))
            .overlay(RoundedRectangle(cornerRadius: ROP.radiusLarge).stroke(ROP.border, lineWidth: 1))
    }
}

/// The website's .btn: condensed, upper-case. Primary is solid green.
struct ROPButtonStyle: ButtonStyle {
    enum Kind { case primary, outline, ghost, danger }
    /// The website's .bsm and .blg. Small ones are drawn short but keep a 44pt touch area.
    enum Size { case small, large }
    var kind: Kind = .primary
    var fullWidth = true
    var size: Size = .large
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.condensed(size == .small ? 15 : 17, .bold, relativeTo: .headline))
            .tracking(0.9)
            .textCase(.uppercase)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .padding(.horizontal, size == .small ? 13 : 16)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: size == .small ? 36 : 48)
            .foregroundStyle(foreground)
            .background(background, in: RoundedRectangle(cornerRadius: ROP.radiusMedium))
            .overlay(RoundedRectangle(cornerRadius: ROP.radiusMedium).strokeBorder(borderColor, lineWidth: kind == .outline ? 1.5 : 1))
            .padding(.vertical, size == .small ? 4 : 0)
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
            .contentShape(Rectangle())
    }

    private var foreground: Color {
        switch kind {
        case .primary: return .white
        case .danger: return ROP.danger
        case .outline: return ROP.field
        case .ghost: return ROP.inkSoft
        }
    }

    private var background: Color {
        switch kind {
        case .primary: return ROP.buttonFill
        case .danger: return ROP.dangerTint
        case .outline: return ROP.surface
        case .ghost: return ROP.surfaceSoft
        }
    }

    private var borderColor: Color {
        switch kind {
        case .primary: return .clear
        case .outline: return ROP.field
        case .ghost: return ROP.border
        case .danger: return ROP.danger.opacity(0.3)
        }
    }
}

extension ButtonStyle where Self == ROPButtonStyle {
    /// Header and toolbar-row buttons ("+ Team", "Filter").
    static var ropSmall: ROPButtonStyle { ROPButtonStyle(kind: .primary, fullWidth: false, size: .small) }
    static var ropSmallOutline: ROPButtonStyle { ROPButtonStyle(kind: .outline, fullWidth: false, size: .small) }
    static var ropSmallGhost: ROPButtonStyle { ROPButtonStyle(kind: .ghost, fullWidth: false, size: .small) }
    static var ropPrimary: ROPButtonStyle { ROPButtonStyle(kind: .primary) }
    static var ropOutline: ROPButtonStyle { ROPButtonStyle(kind: .outline) }
    static var ropGhost: ROPButtonStyle { ROPButtonStyle(kind: .ghost) }
    static var ropDanger: ROPButtonStyle { ROPButtonStyle(kind: .danger) }
}

/// Styled text field matching the website's .inp.
struct ROPTextFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .font(.barlow(17))
            .padding(.horizontal, 14)
            .frame(minHeight: 50)
            .background(ROP.surface, in: RoundedRectangle(cornerRadius: ROP.radiusMedium))
            .overlay(RoundedRectangle(cornerRadius: ROP.radiusMedium).stroke(ROP.border, lineWidth: 1))
    }
}

/// A team's color swatch with its initial, used in lists. The initial is
/// the mascot's (last word), so "QA Wolves" and "QA Cats" don't both read Q.
struct TeamBadge: View {
    let team: Team
    var size: CGFloat = 36
    private var initial: String {
        let word = team.name.split(separator: " ").last.map(String.init) ?? team.name
        return String(word.prefix(1)).uppercased()
    }
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28)
            .fill(Color(hexString: team.colorPrimary) ?? ROP.buttonFill)
            .frame(width: size, height: size)
            .overlay(
                Text(initial)
                    .font(.condensed(size * 0.5, .black))
                    .foregroundStyle(.white)
            )
            .accessibilityHidden(true)
    }
}

/// Large screen title, the website's .ptitle.
struct ScreenTitle: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.condensed(30, .black, relativeTo: .largeTitle))
            .foregroundStyle(ROP.ink)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Empty / error / offline states.
struct EmptyState: View {
    let icon: String
    let title: String
    var message: String? = nil
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 30, weight: .semibold)).foregroundStyle(ROP.textDim)
            Text(title).font(.condensed(20, .bold)).foregroundStyle(ROP.ink)
            if let message { Text(message).font(.barlow(15)).foregroundStyle(ROP.textMuted).multilineTextAlignment(.center) }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .padding(.horizontal, 20)
    }
}
