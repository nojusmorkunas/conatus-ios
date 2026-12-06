import ConatusKit
import SwiftUI
import UIKit

@main
struct ConatusApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var launch = Launch.attempt()

    private var model: AppModel? {
        if case let .ready(model) = launch { model } else { nil }
    }

    init() {
        Self.styleNavigationBars()
        #if DEBUG
        DebugSnapshot.scheduleIfRequested()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            switch launch {
            case let .ready(model):
                RootView()
                    .environment(model)
                    .environment(\.datePrefs, model.datePrefs)
                    .onOpenURL { url in
                        if let link = AppLink.parse(url: url) { model.link = link }
                    }
            case let .failed(details):
                DatabaseProblemView(details: details) {
                    launch = Launch.attempt()
                    // What launching would have done, had the database opened then.
                    if let model {
                        model.container.reminders.registerCategories()
                        model.becameActive()
                    }
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                BackgroundWork.shared.appBecameActive()
                model?.becameActive()
            case .background:
                BackgroundSync.schedule()
                BackgroundWork.shared.appEnteredBackground()
            default:
                break
            }
        }
    }

    /// Navigation titles in Hanken Grotesk, as on Android and the web.
    private static func styleNavigationBars() {
        let large = UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: HankenGrotesk.uiFont(size: 34, weight: .semibold))
        let inline = UIFontMetrics(forTextStyle: .headline).scaledFont(for: HankenGrotesk.uiFont(size: 17, weight: .semibold))
        let appearance = UINavigationBar.appearance()
        appearance.largeTitleTextAttributes = [.font: large]
        appearance.titleTextAttributes = [.font: inline]
    }
}

/// Whether the app could open its database at launch, and so whether it runs at all.
enum Launch {
    case ready(AppModel)
    /// What the database said, to show and to report.
    case failed(String)

    static func attempt() -> Launch {
        do {
            return .ready(AppModel(container: try AppContainer.open()))
        } catch {
            return .failed(String(describing: error))
        }
    }
}

/// App launch: notification buttons, background refresh and Home Screen quick actions.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        AppContainer.shared?.reminders.registerCategories()
        BackgroundSync.register()
        QuickActions.publish()
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if let shortcut = options.shortcutItem { QuickActions.pending = QuickActions.link(for: shortcut) }
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

/// Home Screen quick actions while the app is already running.
final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem) async -> Bool {
        guard let link = QuickActions.link(for: shortcutItem) else { return false }
        NotificationCenter.default.post(name: QuickActions.didRequest, object: nil, userInfo: ["link": link.url])
        return true
    }
}

/// Decides what the window shows: the welcome and sign-in screens, or the layout.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var localProblem: String?

    var body: some View {
        content
            .preferredColorScheme(model.appearance.theme.colorScheme)
            .tint(Palette.primary)
            .onChange(of: model.appearance.theme, initial: true) { _, theme in
                Self.applyInterfaceStyle(theme)
            }
            .onChange(of: model.session) { _, session in
                if !session.isSignedIn && session != .local {
                    model.showingSettings = false
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: QuickActions.didRequest)) { note in
                if let url = note.userInfo?["link"] as? URL { model.link = AppLink.parse(url: url) }
            }
            .onReceive(NotificationCenter.default.publisher(for: SharedData.didRequestLink)) { _ in
                if let pending = SharedData.consumePendingLink() { model.link = pending }
            }
            .onAppear {
                if let pending = QuickActions.pending {
                    QuickActions.pending = nil
                    model.link = pending
                } else if let pending = SharedData.consumePendingLink() {
                    model.link = pending
                }
            }
    }

    @ViewBuilder private var content: some View {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ThemeGallery") {
            ThemeGallery()
        } else {
            screens
        }
        #else
        screens
        #endif
    }

    @ViewBuilder private var screens: some View {
        switch model.session {
        case .noServer:
            if model.connecting {
                ServerView(previous: nil) { model.connecting = false }
            } else {
                WelcomeView(
                    problem: localProblem,
                    onLocal: {
                        localProblem = nil
                        Task {
                            do {
                                try await model.container.session.useLocally()
                            } catch {
                                localProblem = "Couldn't set up local storage on this device. Try again."
                            }
                        }
                    },
                    onConnect: {
                        localProblem = nil
                        model.connecting = true
                    }
                )
            }
        case .local:
            if model.connecting {
                ServerView(previous: nil) { model.connecting = false }
            } else {
                MainView()
            }
        case let .signedOut(server, notice):
            SignInView(serverURL: server, notice: notice)
        case .signedIn:
            MainView().modifier(UnsentAlert())
        }
    }

    /// Ensures presented sheets (like Settings) update immediately when switching back to Match device.
    private static func applyInterfaceStyle(_ theme: ThemeChoice) {
        let style: UIUserInterfaceStyle = switch theme {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows {
                window.overrideUserInterfaceStyle = style
            }
        }
    }
}

/// What the window shows when the database won't open, instead of an empty app: the tasks stay
/// on the phone as they were, and nothing syncs until they open.
struct DatabaseProblemView: View {
    let details: String
    let onRetry: () -> Void

    var body: some View {
        SignInFrame {
            Text("Conatus can't open your tasks")
                .textStyle(.headlineMedium)
                .foregroundStyle(Palette.onSurface)
                .accessibilityAddTraits(.isHeader)
            Text("They're still on this device, unchanged, but this version of Conatus couldn't open them, so nothing syncs until it can. If trying again doesn't help, please report it with the details below.")
                .textStyle(.bodyLarge)
                .foregroundStyle(Palette.onSurfaceVariant)
                .fixedSize(horizontal: false, vertical: true)
            Button("Try again", action: onRetry)
                .buttonStyle(.conatusPrimary)
            Text(details)
                .textStyle(.bodySmall)
                .foregroundStyle(Palette.onSurfaceVariant)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The task screens, in the layout chosen in Settings.
struct MainView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Group {
            switch model.appearance.layout {
            case .thumb: ComfortableLayout()
            case .index: CompactLayout()
            case .parity: WebLayout()
            }
        }
        .sheet(isPresented: $model.showingSettings) { SettingsView() }
        .alert("Turn on notifications?", isPresented: $model.askingForNotifications) {
            Button("Not now", role: .cancel) {}
            Button("Continue") { Task { await model.allowNotifications() } }
        } message: {
            Text("Reminders show as notifications, so Conatus needs permission to send them.")
        }
        .task { await model.container.scheduler.now() }
    }
}
