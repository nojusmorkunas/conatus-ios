import Foundation

/// Facts about the app that the kit and the screens share.
public enum Conatus {
    /// The oldest server version the app syncs with, as on Android.
    public static let minimumServerVersion = "1.3.2"

    /// The scheme the server's browser sign-in redirects to (`com.useconatus.app:/auth`), and the
    /// app's own links (`com.useconatus.app:/task/<id>`).
    public static let urlScheme = "com.useconatus.app"
}
