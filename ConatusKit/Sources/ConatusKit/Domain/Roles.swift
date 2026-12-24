/// What a member of a shared project may do, as in the server's lib/roles.ts. The order is from least to most.
public enum Role: String, CaseIterable, Comparable, Sendable {
    case viewer, commenter, editor, owner

    /// The roles a project can be shared with.
    public static let shared: [Role] = [.editor, .commenter, .viewer]

    /// A role this version doesn't know can only look. Servers before roles only say whether a project is [shared].
    public init(_ role: String?, shared: Bool) {
        if let role { self = Role(rawValue: role) ?? .viewer } else { self = shared ? .editor : .owner }
    }

    public var label: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    public var canComment: Bool { self >= .commenter }
    public var canEdit: Bool { self >= .editor }
    public var isOwner: Bool { self == .owner }

    private var rank: Int { Self.allCases.firstIndex(of: self)! }
    public static func < (lhs: Role, rhs: Role) -> Bool { lhs.rank < rhs.rank }
}
