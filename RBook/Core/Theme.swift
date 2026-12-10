import SwiftUI
import UIKit

enum RBTheme {
    static let accent = Color.accentColor
    static let brandTeal = Color.accentColor
    static let brandTealLight = Color.accentColor
    static let premiumAmber = Color(red: 1.0, green: 0.757, blue: 0.027)

    static let coverCornerRadius: CGFloat = 6
    static let cardCornerRadius: CGFloat = 22
    static let panelCornerRadius: CGFloat = 28
}

extension Color {
    init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        var value: UInt64 = 0
        Scanner(string: s).scanHexInt64(&value)
        let r, g, b, a: Double
        if s.count == 8 {
            r = Double((value >> 24) & 0xFF) / 255
            g = Double((value >> 16) & 0xFF) / 255
            b = Double((value >> 8) & 0xFF) / 255
            a = Double(value & 0xFF) / 255
        } else {
            r = Double((value >> 16) & 0xFF) / 255
            g = Double((value >> 8) & 0xFF) / 255
            b = Double(value & 0xFF) / 255
            a = 1
        }
        self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
    }
}

extension HighlightColor {
    var color: Color {
        let c = rgb
        return Color(.sRGB, red: c.red, green: c.green, blue: c.blue, opacity: 1)
    }

    var uiColor: UIColor {
        let c = rgb
        return UIColor(red: c.red, green: c.green, blue: c.blue, alpha: 1)
    }

    var title: String {
        switch self {
        case .yellow: String(localized: "Yellow")
        case .green: String(localized: "Green")
        case .blue: String(localized: "Blue")
        case .pink: String(localized: "Pink")
        case .purple: String(localized: "Purple")
        case .orange: String(localized: "Orange")
        }
    }
}

extension ReaderColorScheme {
    var background: Color { Color(hex: backgroundHex) }
    var text: Color { Color(hex: textHex) }
    var secondaryText: Color { Color(hex: secondaryTextHex) }
    var link: Color { Color(hex: linkHex) }
    var uiBackground: UIColor { UIColor(Color(hex: backgroundHex)) }

    var title: String {
        switch self {
        case .day: String(localized: "Day")
        case .sepia: String(localized: "Sepia")
        case .dusk: String(localized: "Dusk")
        case .night: String(localized: "Night")
        case .console: String(localized: "Console")
        }
    }

    var colorScheme: ColorScheme { isDark ? .dark : .light }
}

extension View {
    func glassPanel(cornerRadius: CGFloat = RBTheme.panelCornerRadius, tint: Color? = nil) -> some View {
        glassEffect(.regular.tint(tint), in: .rect(cornerRadius: cornerRadius))
    }

    func glassCapsule(tint: Color? = nil, interactive: Bool = true) -> some View {
        glassEffect(interactive ? .regular.tint(tint).interactive() : .regular.tint(tint), in: .capsule)
    }

    func glassCircle(tint: Color? = nil) -> some View {
        glassEffect(.regular.tint(tint).interactive(), in: .circle)
    }
}

struct GlassIconButton: View {
    let title: LocalizedStringKey
    let systemImage: String
    var isActive: Bool = false
    var tint: Color? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
                .symbolVariant(isActive ? .fill : .none)
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .foregroundStyle(isActive ? (tint ?? RBTheme.accent) : Color.primary)
        .glassEffect(.regular.tint(isActive ? (tint ?? RBTheme.accent).opacity(0.25) : nil).interactive(), in: .circle)
        .accessibilityLabel(Text(title))
        .help(Text(title))
    }
}

struct BookCoverPlaceholder: View {
    let title: String
    let author: String
    let format: BookFormat

    private var hue: Double {
        var hash: UInt64 = 5381
        for b in title.utf8 { hash = (hash &* 33) &+ UInt64(b) }
        return Double(hash % 360) / 360.0
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .topLeading) {
                LinearGradient(
                    colors: [Color(hue: hue, saturation: 0.55, brightness: 0.62), Color(hue: hue, saturation: 0.7, brightness: 0.38)],
                    startPoint: .topLeading, endPoint: .bottomTrailing)
                Rectangle()
                    .fill(.white.opacity(0.12))
                    .frame(width: max(2, w * 0.035))
                    .padding(.leading, w * 0.06)
                VStack(alignment: .leading, spacing: w * 0.04) {
                    if !author.isEmpty {
                        Text(author)
                            .font(.system(size: max(7, w * 0.075), weight: .medium))
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(2)
                    }
                    Text(title)
                        .font(.system(size: max(9, w * 0.11), weight: .bold, design: .serif))
                        .foregroundStyle(.white)
                        .lineLimit(5)
                        .minimumScaleFactor(0.6)
                    Spacer(minLength: 0)
                    HStack {
                        Spacer()
                        Text(format.displayName)
                            .font(.system(size: max(7, w * 0.07), weight: .heavy, design: .rounded))
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, w * 0.04)
                            .padding(.vertical, w * 0.015)
                            .background(.white.opacity(0.18), in: .capsule)
                    }
                }
                .padding(.leading, w * 0.16)
                .padding([.top, .trailing, .bottom], w * 0.08)
            }
        }
        .aspectRatio(0.68, contentMode: .fit)
    }
}
