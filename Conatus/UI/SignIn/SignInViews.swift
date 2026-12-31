import AuthenticationServices
import ConatusKit
import SwiftUI

private func problemText(_ text: String?) -> some View {
    Text(text ?? "").textStyle(.bodyMedium).foregroundStyle(Palette.error).fixedSize(horizontal: false, vertical: true)
}

/// A text field in the web's outline style.
private struct OutlinedField<Field: View>: View {
    @ViewBuilder var field: Field

    var body: some View {
        field
            .textStyle(.bodyLarge)
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .overlay(RoundedRectangle(cornerRadius: Radius.small, style: .continuous).strokeBorder(Palette.outlineVariant))
    }
}

/// A primary button that shows a spinner while its work runs.
private struct BusyButton: View {
    let title: String
    let busy: Bool
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if busy { ProgressView().tint(Palette.onPrimary) } else { Text(title) }
        }
        .buttonStyle(.conatusPrimary)
        .disabled(!enabled || busy)
    }
}

/// Where the user types their server's address. It's checked before it's kept.
struct ServerView: View {
    var previous: String?
    let onBack: (() -> Void)?

    @Environment(AppModel.self) private var model
    @State private var address = ""
    @State private var busy = false
    @State private var problem: String?
    @FocusState private var focused: Bool

    var body: some View {
        SignInFrame {
            Text("Connect a server").textStyle(.headlineMedium).accessibilityAddTraits(.isHeader)
            Text("The address of your Conatus server, as you open it in a browser. Remote servers use HTTPS; plain http is only allowed on your local network and sends traffic unencrypted there.")
                .textStyle(.bodyLarge).foregroundStyle(Palette.onSurfaceVariant).fixedSize(horizontal: false, vertical: true)
            OutlinedField {
                TextField("conatus.example.com", text: $address)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($focused)
                    .onSubmit(connect)
            }
            if problem != nil { problemText(problem) }
            BusyButton(title: "Continue", busy: busy, enabled: !address.trimmingCharacters(in: .whitespaces).isEmpty, action: connect)
            if let onBack {
                Button("Back", action: onBack).buttonStyle(.conatusOutlined)
            }
        }
        .onAppear {
            address = previous ?? ""
            focused = true
        }
    }

    private func connect() {
        guard !busy else { return }
        busy = true
        problem = nil
        Task {
            problem = await model.container.session.chooseServer(address)
            busy = false
        }
    }
}

/// Signing in to the chosen server, with a password or in the browser (which covers single sign-on).
struct SignInView: View {
    let serverURL: String
    let notice: String?

    @Environment(AppModel.self) private var model
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var username = ""
    @State private var password = ""
    @State private var busy = false
    @State private var browserBusy = false
    @State private var problem: String?
    @FocusState private var field: Field?

    private enum Field { case username, password }

    var body: some View {
        SignInFrame {
            Text("Sign in").textStyle(.headlineMedium).accessibilityAddTraits(.isHeader)
            Text(serverHost(serverURL)).textStyle(.bodyLarge).foregroundStyle(Palette.onSurfaceVariant)
            if let notice {
                Text(notice)
                    .textStyle(.bodyMedium)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.surfaceContainer, in: .conatusMedium)
            }
            OutlinedField {
                TextField("Username", text: $username)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
                    .focused($field, equals: .username)
                    .onSubmit { field = .password }
            }
            OutlinedField {
                SecureField("Password", text: $password)
                    .textContentType(.password)
                    .submitLabel(.go)
                    .focused($field, equals: .password)
                    .onSubmit(signIn)
            }
            if problem != nil { problemText(problem) }
            BusyButton(title: "Sign in", busy: busy, enabled: !username.isEmpty && !password.isEmpty, action: signIn)
            HStack {
                Rectangle().fill(Palette.outlineVariant).frame(height: 1)
                Text("or").textStyle(.bodyMedium).foregroundStyle(Palette.onSurfaceVariant)
                Rectangle().fill(Palette.outlineVariant).frame(height: 1)
            }
            Button {
                signInWithBrowser()
            } label: {
                if browserBusy { ProgressView() } else { Text("Sign in with the browser") }
            }
            .buttonStyle(.conatusOutlined)
            .disabled(browserBusy)
            Text("For single sign-on, or a password manager in the browser.")
                .textStyle(.bodySmall).foregroundStyle(Palette.onSurfaceVariant)
            Button("Use another server") { model.container.session.forgetServer() }
                .textStyle(.labelLarge)
                .foregroundStyle(Palette.onSurfaceVariant)
                .frame(minHeight: 44)
        }
    }

    private func signIn() {
        guard !busy, !username.isEmpty, !password.isEmpty else { return }
        busy = true
        problem = nil
        Task {
            problem = await model.container.session.signInWithPassword(username: username, password: password)
            busy = false
        }
    }

    /// The server's device-login page in a browser sheet, with PKCE, coming back to com.useconatus.app:/auth.
    private func signInWithBrowser() {
        guard let url = model.container.session.browserSignInURL() else { return }
        browserBusy = true
        problem = nil
        Task {
            defer { browserBusy = false }
            do {
                let callback = try await webAuthenticationSession.authenticate(using: url, callbackURLScheme: Conatus.urlScheme, preferredBrowserSession: .shared)
                problem = await model.container.session.finishBrowserSignIn(callback)
            } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
                // Closed the sheet: nothing to say.
            } catch {
                problem = "The browser sign-in didn't finish. Try again."
            }
        }
    }
}

/// Tasks made before the server was connected: the user decides whether they join the account.
struct UnsentAlert: ViewModifier {
    @Environment(AppModel.self) private var model
    @State private var asking = false
    @State private var uploading = false

    func body(content: Content) -> some View {
        let show = model.session.isSignedIn && model.unsentCount > 0 && model.lastSyncAt != nil && !uploading
        content
            .task(id: show) {
                // Only things that stay unsent: a write in progress can leave one for a moment.
                if show {
                    try? await Task.sleep(for: .seconds(1.5))
                    if !Task.isCancelled { asking = true }
                } else {
                    asking = false
                }
            }
            .alert("Add this device's tasks?", isPresented: $asking) {
            Button("Add them") {
                uploading = true
                Task {
                    defer { uploading = false }
                    // So the labels already in the account are known, however soon this is tapped.
                    await model.container.scheduler.now()
                    // Projects, sections and labels first, so the tasks in them have somewhere to go.
                    try? await model.container.lists.upload()
                    try? await model.container.writes.upload()
                    try? await model.container.notes.upload()
                }
            }
            Button("Remove from this device", role: .destructive) {
                Task {
                    try? await model.container.lists.dropUnsent()
                    try? await model.container.writes.dropUnsent()
                    try? await model.container.notes.dropUnsent()
                }
            }
            Button("Decide later", role: .cancel) {}
        } message: {
            if case let .signedIn(server, _, _, _) = model.session {
                Text("The tasks, projects and labels on this device aren't in your account on \(serverHost(server)). Add them to the account, or remove them from this device.")
            }
        }
    }
}
