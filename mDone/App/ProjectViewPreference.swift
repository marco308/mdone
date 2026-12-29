import Foundation

/// The two ways a project's tasks can be shown. Boards exist only for
/// projects the server gives a Kanban view, so `board` falls back to the list
/// wherever a board cannot be drawn.
enum ProjectViewMode: String, CaseIterable, Identifiable {
    case list
    case board

    var id: String {
        rawValue
    }

    var label: String {
        switch self {
        case .list: String(localized: "List")
        case .board: String(localized: "Board")
        }
    }
}

/// Which view each project opens in.
///
/// Two levels, the same shape as `TaskSortPreference`: a per-project choice,
/// written whenever the board toggle in a project's toolbar is tapped, and a
/// default from Settings for every project that has no choice of its own.
/// Issue #184: the board used to reset to the list on every open, so anyone
/// who works on a board had to switch again each time they opened a project.
enum ProjectViewPreference {
    static let defaultStorageKey = "projectView.default"

    /// The list, which is what every project showed before this setting
    /// existed, so nobody's projects open differently on upgrade.
    static let fallback = ProjectViewMode.list

    static func projectStorageKey(for projectId: Int64) -> String {
        "projectView.project.\(projectId)"
    }

    /// The view projects open in when they have no remembered choice.
    static func defaultMode(defaults: UserDefaults = .standard) -> ProjectViewMode {
        mode(forKey: defaultStorageKey, defaults: defaults) ?? fallback
    }

    /// The view `projectId` should open in: its own remembered choice, else
    /// the default from Settings.
    static func mode(for projectId: Int64, defaults: UserDefaults = .standard) -> ProjectViewMode {
        mode(forKey: projectStorageKey(for: projectId), defaults: defaults) ?? defaultMode(defaults: defaults)
    }

    /// Remembers `mode` for `projectId`. Written on every toggle, so a project
    /// switched back to the list stays on the list even when the default is
    /// the board.
    static func save(_ mode: ProjectViewMode, for projectId: Int64, defaults: UserDefaults = .standard) {
        defaults.set(mode.rawValue, forKey: projectStorageKey(for: projectId))
    }

    /// Drops `projectId`'s remembered choice, putting it back on the default.
    static func clear(for projectId: Int64, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: projectStorageKey(for: projectId))
    }

    /// Whether `project` can be shown as a board at all: a real or saved
    /// filter project with a Kanban view on the server, shown somewhere it
    /// can be edited. Archived projects are read only, so they keep the list.
    /// Shared by the iOS project screen and the Mac content column (#330).
    static func boardAvailable(for project: Project?, readOnly: Bool = false) -> Bool {
        guard let project, !readOnly, project.isArchived != true else { return false }
        return project.kanbanViewId != nil
    }

    /// The view to draw for `project`: `override` (this visit's toggle) when
    /// there is one, else the remembered choice, else the Settings default.
    /// Always the list where no board can be drawn, whatever is stored.
    static func displayedMode(
        for project: Project?,
        readOnly: Bool = false,
        override: ProjectViewMode? = nil,
        defaults: UserDefaults = .standard
    ) -> ProjectViewMode {
        guard let project, boardAvailable(for: project, readOnly: readOnly) else { return .list }
        return override ?? mode(for: project.id, defaults: defaults)
    }

    /// `nil` for a missing key and for anything that isn't a mode we wrote,
    /// so a stored value from a future version falls back rather than crashing.
    private static func mode(forKey key: String, defaults: UserDefaults) -> ProjectViewMode? {
        guard let stored = defaults.string(forKey: key) else { return nil }
        return ProjectViewMode(rawValue: stored)
    }
}
