import ConatusKit
import SwiftUI

extension ThemeChoice {
    /// What the root view applies with preferredColorScheme. System follows the phone.
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    var title: String {
        switch self {
        case .system: "Match device"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}
