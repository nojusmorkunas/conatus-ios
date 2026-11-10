import ConatusKit
import SwiftUI

/// A web project icon: the name the server stores, what it's called, and the SF Symbol closest to its Lucide icon.
struct ProjectIconPreset: Identifiable {
    let value: String
    let label: String
    let symbol: String
    var id: String { value }
}

/// The web's presets, in its order.
let projectIconPresets = [
    ProjectIconPreset(value: "home", label: "Home", symbol: "house"),
    ProjectIconPreset(value: "work", label: "Work", symbol: "briefcase"),
    ProjectIconPreset(value: "goals", label: "Goals", symbol: "target"),
    ProjectIconPreset(value: "learning", label: "Learning", symbol: "book"),
    ProjectIconPreset(value: "ideas", label: "Ideas", symbol: "lightbulb"),
    ProjectIconPreset(value: "launch", label: "Launch", symbol: "paperplane"),
    ProjectIconPreset(value: "growth", label: "Growth", symbol: "leaf"),
    ProjectIconPreset(value: "creative", label: "Creative", symbol: "paintpalette"),
    ProjectIconPreset(value: "finance", label: "Finance", symbol: "creditcard"),
    ProjectIconPreset(value: "tools", label: "Tools", symbol: "wrench.and.screwdriver"),
    ProjectIconPreset(value: "health", label: "Health", symbol: "heart.text.square"),
    ProjectIconPreset(value: "travel", label: "Travel", symbol: "airplane"),
    ProjectIconPreset(value: "study", label: "Study", symbol: "graduationcap"),
    ProjectIconPreset(value: "fitness", label: "Fitness", symbol: "dumbbell"),
    ProjectIconPreset(value: "music", label: "Music", symbol: "music.note"),
    ProjectIconPreset(value: "shopping", label: "Shopping", symbol: "cart"),
    ProjectIconPreset(value: "gaming", label: "Gaming", symbol: "gamecontroller"),
]

/// A project's icon as the web draws it: the Inbox's own, its preset, or a folder.
func projectSymbol(_ icon: String?, inbox: Bool = false) -> String {
    if inbox { return "tray" }
    return projectIconPresets.first { $0.value == icon }?.symbol ?? "folder"
}

struct ProjectIcon: View {
    let project: ProjectItem
    var size: CGFloat = 16

    var body: some View {
        Image(systemName: projectSymbol(project.icon, inbox: project.isInbox))
            .font(.system(size: size))
            .foregroundStyle(Hue(name: project.color).dot)
            .accessibilityHidden(true)
    }
}

/// The web's section heading: text-sm bold and a muted count. [rule] adds Compact's hairline.
struct SectionHeading: View {
    let title: String
    var count: Int?
    var rule = false

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .textStyle(.titleSmall)
                .foregroundStyle(Palette.onSurface)
                .accessibilityAddTraits(.isHeader)
            if let count {
                Text("\(count)").textStyle(.bodyMedium).foregroundStyle(Palette.onSurfaceVariant)
            }
            if rule {
                Rectangle().fill(Palette.outlineVariant).frame(height: 1).padding(.leading, 6)
            } else {
                Spacer(minLength: 0)
            }
        }
        .frame(minHeight: 36)
    }
}

/// One centred sentence for empty lists.
struct ListMessage: View {
    let text: String

    var body: some View {
        Text(text)
            .textStyle(.bodyMedium)
            .foregroundStyle(Palette.onSurfaceVariant)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(32)
    }
}

/// A chip as task details show properties: an outlined pill with an icon and text.
struct DetailChip: View {
    let symbol: String
    let text: String
    var color: Color?
    var action: (() -> Void)?

    var body: some View {
        let content = HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 13))
            Text(text).textStyle(.bodyMedium).lineLimit(1)
        }
        .foregroundStyle(color ?? Palette.onSurface)
        .padding(.horizontal, 10)
        .frame(minHeight: 34)
        .overlay(RoundedRectangle(cornerRadius: Radius.small, style: .continuous).strokeBorder(Palette.outlineVariant))
        .contentShape(.conatusSmall)
        if let action {
            Button(action: action) { content }.buttonStyle(.plain)
        } else {
            content
        }
    }
}

/// Lays its children out in rows, wrapping like text: the detail line under a task and chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                y += lineHeight + lineSpacing
                x = 0
                lineHeight = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: min(widest, width), height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        // The width it was measured at, not bounds.width: that's rounded to whole pixels, so an item
        // ending exactly at the edge could wrap here after being measured as fitting, and be clipped.
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y = bounds.minY
        var lineHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                y += lineHeight + lineSpacing
                x = 0
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: bounds.minX + x, y: y), proposal: ProposedViewSize(width: min(size.width, width), height: size.height))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
