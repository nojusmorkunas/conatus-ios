import SwiftUI
import UIKit

// Colour tokens from the web app's globals.css (Tailwind v4 neutral), the same ones the Android
// app uses. Each colour has a light and a dark value and follows the theme chosen in Settings,
// which the root view applies with preferredColorScheme.

/// The Tailwind neutral scale.
nonisolated enum Neutral {
    static let n0: UInt32 = 0xFFFFFF
    static let n50: UInt32 = 0xFAFAFA
    static let n100: UInt32 = 0xF5F5F5
    static let n200: UInt32 = 0xE5E5E5
    static let n300: UInt32 = 0xD4D4D4
    static let n400: UInt32 = 0xA1A1A1
    static let n500: UInt32 = 0x737373
    static let n600: UInt32 = 0x525252
    static let n700: UInt32 = 0x404040
    static let n800: UInt32 = 0x262626
    static let n900: UInt32 = 0x171717
    static let n950: UInt32 = 0x0A0A0A
}

/// The app's colours by role. The names follow the Material roles the Android app uses, so a
/// screen ported from it maps one to one.
nonisolated enum Palette {
    static let primary = Color(light: Neutral.n900, dark: Neutral.n200)
    static let onPrimary = Color(light: Neutral.n50, dark: Neutral.n900)

    static let background = Color(light: Neutral.n0, dark: Neutral.n950)
    /// Body text.
    static let onSurface = Color(light: Neutral.n950, dark: Neutral.n50)
    /// Secondary text: descriptions, dates that aren't coloured, counts.
    static let onSurfaceVariant = Color(light: Neutral.n500, dark: Neutral.n400)

    static let surfaceVariant = Color(light: Neutral.n100, dark: Neutral.n800)
    static let surfaceContainerLow = Color(light: Neutral.n50, dark: 0x111111)
    static let surfaceContainer = Color(light: Neutral.n100, dark: Neutral.n900)
    static let surfaceContainerHigh = Color(light: 0xEEEEEE, dark: 0x1F1F1F)
    static let surfaceContainerHighest = Color(light: Neutral.n200, dark: Neutral.n800)

    /// Strong borders: a focused field, an unchecked checkbox without priority.
    static let outline = Color(light: Neutral.n400, dark: Neutral.n600)
    /// Hairlines: dividers, chip and card borders.
    static let outlineVariant = Color(light: Neutral.n200, dark: 0x2A2A2A)

    static let error = Color(light: 0xE7000B, dark: 0xFF6467)

    /// Sheets use the web's popover colour: white on light, the card grey on dark.
    static let sheet = Color(light: Neutral.n0, dark: Neutral.n900)

    // Colours with a meaning. Text meets 4.5:1, strokes 3:1.
    static let overdue = Color(light: 0xE7000B, dark: 0xFF6467)
    static let today = Color(light: 0x008236, dark: 0x05DF72)
    static let tomorrow = Color(light: 0xCA3500, dark: 0xFF8904)
    static let muted = Color(light: Neutral.n500, dark: Neutral.n400)

    /// Priority stroke colour, 1 (most urgent) to 4 (none). The web uses Tailwind 500s; orange-500
    /// and the faded P4 grey fall below 3:1 on white, so light mode uses orange-600 and a darker grey.
    static func priority(_ priority: Int) -> Color {
        switch priority {
        case 1: Color(light: 0xFB2C36, dark: 0xFB2C36)
        case 2: Color(light: 0xF54900, dark: 0xFF6900)
        case 3: Color(light: 0x2B7FFF, dark: 0x2B7FFF)
        default: Color(light: 0x949494, dark: 0x6B6B6B)
        }
    }
}

/// The server's 13 project and label colours.
nonisolated enum Hue: String, CaseIterable, Identifiable {
    case gray, red, orange, amber, yellow, lime, green, teal, cyan, blue, indigo, purple, pink

    var id: String { rawValue }

    /// Unknown names, from a newer server, fall back to grey.
    init(name: String?) {
        self = name.flatMap { Hue(rawValue: $0.lowercased()) } ?? .gray
    }

    /// Dots and icons: the 500 shade on both themes.
    var dot: Color {
        let value = Self.shades[self]!.dot
        return Color(light: value, dark: value)
    }

    /// Coloured text: the 700 shade on light and the 400 shade on dark, so it reads at 4.5:1.
    var text: Color {
        let shades = Self.shades[self]!
        return Color(light: shades.lightText, dark: shades.darkText)
    }

    var displayName: String { rawValue.capitalized }

    private static let shades: [Hue: (dot: UInt32, lightText: UInt32, darkText: UInt32)] = [
        .gray: (0x9F9FA9, 0x52525C, 0x9F9FA9),
        .red: (0xFB2C36, 0xC10007, 0xFF6467),
        .orange: (0xFF6900, 0xCA3500, 0xFF8904),
        .amber: (0xFE9A00, 0xBB4D00, 0xFFB900),
        .yellow: (0xFDC700, 0xA65F00, 0xFDC700),
        .lime: (0x7CCF00, 0x497D00, 0x9AE600),
        .green: (0x00C950, 0x008236, 0x05DF72),
        .teal: (0x00BBA7, 0x00786F, 0x00D5BE),
        .cyan: (0x00B8DB, 0x007595, 0x00D3F2),
        .blue: (0x2B7FFF, 0x1447E6, 0x51A2FF),
        .indigo: (0x615FFF, 0x432DD7, 0x7C86FF),
        .purple: (0xAD46FF, 0x8200DB, 0xC27AFF),
        .pink: (0xF6339A, 0xC6005C, 0xFB64B6),
    ]
}

// Nonisolated: SwiftUI resolves colours on its render thread, not the main actor.
nonisolated extension Color {
    /// A colour that follows the interface style: [light] on light, [dark] on dark.
    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { @Sendable traits in
            UIColor(rgb: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }
}

nonisolated extension UIColor {
    convenience init(rgb: UInt32) {
        self.init(
            red: CGFloat((rgb >> 16) & 0xFF) / 255,
            green: CGFloat((rgb >> 8) & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255,
            alpha: 1
        )
    }
}
