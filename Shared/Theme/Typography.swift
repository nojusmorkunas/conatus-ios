import SwiftUI

/// The type scale: the web app's Tailwind sizes in Hanken Grotesk, as on Android. Each style
/// scales with Dynamic Type relative to the closest system style.
enum TypeStyle: CaseIterable {
    case displayLarge, displayMedium, displaySmall
    case headlineLarge, headlineMedium, headlineSmall
    case titleLarge, titleMedium, titleSmall
    case bodyLarge, bodyMedium, bodySmall
    case labelLarge, labelMedium, labelSmall

    var size: CGFloat {
        switch self {
        case .displayLarge: 48
        case .displayMedium: 40
        case .displaySmall: 34
        case .headlineLarge: 30
        case .headlineMedium: 28
        case .headlineSmall: 24
        case .titleLarge: 20
        case .titleMedium, .bodyLarge: 16
        case .titleSmall, .bodyMedium, .labelLarge: 14
        case .bodySmall: 13
        case .labelMedium, .labelSmall: 12
        }
    }

    /// The line height on Android and the web, in points.
    var lineHeight: CGFloat {
        switch self {
        case .displayLarge: 52
        case .displayMedium: 44
        case .displaySmall: 40
        case .headlineLarge: 36
        case .headlineMedium: 34
        case .headlineSmall: 30
        case .titleLarge: 28
        case .titleMedium, .bodyLarge: 24
        case .titleSmall, .bodyMedium, .labelLarge: 20
        case .bodySmall: 18
        case .labelMedium, .labelSmall: 16
        }
    }

    var weight: HankenGrotesk.Weight {
        switch self {
        case .displayLarge, .displayMedium, .displaySmall, .headlineLarge, .headlineMedium, .headlineSmall, .titleLarge, .titleMedium:
            .semibold
        case .titleSmall: .bold
        case .labelLarge, .labelMedium: .medium
        case .bodyLarge, .bodyMedium, .bodySmall, .labelSmall: .regular
        }
    }

    /// The system style Dynamic Type scales this one with.
    var relativeTo: Font.TextStyle {
        switch self {
        case .displayLarge, .displayMedium, .displaySmall: .largeTitle
        case .headlineLarge, .headlineMedium: .title
        case .headlineSmall: .title2
        case .titleLarge: .title3
        case .titleMedium, .bodyLarge: .body
        case .titleSmall, .bodyMedium, .labelLarge: .subheadline
        case .bodySmall: .footnote
        case .labelMedium, .labelSmall: .caption
        }
    }
}

/// Hanken Grotesk ships as one variable font; its named instances are reachable by PostScript name.
enum HankenGrotesk {
    enum Weight {
        case regular, medium, semibold, bold

        var postScriptName: String {
            switch self {
            case .regular: "HankenGrotesk-Regular"
            case .medium: "HankenGrotesk-Regular_Medium"
            case .semibold: "HankenGrotesk-Regular_SemiBold"
            case .bold: "HankenGrotesk-Regular_Bold"
            }
        }
    }

    static func font(size: CGFloat, weight: Weight = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom(weight.postScriptName, size: size, relativeTo: style)
    }

    static func uiFont(size: CGFloat, weight: Weight = .regular) -> UIFont {
        UIFont(name: weight.postScriptName, size: size) ?? .systemFont(ofSize: size)
    }
}

extension Font {
    static func conatus(_ style: TypeStyle) -> Font {
        HankenGrotesk.font(size: style.size, weight: style.weight, relativeTo: style.relativeTo)
    }

    /// For a small symbol, which should grow with the text around it.
    static func icon(_ size: CGFloat, weight: HankenGrotesk.Weight = .regular) -> Font {
        HankenGrotesk.font(size: size, weight: weight, relativeTo: .footnote)
    }

    static func conatus(_ style: TypeStyle, weight: HankenGrotesk.Weight) -> Font {
        HankenGrotesk.font(size: style.size, weight: weight, relativeTo: style.relativeTo)
    }
}

extension View {
    /// Sets the font and the line spacing that brings it to the style's line height.
    func textStyle(_ style: TypeStyle) -> some View {
        modifier(TextStyleModifier(style: style))
    }
}

private struct TextStyleModifier: ViewModifier {
    let style: TypeStyle
    @ScaledMetric private var scale: CGFloat = 1

    func body(content: Content) -> some View {
        let font = HankenGrotesk.uiFont(size: style.size, weight: style.weight)
        let spacing = max(0, style.lineHeight - font.lineHeight) * scale
        content.font(.conatus(style)).lineSpacing(spacing)
    }
}
