import ConatusKit
import SwiftUI

/// Quick add's + at the bottom right: round and primary-coloured, as on Android and the web.
struct AddButton: View {
    var label = "Add task"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(Palette.onPrimary)
                .frame(width: 56, height: 56)
                .background(Palette.primary, in: Circle())
                .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .sensoryFeedback(.impact(weight: .light), trigger: label)
    }
}

/// The toast with Undo, above the tab bar.
struct UndoToastView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let toast = model.undo.toast {
            HStack(spacing: 12) {
                Text(toast.message)
                    .textStyle(.bodyMedium)
                    .foregroundStyle(Palette.onPrimary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let title = toast.actionTitle {
                    Button(title) { model.undo.perform() }
                        .font(.conatus(.labelLarge, weight: .semibold))
                        .foregroundStyle(Palette.onPrimary)
                }
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 48)
            .background(Palette.primary, in: .conatusMedium)
            .padding(.horizontal, 12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .id(toast.id)
            .gesture(DragGesture(minimumDistance: 10).onEnded { value in
                if value.translation.height > 10 { model.undo.dismiss() }
            })
            .accessibilityAction(named: toast.actionTitle ?? "Dismiss") { model.undo.perform() }
        }
    }
}

