import ConatusKit
import SwiftUI

/// Quick add's + at the bottom right: round and primary-coloured, as on Android and the web.
struct AddButton: View {
    var label = "Add task"
    let action: () -> Void

    @State private var taps = 0

    var body: some View {
        Button {
            taps += 1
            action()
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(Palette.onPrimary)
                .frame(width: 56, height: 56)
                .background(Palette.primary, in: Circle())
                .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .sensoryFeedback(.impact(weight: .light), trigger: taps)
    }
}

/// [text] with its web addresses tappable.
func linkified(_ text: String) -> AttributedString {
    var result = AttributedString(text)
    for range in linkRanges(text) {
        guard let url = URL(string: String(text[range])),
              let lower = AttributedString.Index(range.lowerBound, within: result),
              let upper = AttributedString.Index(range.upperBound, within: result) else { continue }
        result[lower..<upper].link = url
        result[lower..<upper].underlineStyle = .single
    }
    return result
}

/// Over a text field: while it isn't being edited, its text with the web addresses tappable. A tap anywhere else starts editing.
struct LinksOverField: ViewModifier {
    let text: String
    let editing: Bool
    let style: TypeStyle
    let color: Color
    let onEdit: () -> Void

    func body(content: Content) -> some View {
        let showing = !editing && !linkRanges(text).isEmpty
        content
            .opacity(showing ? 0 : 1)
            .overlay(alignment: .leading) {
                if showing {
                    Text(linkified(text))
                        .textStyle(style)
                        .foregroundStyle(color)
                        .tint(Palette.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture(perform: onEdit)
                }
            }
    }
}

/// Why what's typed can't be saved, shown where it's typed.
struct LimitNotice: View {
    let problem: String?

    init(_ problem: String?) { self.problem = problem }

    var body: some View {
        if let problem { Text(problem).textStyle(.bodySmall).foregroundStyle(Palette.error) }
    }
}

/// Whether a project, label or section can have this name.
func validName(_ name: String) -> Bool {
    !name.trimmingCharacters(in: .whitespaces).isEmpty && tooLong(name, limit: MaxLength.name) == nil
}

/// The name in every name dialog. The keyboard's Done key saves, when the name can be saved.
struct NameField: View {
    @Binding var name: String
    /// New things start with the keyboard up. Editing an existing one shouldn't cover its other settings.
    var focusOnOpen = false
    var capitalization: TextInputAutocapitalization?
    let onDone: () -> Void

    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("Name", text: $name)
                .focused($focused)
                .textInputAutocapitalization(capitalization)
                .submitLabel(.done)
                .onSubmit { if validName(name) { onDone() } }
            LimitNotice(tooLong(name, limit: MaxLength.name))
        }
        .task {
            guard focusOnOpen else { return }
            // Asking before the sheet has settled doesn't take.
            try? await Task.sleep(for: .milliseconds(150))
            focused = true
        }
    }
}

/// The toast with Undo, above the tab bar.
struct UndoToastView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            .id(toast.id)
            .gesture(DragGesture(minimumDistance: 10).onEnded { value in
                if value.translation.height > 10 { model.undo.dismiss() }
            })
            .accessibilityAction(named: toast.actionTitle ?? "Dismiss") { model.undo.perform() }
        }
    }
}

