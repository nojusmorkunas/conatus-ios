import SwiftUI

/// The stairs mark from brand/conatus-symbol.svg: two solid steps done, the top one outlined,
/// like an unchecked checkbox. Fill it with one colour; it draws in its frame's square.
/// Nonisolated, because SwiftUI may ask a shape for its path off the main actor.
nonisolated struct ConatusMark: Shape {
    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let unit = side / 256
        let origin = CGPoint(x: rect.midX - side / 2, y: rect.midY - side / 2)
        func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
            CGRect(x: origin.x + x * unit, y: origin.y + y * unit, width: width * unit, height: height * unit)
        }
        var path = Path()
        path.addRoundedRect(in: box(88, 102, 136, 52), cornerSize: CGSize(width: 14 * unit, height: 14 * unit))
        path.addRoundedRect(in: box(32, 168, 192, 52), cornerSize: CGSize(width: 14 * unit, height: 14 * unit))
        path.addRoundedRect(in: box(144, 36, 80, 52), cornerSize: CGSize(width: 14 * unit, height: 14 * unit))
        path.addRoundedRect(in: box(158, 50, 52, 24), cornerSize: CGSize(width: 3 * unit, height: 3 * unit))
        return path
    }
}

@MainActor
extension ConatusMark {
    /// The mark in the text colour, as a decorative image.
    func filled(size: CGFloat) -> some View {
        fill(Palette.onSurface, style: FillStyle(eoFill: true))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

#Preview {
    ConatusMark().filled(size: 120)
}
