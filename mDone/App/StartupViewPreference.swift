import Foundation

/// The screen mDone opens on when it starts (#337).
///
/// iPhone and iPad have tabs, the Mac has a sidebar, so each platform offers
/// its own screens. Any project can be picked on both.
enum StartupView: Hashable {
    case inbox
    case today
    case thisWeek
    case upcoming
    case projects
    case calendar
    case project(Int64)

    private static let projectPrefix = "project:"

    /// The screens to choose from on this platform, besides the projects.
    static var screens: [StartupView] {
        #if os(iOS)
        [.inbox, .projects, .calendar]
        #else
        [.today, .inbox, .thisWeek, .upcoming, .calendar]
        #endif
    }

    /// Where the app opened before this setting existed, so nothing changes
    /// for anyone who leaves it alone.
    static var standard: StartupView {
        #if os(iOS)
        .inbox
        #else
        .today
        #endif
    }

    /// Where to go when the picked project no longer exists.
    static var missingProjectFallback: StartupView {
        #if os(iOS)
        .projects
        #else
        standard
        #endif
    }

    /// `nil` for anything this platform cannot open on, so a value written by
    /// a later version reads as unset.
    init?(storageValue: String) {
        if storageValue.hasPrefix(Self.projectPrefix) {
            guard let id = Int64(storageValue.dropFirst(Self.projectPrefix.count)), id != 0 else { return nil }
            self = .project(id)
        } else if let screen = Self.screens.first(where: { $0.storageValue == storageValue }) {
            self = screen
        } else {
            return nil
        }
    }

    var storageValue: String {
        switch self {
        case .inbox: "inbox"
        case .today: "today"
        case .thisWeek: "thisWeek"
        case .upcoming: "upcoming"
        case .projects: "projects"
        case .calendar: "calendar"
        case let .project(id): "\(Self.projectPrefix)\(id)"
        }
    }

    /// The screen's name. A project's own title comes from the project.
    var label: String {
        switch self {
        case .inbox: String(localized: "Inbox")
        case .today: String(localized: "Today")
        case .thisWeek: String(localized: "This Week")
        case .upcoming: String(localized: "Upcoming")
        case .projects: String(localized: "Projects")
        case .calendar: String(localized: "Calendar")
        case .project: String(localized: "Project")
        }
    }

    var projectId: Int64? {
        if case let .project(id) = self {
            return id
        }
        return nil
    }
}

enum StartupViewPreference {
    static let storageKey = "startupView"

    static func current(defaults: UserDefaults = .standard) -> StartupView {
        defaults.string(forKey: storageKey).flatMap(StartupView.init(storageValue:)) ?? .standard
    }

    /// What the Settings picker shows for `stored`: a project that has been
    /// deleted or archived shows as the screen the app opens on instead.
    static func displayed(stored: String, projects: [Project]) -> StartupView {
        let view = StartupView(storageValue: stored) ?? .standard
        guard let id = view.projectId, !projects.contains(where: { $0.id == id }) else { return view }
        return .missingProjectFallback
    }
}

/// Opens the startup project, once per launch.
///
/// The project usually comes from the on-device cache straight away. On a
/// first launch it is only known after the first refresh, and a cached one may
/// turn out to have been deleted, so both cases are settled after that refresh.
struct StartupProjectOpener {
    /// The project still to be opened.
    private(set) var pendingId: Int64?
    /// The project this launch opened on.
    private(set) var openedId: Int64?

    init(projectId: Int64?) {
        pendingId = projectId
    }

    /// The startup project if it is known and has not been opened yet. Marks
    /// it as opened, so going back from it does not open it again.
    mutating func takeProject(from projects: [Project]) -> Project? {
        guard let pendingId, let project = projects.first(where: { $0.id == pendingId }) else { return nil }
        self.pendingId = nil
        openedId = project.id
        return project
    }

    /// A link opened `project` instead (#336). It counts as the one the app
    /// opened on, so it is left too if the first refresh shows it is gone.
    mutating func replace(with project: Project) {
        pendingId = nil
        openedId = project.id
    }

    /// Stops trying: the user went elsewhere, or the project does not exist.
    mutating func cancel() {
        pendingId = nil
    }

    /// Whether `project` was opened at launch from the cache but the refreshed
    /// `projects` no longer has it. An empty list proves nothing.
    func isGone(_ project: Project?, from projects: [Project]) -> Bool {
        guard let project, project.id == openedId, !projects.isEmpty else { return false }
        return !projects.contains(where: { $0.id == project.id })
    }
}
