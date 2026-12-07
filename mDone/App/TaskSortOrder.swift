import Foundation

/// How a task list is ordered. `manual` shows the order stored on the server
/// (Vikunja keeps a position per task per view) and is the only mode in which
/// rows can be dragged: in any other mode a drag would be re-sorted away the
/// moment it landed, which is what issue #183 reported. The same rule as
/// Vikunja's own list view, which only enables drag when sorted "Manually".
enum TaskSortOrder: String, CaseIterable, Identifiable {
    case manual
    case dueDate
    case priority
    case title
    /// When the task was ticked off, newest first (#322). Mostly useful with
    /// the Completed filter on, to find a task finished by mistake.
    case doneDate

    var id: String {
        rawValue
    }

    var label: String {
        switch self {
        case .manual: String(localized: "Manual")
        case .dueDate: String(localized: "Due Date")
        case .priority: String(localized: "Priority")
        case .title: String(localized: "Title")
        case .doneDate: String(localized: "Completed Date")
        }
    }

    /// The direction a fresh pick of this order starts in. Completed date
    /// starts newest first, since the task you want is the one you just
    /// finished; every other order starts ascending.
    var defaultAscending: Bool {
        self != .doneDate
    }

    /// Manual order has no ascending/descending: it is whatever the user
    /// dragged it into.
    var supportsDirection: Bool {
        self != .manual
    }

    /// Orders `tasks`. Manual returns the input untouched, so callers pass the
    /// list in server (position) order.
    func apply(to tasks: [VTask], ascending: Bool = true) -> [VTask] {
        switch self {
        case .manual:
            tasks
        case .doneDate:
            // Only finished tasks have a completion date. The rest keep to
            // the bottom in either direction, in due date order, so the
            // order still means something in a list of open tasks.
            completedFirst(tasks, ascending: ascending)
        case .dueDate, .priority, .title:
            // Descending swaps the operands rather than negating the result,
            // so equal elements still compare `false` both ways and the
            // comparator stays a strict weak ordering.
            tasks.sorted { a, b in
                ascending ? precedes(a, b) : precedes(b, a)
            }
        }
    }

    /// Whether `a` sorts before `b` in this order's ascending direction.
    private func precedes(_ a: VTask, _ b: VTask) -> Bool {
        switch self {
        case .dueDate:
            (a.effectiveDueDate ?? .distantFuture) < (b.effectiveDueDate ?? .distantFuture)
        case .priority:
            a.priority > b.priority
        case .title:
            a.title.localizedCompare(b.title) == .orderedAscending
        case .doneDate:
            (a.completedAt ?? .distantPast) < (b.completedAt ?? .distantPast)
        case .manual:
            false
        }
    }

    private func completedFirst(_ tasks: [VTask], ascending: Bool) -> [VTask] {
        var completed: [VTask] = []
        var open: [VTask] = []
        for task in tasks {
            if task.completedAt == nil {
                open.append(task)
            } else {
                completed.append(task)
            }
        }
        let sortedCompleted = completed.sorted { a, b in
            ascending ? precedes(a, b) : precedes(b, a)
        }
        return sortedCompleted + TaskSortOrder.dueDate.apply(to: open)
    }
}

/// Which list a sort preference belongs to. The Inbox is one cross-project
/// list; each project has its own so a project you order by hand stays that
/// way while the rest keep sorting by date.
enum TaskSortScope: Hashable {
    case inbox
    case project(Int64)

    var storageKey: String {
        switch self {
        case .inbox: "taskSort.inbox"
        case let .project(id): "taskSort.project.\(id)"
        }
    }

    /// Manual order only exists inside a project: the Inbox sections are
    /// defined by date and span every project, so a position written there
    /// could never be shown.
    var allowsManual: Bool {
        if case .project = self {
            return true
        }
        return false
    }

    var availableOrders: [TaskSortOrder] {
        TaskSortOrder.allCases.filter { allowsManual || $0 != .manual }
    }
}

/// A sort choice for one list, persisted in `UserDefaults` under the scope's key.
struct TaskSortPreference: Equatable {
    var order: TaskSortOrder
    var ascending: Bool

    /// Due date first, which is what every list showed before manual order
    /// existed, so nobody's list changes on upgrade.
    static let `default` = TaskSortPreference(order: .dueDate, ascending: true)

    /// The result of tapping `order` in the sort menu: picking the current
    /// order again flips the direction, picking another starts it in that
    /// order's default direction (ascending for all but completed date).
    func selecting(_ newOrder: TaskSortOrder) -> TaskSortPreference {
        if newOrder == order, newOrder.supportsDirection {
            return TaskSortPreference(order: order, ascending: !ascending)
        }
        return TaskSortPreference(order: newOrder, ascending: newOrder.defaultAscending)
    }

    func apply(to tasks: [VTask]) -> [VTask] {
        order.apply(to: tasks, ascending: ascending)
    }

    // MARK: Persistence

    /// Stored as `"<order>:<asc|desc>"`, one string per scope.
    var storedValue: String {
        "\(order.rawValue):\(ascending ? "asc" : "desc")"
    }

    init(order: TaskSortOrder, ascending: Bool) {
        self.order = order
        self.ascending = ascending
    }

    /// `nil` for anything that isn't a value `storedValue` produced.
    init?(storedValue: String) {
        let parts = storedValue.split(separator: ":", maxSplits: 1).map(String.init)
        guard let order = TaskSortOrder(rawValue: parts.first ?? "") else { return nil }
        let ascending: Bool
        switch parts.count < 2 ? "asc" : parts[1] {
        case "asc": ascending = true
        case "desc": ascending = false
        default: return nil
        }
        self.init(order: order, ascending: ascending)
    }

    static func load(for scope: TaskSortScope, defaults: UserDefaults = .standard) -> TaskSortPreference {
        guard let stored = defaults.string(forKey: scope.storageKey),
              let preference = TaskSortPreference(storedValue: stored),
              scope.allowsManual || preference.order != .manual
        else { return .default }
        return preference
    }

    func save(for scope: TaskSortScope, defaults: UserDefaults = .standard) {
        defaults.set(storedValue, forKey: scope.storageKey)
    }
}
