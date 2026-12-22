import XCTest
@testable import mDone

/// #337: the app always opened on the Inbox (Today on the Mac).
final class StartupViewPreferenceTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suiteName = "StartupViewPreferenceTests"

    private let work = Project(id: 3, title: "Work")
    private let home = Project(id: 9, title: "Home")
    private let filter = Project(id: -2, title: "My Open Tasks")

    override func setUp() {
        super.setUp()
        UserDefaults().removePersistentDomain(forName: suiteName)
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    // MARK: - Stored value

    func testUnsetKeepsTheOldStartScreen() {
        #if os(iOS)
        XCTAssertEqual(StartupViewPreference.current(defaults: defaults), .inbox)
        #else
        XCTAssertEqual(StartupViewPreference.current(defaults: defaults), .today)
        #endif
    }

    func testEveryChoiceSurvivesStorage() {
        for view in StartupView.screens + [.project(work.id), .project(filter.id)] {
            defaults.set(view.storageValue, forKey: StartupViewPreference.storageKey)
            XCTAssertEqual(StartupViewPreference.current(defaults: defaults), view)
        }
    }

    func testStandardAndFallbackAreOfferedOnThisPlatform() {
        XCTAssertTrue(StartupView.screens.contains(.standard))
        XCTAssertTrue(StartupView.screens.contains(.missingProjectFallback))
    }

    func testUnknownValuesReadAsUnset() {
        #if os(iOS)
        let otherPlatform = "today"
        #else
        let otherPlatform = "projects"
        #endif
        for value in ["", "somethingNew", "project:", "project:abc", "project:0", otherPlatform] {
            defaults.set(value, forKey: StartupViewPreference.storageKey)
            XCTAssertEqual(StartupViewPreference.current(defaults: defaults), .standard, value)
        }
    }

    // MARK: - Settings picker

    func testPickerShowsTheStoredProject() {
        let shown = StartupViewPreference.displayed(stored: "project:3", projects: [work, home])
        XCTAssertEqual(shown, .project(work.id))
    }

    func testPickerShowsTheFallbackForAMissingProject() {
        let shown = StartupViewPreference.displayed(stored: "project:42", projects: [work, home])
        XCTAssertEqual(shown, .missingProjectFallback)
    }

    // MARK: - Opening the project

    func testOpensAKnownProjectOnlyOnce() {
        var opener = StartupProjectOpener(projectId: home.id)
        XCTAssertEqual(opener.takeProject(from: [work, home])?.id, home.id)
        // Going back to the project list must not open it again.
        XCTAssertNil(opener.takeProject(from: [work, home]))
    }

    func testWaitsUntilTheProjectIsLoaded() {
        var opener = StartupProjectOpener(projectId: home.id)
        XCTAssertNil(opener.takeProject(from: []))
        XCTAssertEqual(opener.takeProject(from: [work, home])?.id, home.id)
    }

    func testOpensASavedFilter() {
        var opener = StartupProjectOpener(projectId: filter.id)
        XCTAssertEqual(opener.takeProject(from: [work, filter])?.id, filter.id)
    }

    func testCancelledOpenerOpensNothing() {
        var opener = StartupProjectOpener(projectId: home.id)
        opener.cancel()
        XCTAssertNil(opener.takeProject(from: [home]))
    }

    func testNoticesTheOpenedProjectIsGone() {
        var opener = StartupProjectOpener(projectId: home.id)
        _ = opener.takeProject(from: [work, home])
        XCTAssertTrue(opener.isGone(home, from: [work]))
        XCTAssertFalse(opener.isGone(home, from: [work, home]))
        // An empty list means nothing was loaded, not that all are deleted.
        XCTAssertFalse(opener.isGone(home, from: []))
    }

    func testAProjectTheUserOpenedIsNotTheStartupProject() {
        var opener = StartupProjectOpener(projectId: home.id)
        _ = opener.takeProject(from: [work, home])
        XCTAssertFalse(opener.isGone(work, from: [home]))
        XCTAssertFalse(opener.isGone(nil, from: [work]))
    }

    /// A widget's list must never be closed as a startup project that is gone,
    /// even when it shows the same project.
    func testAWidgetListIsNotTheStartupProject() {
        var opener = StartupProjectOpener(projectId: home.id)
        _ = opener.takeProject(from: [work, home])
        let source = WidgetListSource(scope: "s", kind: .project, itemID: home.id, title: home.title, viewID: 1)

        XCTAssertFalse(opener.isGone(ProjectsRoute.widgetList(source).project, from: [work]))
        XCTAssertTrue(opener.isGone(ProjectsRoute.project(home).project, from: [work]))
    }

    // MARK: - Picking up the refreshed project

    /// The cache does not store a project's views, so the copy opened at
    /// launch has none until the refresh.
    @MainActor
    func testLatestPicksUpViewsFromTheRefresh() {
        let state = AppState()
        XCTAssertNil(state.latest(work).listViewId)

        var refreshed = work
        refreshed.views = [ProjectView(id: 12, title: "List", projectId: 3, viewKind: "list")]
        state.projects = [refreshed]

        XCTAssertEqual(state.latest(work).listViewId, 12)
        XCTAssertNotEqual(ProjectLoadKey(work), ProjectLoadKey(state.latest(work)))
    }

    @MainActor
    func testLatestKeepsKnownViews() {
        let state = AppState()
        var opened = work
        opened.views = [ProjectView(id: 12, title: "List", projectId: 3, viewKind: "list")]
        state.projects = [work]
        XCTAssertEqual(state.latest(opened).listViewId, 12)
    }
}
