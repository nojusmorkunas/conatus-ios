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
    var onLocal: () -> Void
    var onConnect: () -> Void

    var body: some View {
        SignInFrame {
            Text("Conatus")
                .textStyle(.headlineMedium)
                .foregroundStyle(Palette.onSurface)
                .accessibilityAddTraits(.isHeader)
            Text("Keep your tasks on this iPhone, or connect your Conatus server to sync them with the web app and your other devices. You can connect a server later.")
                .textStyle(.bodyLarge)
                .foregroundStyle(Palette.onSurfaceVariant)
                .fixedSize(horizontal: false, vertical: true)
            Button("Use on this iPhone", action: onLocal)
                .buttonStyle(.conatusPrimary)
            Button("Connect a server", action: onConnect)
                .buttonStyle(.conatusOutlined)
        }
    }
}

#Preview {
    WelcomeView(onLocal: {}, onConnect: {})
}
