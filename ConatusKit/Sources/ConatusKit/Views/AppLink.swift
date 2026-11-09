import Foundation

/// Somewhere a notification, a shortcut, the widget or a link asks the app to go, as on Android.
/// Links look like com.useconatus.app:/task/<id>, the scheme the browser sign-in returns to.
public enum AppLink: Hashable, Sendable {
    case task(String)
    case project(String)
    case today
    case upcoming
    case search
    case quickAdd

    /// The link a path names ("/task/<id>", "/today"), or nil for one the app doesn't know, like the sign-in's "/auth".
    public static func parse(path: String) -> AppLink? {
        let parts = path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).components(separatedBy: "/")
        let id = parts.count > 1 && !parts[1].isEmpty ? parts[1] : nil
        switch parts.first {
        case "task": return id.map(AppLink.task)
        case "project": return id.map(AppLink.project)
        case "today": return .today
        case "upcoming": return .upcoming
        case "search": return .search
        case "add": return .quickAdd
        default: return nil
        }
    }

    public static func parse(url: URL) -> AppLink? {
        guard url.scheme == Conatus.urlScheme else { return nil }
        // com.useconatus.app:/task/x has its path in .path; com.useconatus.app://task/x puts "task" in the host.
        let path = (url.host.map { "/" + $0 } ?? "") + url.path
        return parse(path: path)
    }

    public var path: String {
        switch self {
        case let .task(id): "/task/\(id)"
        case let .project(id): "/project/\(id)"
        case .today: "/today"
        case .upcoming: "/upcoming"
        case .search: "/search"
        case .quickAdd: "/add"
        }
    }

    public var url: URL { URL(string: "\(Conatus.urlScheme):\(path)")! }
}
