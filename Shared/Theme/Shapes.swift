import SwiftUI

/// Corner radii: the web's --radius is 10px. Buttons and inputs use 8, cards 10, sheets 14.
enum Radius {
    static let extraSmall: CGFloat = 6
    static let small: CGFloat = 8
    static let medium: CGFloat = 10
    static let large: CGFloat = 14
}

extension Shape where Self == RoundedRectangle {
    static var conatusSmall: RoundedRectangle { RoundedRectangle(cornerRadius: Radius.small, style: .continuous) }
    static var conatusMedium: RoundedRectangle { RoundedRectangle(cornerRadius: Radius.medium, style: .continuous) }
    static var conatusLarge: RoundedRectangle { RoundedRectangle(cornerRadius: Radius.large, style: .continuous) }
}
