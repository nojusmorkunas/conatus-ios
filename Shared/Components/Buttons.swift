import SwiftUI

// The web's buttons: a filled primary one and an outlined one, 48pt tall at full width, with
// the 10pt card radius. Pressed, they dim slightly; disabled, they fade.

struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.conatus(.labelLarge))
            .foregroundStyle(Palette.onPrimary)
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.horizontal, 16)
            .background(Palette.primary, in: .conatusMedium)
            .opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1) : 0.4)
            .contentShape(.conatusMedium)
    }
}

struct OutlinedButtonStyle: ButtonStyle {
    var tint: Color = Palette.onSurface
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.conatus(.labelLarge))
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.horizontal, 16)
            .background(configuration.isPressed ? Palette.surfaceContainer : Color.clear, in: .conatusMedium)
            .overlay(RoundedRectangle(cornerRadius: Radius.medium, style: .continuous).strokeBorder(Palette.outlineVariant))
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(.conatusMedium)
    }
}

extension ButtonStyle where Self == PrimaryButtonStyle {
    static var conatusPrimary: PrimaryButtonStyle { PrimaryButtonStyle() }
}

extension ButtonStyle where Self == OutlinedButtonStyle {
    static var conatusOutlined: OutlinedButtonStyle { OutlinedButtonStyle() }
    static func conatusOutlined(tint: Color) -> OutlinedButtonStyle { OutlinedButtonStyle(tint: tint) }
}

#Preview {
    VStack(spacing: 12) {
        Button("Use on this phone") {}.buttonStyle(.conatusPrimary)
        Button("Connect a server") {}.buttonStyle(.conatusOutlined)
        Button("Delete") {}.buttonStyle(.conatusOutlined(tint: Palette.error))
        Button("Disabled") {}.buttonStyle(.conatusPrimary).disabled(true)
    }
    .padding(24)
}
