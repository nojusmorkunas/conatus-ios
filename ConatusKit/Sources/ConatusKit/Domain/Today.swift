import Foundation

public struct TodayGroups: Equatable, Sendable {
    public var overdue: [TaskEntity]
    public var today: [TaskEntity]
}

/// Timed tasks in time order, then the rest by priority, then by their order in the project.
private func byTime(_ a: TaskEntity, _ b: TaskEntity) -> Bool {
    if (a.dueTime == nil) != (b.dueTime == nil) { return a.dueTime != nil }
    if let x = a.dueTime, let y = b.dueTime, x != y { return x < y }
    if a.priority != b.priority { return a.priority < b.priority }
    return a.order < b.order
}

/// Splits open, dated tasks into overdue and due today. Overdue runs oldest first; both groups put
/// timed tasks in time order, then the rest by priority, then by their order in the project.
/// [keep] holds tasks completed in this visit that should stay in place, struck through (Compact).
public func groupToday(_ tasks: [TaskEntity], today: LocalDate, keep: Set<String> = []) -> TodayGroups {
    let dated = tasks
        .filter { !$0.isCompleted || keep.contains($0.id) }
        .compactMap { task in task.dueDate.flatMap(LocalDate.init(iso:)).map { (task, $0) } }
    let overdue = dated
        .filter { $0.1 < today }
        .stableSorted { a, b in a.1 != b.1 ? a.1 < b.1 : byTime(a.0, b.0) }
        .map(\.0)
    let dueToday = dated.filter { $0.1 == today }.map(\.0).stableSorted(by: byTime)
    return TodayGroups(overdue: overdue, today: dueToday)
}

/// Today in the user's Conatus time zone, which can differ from the phone's. An unknown or
/// missing zone falls back to the phone's.
public func todayIn(_ timezone: String?, now: Date = Date()) -> LocalDate {
    LocalDate.today(in: zoneOf(timezone), now: now)
}

/// The account's time zone, or the phone's when there's none or iOS doesn't know it.
public func zoneOf(_ timezone: String?) -> TimeZone { timezone.flatMap(TimeZone.init(identifier:)) ?? .current }
