import SwiftUI

/// The web's task checkbox: a 20pt square with 6pt corners and a 2pt border in the priority
/// colour, in a 44pt touch target. Checking it fills it, pops it and sends a ring outwards with
/// the web's timings. Without [onToggle] it only shows the priority and stays out of VoiceOver's
/// way, since the row already reads the priority out.
struct TaskCheckbox: View {
    let priority: Int
    let checked: Bool
    var title: String = ""
    var onToggle: ((Bool) -> Void)?

    @State private var pop = false
    @State private var ring = false
    @ScaledMetric(relativeTo: .body) private var scaledSide: CGFloat = 20
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let color = Palette.priority(priority)
        // Grows with the text, but stops short of crowding the title out of the row.
        let side = min(scaledSide, 36)
        let factor = side / 20
        let box = ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(checked ? color : Color.clear)
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(color, lineWidth: 2)
            if checked {
                Image(systemName: "checkmark")
                    .font(.system(size: 11 * factor, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: side, height: side)
        .scaleEffect(pop ? 1.16 : 1)
        .background {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(color.opacity(ring ? 0 : 0.5), lineWidth: 1)
                .frame(width: (ring ? 32 : 14) * factor, height: (ring ? 32 : 14) * factor)
                .opacity(ring ? 0 : (checked ? 1 : 0))
        }
        .frame(width: max(44, side + 12), height: max(44, side + 12))
        .contentShape(Rectangle())

        if let onToggle {
            Button {
                let on = !checked
                if on { celebrate() }
                onToggle(on)
            } label: { box }
            .buttonStyle(.plain)
            .sensoryFeedback(.success, trigger: checked) { _, new in new }
            .accessibilityLabel("\(checked ? "Reopen" : "Complete") \(title)")
            .accessibilityValue(checked ? "Completed" : "Open")
            .accessibilityAddTraits(.isToggle)
        } else {
            box.accessibilityHidden(true)
        }
    }

    private func celebrate() {
        guard !reduceMotion else { return }
        withAnimation(.spring(duration: 0.13)) { pop = true }
        withAnimation(.easeOut(duration: 0.36)) { ring = true }
        Task {
            try? await Task.sleep(for: .milliseconds(140))
            withAnimation(.spring(duration: 0.18)) { pop = false }
            try? await Task.sleep(for: .milliseconds(260))
            ring = false
        }
    }
}

#Preview {
    HStack {
        ForEach(1...4, id: \.self) { TaskCheckbox(priority: $0, checked: $0 == 2) { _ in } }
    }
}
