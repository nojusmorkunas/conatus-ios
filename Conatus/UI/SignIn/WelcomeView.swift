import SwiftUI

/// The frame every sign-in screen shares: the mark, then the content, at most 420pt wide and
/// scrolling when the keyboard or a large text size needs it.
struct SignInFrame<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ConatusMark().filled(size: 36)
                content
            }
            .frame(maxWidth: 420, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.vertical, 32)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Palette.background)
    }
}

/// The first screen: use the app on its own, or connect it to a server. Either can change later in Settings.
struct WelcomeView: View {
    var problem: String? = nil
    var onLocal: () -> Void
    var onConnect: () -> Void

    private static let privacyPolicyURL = URL(string: "https://useconatus.com/privacy/ios/")!

    var body: some View {
        SignInFrame {
            Text("Conatus")
                .textStyle(.headlineMedium)
                .foregroundStyle(Palette.onSurface)
                .accessibilityAddTraits(.isHeader)
            Text("Keep your tasks on this device, or connect your Conatus server to sync them with the web app and your other devices. You can connect a server later.")
                .textStyle(.bodyLarge)
                .foregroundStyle(Palette.onSurfaceVariant)
                .fixedSize(horizontal: false, vertical: true)
            if let problem {
                Text(problem)
                    .textStyle(.bodyMedium)
                    .foregroundStyle(Palette.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Use on this device", action: onLocal)
                .buttonStyle(.conatusPrimary)
            Button("Connect a server", action: onConnect)
                .buttonStyle(.conatusOutlined)
            Link("Privacy policy", destination: Self.privacyPolicyURL)
                .textStyle(.bodySmall)
                .foregroundStyle(Palette.onSurfaceVariant)
                .padding(.top, 4)
        }
    }
}

#Preview {
    WelcomeView(onLocal: {}, onConnect: {})
}
