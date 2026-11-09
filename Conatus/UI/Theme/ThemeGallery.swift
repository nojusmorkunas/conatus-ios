#if DEBUG
import ConatusKit
import SwiftUI

/// Every token on one screen, to check the theme against Android and the web. Launch with
/// `-ThemeGallery`, e.g. `xcrun simctl launch booted com.useconatus.app -ThemeGallery`.
struct ThemeGallery: View {
    @AppStorage("theme") private var theme: ThemeChoice = .system

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Picker("Theme", selection: $theme) {
                    ForEach(ThemeChoice.allCases) { Text($0.rawValue.capitalized).tag($0) }
                }
                .pickerStyle(.segmented)

                section("Type") {
                    ForEach(TypeStyle.allCases, id: \.self) { style in
                        Text("\(String(describing: style)) \(Int(style.size))").textStyle(style)
                    }
                }

                section("Roles") {
                    swatch("primary", Palette.primary)
                    swatch("background", Palette.background)
                    swatch("onSurface", Palette.onSurface)
                    swatch("onSurfaceVariant", Palette.onSurfaceVariant)
                    swatch("surfaceContainer", Palette.surfaceContainer)
                    swatch("outline", Palette.outline)
                    swatch("outlineVariant", Palette.outlineVariant)
                    swatch("error", Palette.error)
                }

                section("Meaning") {
                    HStack(spacing: 16) {
                        Text("Yesterday").foregroundStyle(Palette.overdue)
                        Text("Today").foregroundStyle(Palette.today)
                        Text("Tomorrow").foregroundStyle(Palette.tomorrow)
                        Text("Saturday").foregroundStyle(Palette.muted)
                    }
                    .textStyle(.bodyMedium)
                    HStack(spacing: 12) {
                        ForEach(1...4, id: \.self) { priority in
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Palette.priority(priority), lineWidth: 2)
                                .frame(width: 22, height: 22)
                        }
                    }
                }

                section("Hues") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), alignment: .leading)], alignment: .leading, spacing: 8) {
                        ForEach(Hue.allCases) { hue in
                            HStack(spacing: 6) {
                                Image(systemName: "folder").foregroundStyle(hue.dot)
                                Text(hue.displayName).foregroundStyle(hue.text)
                            }
                            .textStyle(.bodyMedium)
                        }
                    }
                }

                section("Buttons") {
                    Button("Primary") {}.buttonStyle(.conatusPrimary)
                    Button("Outlined") {}.buttonStyle(.conatusOutlined)
                    Button("Delete") {}.buttonStyle(.conatusOutlined(tint: Palette.error))
                }
            }
            .padding(20)
        }
        .background(Palette.background)
        .foregroundStyle(Palette.onSurface)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).textStyle(.titleSmall)
            content()
        }
    }

    private func swatch(_ name: String, _ color: Color) -> some View {
        HStack {
            RoundedRectangle(cornerRadius: Radius.small, style: .continuous)
                .fill(color)
                .overlay(RoundedRectangle(cornerRadius: Radius.small, style: .continuous).strokeBorder(Palette.outlineVariant))
                .frame(width: 44, height: 28)
            Text(name).textStyle(.bodyMedium)
        }
    }
}

#Preview {
    ThemeGallery()
}
#endif
