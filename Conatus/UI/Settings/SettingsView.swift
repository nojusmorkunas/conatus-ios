import ConatusKit
import SwiftUI

/// Settings: the account, the layout and theme, where the app opens, reminders, sync and about.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var syncing = false
    @State private var syncProblem: String?
    @State private var confirmingSignOut = false
    @State private var emailProblem: String?
    @State private var notificationsDenied = false

    var body: some View {
        NavigationStack {
            Form {
                account
                appearance
                reminders
                if model.session.isSignedIn { sync }
                about
            }
            .scrollContentBackground(.hidden)
            .background(Palette.background)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .confirmationDialog("Sign out?", isPresented: $confirmingSignOut, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) {
                    dismiss()
                    model.signOut()
                }
            } message: {
                Text("This removes your tasks from this iPhone and ends its sign-in on the server.")
            }
            // Read again on coming back, from iOS Settings for instance.
            .task(id: scenePhase) {
                if scenePhase == .active { notificationsDenied = await model.container.reminders.permissionStatus() == .denied }
            }
        }
        .tint(Palette.primary)
    }

    // MARK: Account

    @ViewBuilder private var account: some View {
        Section("Account") {
            switch model.session {
            case let .signedIn(server, username, name, _):
                HStack(spacing: 14) {
                    Text(String((name ?? username).prefix(1)).uppercased())
                        .textStyle(.titleMedium)
                        .frame(width: 44, height: 44)
                        .background(Palette.surfaceContainerHighest, in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name ?? username).textStyle(.titleMedium)
                        Text(serverHost(server)).textStyle(.bodyMedium).foregroundStyle(Palette.onSurfaceVariant)
                        TimelineView(.periodic(from: .now, by: 30)) { context in
                            Text(syncedText(at: context.date)).textStyle(.bodySmall).foregroundStyle(Palette.onSurfaceVariant)
                        }
                    }
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
                Button("Sign out", role: .destructive) { confirmingSignOut = true }
            default:
                VStack(alignment: .leading, spacing: 4) {
                    Text("On this iPhone only").textStyle(.titleMedium)
                    Text("Connect your Conatus server to sync your tasks with the web app and your other devices.")
                        .textStyle(.bodyMedium).foregroundStyle(Palette.onSurfaceVariant)
                }
                .padding(.vertical, 4)
                Button("Connect a server") {
                    dismiss()
                    model.connecting = true
                }
            }
        }
    }

    private func syncedText(at now: Date) -> String {
        guard let last = model.lastSyncAt else { return "Not synced yet" }
        if now.timeIntervalSince(last) < 60 { return "Synced just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return "Synced " + formatter.localizedString(for: last, relativeTo: now)
    }

    /// Three across, or one above the other when the text is too large for that.
    private var tileLayout: AnyLayout {
        typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
    }

    // MARK: Appearance

    @ViewBuilder private var appearance: some View {
        Section {
            tileLayout {
                ForEach(AppLayout.allCases) { layout in
                    LayoutTile(layout: layout, selected: model.appearance.layout == layout) { model.setLayout(layout) }
                }
            }
            .padding(.vertical, 6)
            .listRowBackground(Color.clear)
            Text(layoutDescription(model.appearance.layout))
                .textStyle(.bodyMedium)
                .foregroundStyle(Palette.onSurfaceVariant)
                .listRowBackground(Color.clear)
            tileLayout {
                ForEach(ThemeChoice.allCases) { theme in
                    ThemeTile(theme: theme, selected: model.appearance.theme == theme) { model.setTheme(theme) }
                }
            }
            .listRowBackground(Color.clear)
            Picker("Opens at", selection: Binding(get: { model.appearance.start }, set: { model.setStart($0) })) {
                Text("Today").tag(StartScreen.today)
                Text("Upcoming").tag(StartScreen.upcoming)
                Text("Inbox").tag(StartScreen.inbox)
            }
        } header: {
            Text("Appearance")
        }
    }

    private func layoutDescription(_ layout: AppLayout) -> String {
        switch layout {
        case .thumb: "Big rows and tabs at the bottom, for one hand. Swipe a task to complete or reschedule it, and its details open in a sheet."
        case .index: "A line per task, with every list as a tab. Details open in place, under the task."
        case .parity: "Like the web app, with a sidebar of every list and each task's details on a page of their own."
        }
    }

    // MARK: Reminders

    @ViewBuilder private var reminders: some View {
        Section {
            Toggle(isOn: Binding(get: { model.notificationsOn }, set: { model.setNotificationsOn($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Notifications")
                    Text(notificationsDenied ? "Off in iOS Settings, so reminders won't show" : model.notificationsOn ? "Reminders show on this iPhone" : "Off, so reminders won't show on this iPhone")
                        .textStyle(.bodySmall).foregroundStyle(Palette.onSurfaceVariant)
                }
            }
            if notificationsDenied {
                Button("Open iOS Settings") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
                }
            }
            if let email = model.emailReminders {
                Toggle(isOn: Binding(get: { email }, set: { on in
                    Task { emailProblem = await model.container.setEmailReminders(on) }
                })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Also by email")
                        Text("The server sends each reminder to your email too.").textStyle(.bodySmall).foregroundStyle(Palette.onSurfaceVariant)
                    }
                }
                if let emailProblem { Text(emailProblem).textStyle(.bodySmall).foregroundStyle(Palette.error) }
            }
        } header: {
            Text("Reminders")
        }
    }

    // MARK: Sync

    @ViewBuilder private var sync: some View {
        Section("Sync") {
            HStack {
                // The one quiet place sync shows: when it last worked, and what went wrong after tapping Sync now.
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    if syncing {
                        Text("Syncing")
                    } else if let syncProblem {
                        Text(syncProblem).foregroundStyle(Palette.error)
                    } else {
                        Text(syncedText(at: context.date))
                    }
                }
                Spacer()
                if model.syncState == .running || model.refreshing { ProgressView() }
            }
            if model.pendingChanges > 0 {
                Text(model.pendingChanges == 1 ? "1 change waiting to sync" : "\(model.pendingChanges) changes waiting to sync")
                    .foregroundStyle(Palette.onSurfaceVariant)
            }
            Button("Sync now") {
                syncing = true
                Task {
                    syncProblem = await model.refresh()
                    syncing = false
                }
            }
            .disabled(syncing)
        }
    }

    // MARK: About

    @ViewBuilder private var about: some View {
        Section("About") {
            LabeledContent("Conatus", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
            Text("Free software under the GPL-3.0 licence").foregroundStyle(Palette.onSurfaceVariant)
            NavigationLink("Open-source licences") { LicensesView() }
        }
    }
}

/// A sketch of a layout to choose from.
private struct LayoutTile: View {
    let layout: AppLayout
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                sketch
                    .frame(height: 150)
                    .frame(maxWidth: .infinity)
                    .background(Palette.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(selected ? Palette.onSurface : Palette.outlineVariant, lineWidth: selected ? 2 : 1))
                Text(name).textStyle(.bodyMedium).foregroundStyle(Palette.onSurface).lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var name: String {
        switch layout {
        case .thumb: "Comfortable"
        case .index: "Compact"
        case .parity: "Web"
        }
    }

    private func bar(_ width: CGFloat, _ height: CGFloat = 4) -> some View {
        Capsule().fill(Palette.outline.opacity(0.7)).frame(width: width, height: height)
    }

    @ViewBuilder private var sketch: some View {
        switch layout {
        case .thumb:
            VStack(alignment: .leading, spacing: 9) {
                bar(34, 7).padding(.bottom, 4)
                ForEach(0..<4, id: \.self) { _ in
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2).stroke(Palette.outline, lineWidth: 1).frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 3) { bar(40); bar(24, 3) }
                    }
                }
                Spacer()
                HStack { Spacer(); Circle().fill(Palette.outline).frame(width: 14, height: 14) }
            }
            .padding(10)
        case .index:
            VStack(alignment: .leading, spacing: 7) {
                bar(28, 6).padding(.bottom, 3)
                ForEach(0..<7, id: \.self) { _ in
                    HStack(spacing: 5) {
                        Circle().stroke(Palette.outline, lineWidth: 1).frame(width: 5, height: 5)
                        bar(34)
                        Spacer()
                        bar(10, 3)
                    }
                }
                Spacer()
                HStack(spacing: 4) { bar(14, 3); bar(10, 3); bar(10, 3); bar(10, 3) }
            }
            .padding(10)
        case .parity:
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(0..<6, id: \.self) { index in bar(index == 1 ? 16 : 20, 3) }
                    Spacer()
                }
                .padding(6)
                .frame(width: 30)
                .background(Palette.surfaceContainer)
                VStack(alignment: .leading, spacing: 9) {
                    bar(24, 5)
                    ForEach(0..<4, id: \.self) { _ in
                        HStack(spacing: 4) { Circle().stroke(Palette.outline, lineWidth: 1).frame(width: 6, height: 6); bar(28) }
                    }
                    Spacer()
                    HStack { Spacer(); Circle().fill(Palette.outline).frame(width: 12, height: 12) }
                }
                .padding(.vertical, 8)
                .padding(.trailing, 8)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }
}

/// A theme tile: half light, half dark for Match phone.
private struct ThemeTile: View {
    let theme: ThemeChoice
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                HStack(spacing: 0) {
                    switch theme {
                    case .system:
                        Rectangle().fill(Color.white)
                        Rectangle().fill(Color(light: Neutral.n950, dark: Neutral.n950))
                    case .light: Rectangle().fill(Color.white)
                    case .dark: Rectangle().fill(Color(light: Neutral.n950, dark: Neutral.n950))
                    }
                }
                .frame(height: 30)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.outlineVariant))
                Text(theme.title).textStyle(.bodyMedium).foregroundStyle(Palette.onSurface).lineLimit(1).minimumScaleFactor(0.7)
            }
            .padding(10)
            .background(Palette.background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(selected ? Palette.onSurface : Palette.outlineVariant, lineWidth: selected ? 2 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(theme.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The licences of what the app is built with.
struct LicensesView: View {
    var body: some View {
        List {
            Section("Conatus for iOS") { Text("GPL-3.0. The source is at github.com/nojusmorkunas/conatus-ios.") }
            Section("Hanken Grotesk") { Text(license("hanken-grotesk-OFL")).font(.footnote.monospaced()) }
            Section("GRDB.swift") { Text("MIT License. Copyright (C) 2015-2025 Gwendal Roué.").font(.footnote) }
        }
        .navigationTitle("Licences")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func license(_ name: String) -> String {
        Bundle.main.url(forResource: name, withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "SIL Open Font License 1.1"
    }
}
