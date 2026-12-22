import Foundation

/// A screen pushed in the Projects tab: a project, or the list a Task List
/// widget opens. One type for both keeps the path readable, which a
/// `NavigationPath` is not, so the app can tell whether the project it started
/// on is still the one open.
enum ProjectsRoute: Hashable {
    case project(Project)
    case widgetList(WidgetListSource)

    /// The project opened directly, not through a widget.
    var project: Project? {
        if case let .project(project) = self {
            return project
        }
        return nil
    }
}
