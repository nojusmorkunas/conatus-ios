import Foundation

// What Android keeps in ui/task/QuickAdd.kt, here so the tests can reach it: what quick add has so
// far, and how a tapped choice and the typed text stay in step.

/// What quick add knows about the account: the project and label names it may recognise, today and the date format.
public struct QuickAddContext: Equatable, Sendable {
    public var projects: [String]
    public var labels: [String]
    public var today: LocalDate
    public var dateFormat: String

    public init(projects: [String] = [], labels: [String] = [], today: LocalDate, dateFormat: String) {
        self.projects = projects
        self.labels = labels
        self.today = today
        self.dateFormat = dateFormat
    }

    /// The same reading the task gets when it's added, so what's highlighted is what's saved.
    public func preview(_ text: String) -> QuickAddResult {
        parseQuickAddPreview(text, today: today.iso, projectNames: projects, labelNames: labels, dateFormat: dateFormat)
    }
}

/// What quick add has so far: the text, and the choices tapped for it. A choice takes the phrases of
/// its kind out of the text, and a phrase typed after a choice replaces it, so the two never disagree.
public struct QuickAddInput: Equatable, Sendable {
    public private(set) var text: String
    /// Where the cursor is, in UTF-16 units as the text view counts them.
    public private(set) var cursor: Int
    public private(set) var picks: QuickAddPicks

    public init(text: String = "", cursor: Int? = nil, picks: QuickAddPicks = QuickAddPicks()) {
        self.text = text
        self.cursor = cursor ?? text.utf16.count
        self.picks = picks
    }

    public mutating func type(_ context: QuickAddContext, _ new: String, cursor: Int? = nil) {
        if new != text {
            picks = picks.without(typedKinds(before: context.preview(text).tokens, after: context.preview(new).tokens))
            text = new
        }
        self.cursor = min(cursor ?? new.utf16.count, new.utf16.count)
    }

    /// The cursor moved without the text changing.
    public mutating func moveCursor(to offset: Int) { cursor = min(max(0, offset), text.utf16.count) }

    public mutating func pick(_ context: QuickAddContext, _ kinds: Set<TokenKind>, _ change: (inout QuickAddPicks) -> Void) {
        (text, cursor) = removing(context.preview(text).tokens.filter { kinds.contains($0.kind) }, from: text, cursor: cursor)
        change(&picks)
    }

    /// Why the task can't be added yet. It's the title that's limited, so what quick add reads out of the text doesn't count.
    public func problem(_ context: QuickAddContext) -> String? { tooLong(context.preview(text).parsed.content, limit: MaxLength.title) }

    public func ready(_ context: QuickAddContext) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && problem(context) == nil
    }

    /// What to add, and the start of the next task. The place stays for it; the rest was this task's own.
    public mutating func submit(_ context: QuickAddContext) -> (text: String, picks: QuickAddPicks)? {
        guard ready(context) else { return nil }
        let added = (text: text.trimmingCharacters(in: .whitespacesAndNewlines), picks: picks)
        text = ""
        cursor = 0
        picks = QuickAddPicks(projectId: picks.projectId, sectionId: picks.sectionId)
        return added
    }
}

/// The kinds of phrase in [after] that [before] didn't have, so typed just now.
public func typedKinds(before: [QuickAddToken], after: [QuickAddToken]) -> Set<TokenKind> {
    Set(after.filter { new in !before.contains { $0.kind == new.kind && $0.value == new.value } }.map(\.kind))
}

public extension QuickAddPicks {
    /// These picks without the ones that typing [kinds] replaces. Labels and reminders add up instead.
    func without(_ kinds: Set<TokenKind>) -> QuickAddPicks {
        if kinds.isEmpty { return self }
        var out = self
        if kinds.contains(.priority) { out.edit.priority = nil }
        if kinds.contains(.date) { out.edit.dueDate = nil }
        if kinds.contains(.time) { out.edit.dueTime = nil }
        if kinds.contains(.deadline) { out.edit.deadlineDate = nil }
        if kinds.contains(.duration) { out.edit.durationMinutes = nil }
        if kinds.contains(.recurrence) { out.edit.recurrence = nil }
        if kinds.contains(.project) {
            out.projectId = nil
            out.sectionId = nil
        }
        return out
    }
}

public extension TaskEdit {
    /// The kinds of phrase that type what this edit sets, which a tapped choice takes out of the text.
    var kinds: Set<TokenKind> {
        var out = Set<TokenKind>()
        if priority != nil { out.insert(.priority) }
        if dueDate != nil { out.insert(.date) }
        if dueTime != nil { out.insert(.time) }
        if deadlineDate != nil { out.insert(.deadline) }
        if durationMinutes != nil { out.insert(.duration) }
        if recurrence != nil { out.insert(.recurrence) }
        return out
    }
}

/// [text] without the phrases of [tokens], each with the space before it (or after it, at the start).
/// The cursor keeps its place. Offsets count UTF-16 units, as the tokens do.
public func removing(_ tokens: [QuickAddToken], from text: String, cursor: Int) -> (text: String, cursor: Int) {
    if tokens.isEmpty { return (text, cursor) }
    var units = Array(text.utf16)
    var cursor = cursor
    func isSpace(_ index: Int) -> Bool {
        Unicode.Scalar(units[index]).map { Character($0).isWhitespace } ?? false
    }
    for token in tokens.sorted(by: { $0.start > $1.start }) where token.start >= 0 && token.end <= units.count && token.start < token.end {
        let before = token.start > 0 && isSpace(token.start - 1)
        let start = before ? token.start - 1 : token.start
        let end = !before && token.end < units.count && isSpace(token.end) ? token.end + 1 : token.end
        units.removeSubrange(start..<end)
        if cursor > start { cursor -= min(cursor, end) - start }
    }
    return (String(decoding: units, as: UTF16.self), cursor)
}
