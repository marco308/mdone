import XCTest
@testable import mDone

/// Which view a project opens in (#184): the default from Settings, the
/// per-project choice that overrides it, and what happens to values we did
/// not write.
final class ProjectViewPreferenceTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suiteName = "ProjectViewPreferenceTests"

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

    // MARK: - Defaults

    func testNothingStoredOpensTheList() {
        XCTAssertEqual(ProjectViewPreference.defaultMode(defaults: defaults), .list)
        XCTAssertEqual(ProjectViewPreference.mode(for: 7, defaults: defaults), .list)
    }

    func testDefaultAppliesToEveryProjectWithoutAChoice() {
        defaults.set(ProjectViewMode.board.rawValue, forKey: ProjectViewPreference.defaultStorageKey)

        XCTAssertEqual(ProjectViewPreference.defaultMode(defaults: defaults), .board)
        XCTAssertEqual(ProjectViewPreference.mode(for: 7, defaults: defaults), .board)
        XCTAssertEqual(ProjectViewPreference.mode(for: 8, defaults: defaults), .board)
    }

    // MARK: - Per project

    func testSavedChoiceIsRememberedForThatProjectAlone() {
        ProjectViewPreference.save(.board, for: 7, defaults: defaults)

        XCTAssertEqual(ProjectViewPreference.mode(for: 7, defaults: defaults), .board)
        XCTAssertEqual(ProjectViewPreference.mode(for: 8, defaults: defaults), .list)
    }

    func testProjectChoiceOverridesTheDefault() {
        defaults.set(ProjectViewMode.board.rawValue, forKey: ProjectViewPreference.defaultStorageKey)
        ProjectViewPreference.save(.list, for: 7, defaults: defaults)

        XCTAssertEqual(ProjectViewPreference.mode(for: 7, defaults: defaults), .list)
        XCTAssertEqual(ProjectViewPreference.mode(for: 8, defaults: defaults), .board)
    }

    func testClearingPutsTheProjectBackOnTheDefault() {
        defaults.set(ProjectViewMode.board.rawValue, forKey: ProjectViewPreference.defaultStorageKey)
        ProjectViewPreference.save(.list, for: 7, defaults: defaults)
        ProjectViewPreference.clear(for: 7, defaults: defaults)

        XCTAssertEqual(ProjectViewPreference.mode(for: 7, defaults: defaults), .board)
    }

    func testEachProjectGetsItsOwnKey() {
        XCTAssertNotEqual(
            ProjectViewPreference.projectStorageKey(for: 7),
            ProjectViewPreference.projectStorageKey(for: 8)
        )
        XCTAssertNotEqual(ProjectViewPreference.projectStorageKey(for: 7), ProjectViewPreference.defaultStorageKey)
    }

    // MARK: - Unrecognised values

    func testUnrecognisedStoredValuesFallBack() {
        defaults.set("gantt", forKey: ProjectViewPreference.defaultStorageKey)
        XCTAssertEqual(ProjectViewPreference.defaultMode(defaults: defaults), .list)

        defaults.set(ProjectViewMode.board.rawValue, forKey: ProjectViewPreference.defaultStorageKey)
        defaults.set("gantt", forKey: ProjectViewPreference.projectStorageKey(for: 7))
        XCTAssertEqual(ProjectViewPreference.mode(for: 7, defaults: defaults), .board)
    }

    // MARK: - Mode

    func testEveryModeHasALabelAndAStableRawValue() {
        XCTAssertEqual(ProjectViewMode.allCases.map(\.rawValue), ["list", "board"])
        for mode in ProjectViewMode.allCases {
            XCTAssertFalse(mode.label.isEmpty)
            XCTAssertEqual(mode.id, mode.rawValue)
        }
    }

    // MARK: - Board availability (#330, #331)

    private func project(id: Int64 = 7, kanban: Bool = true, archived: Bool? = nil) -> Project {
        var views = [ProjectView(id: 100, title: "List", projectId: id, viewKind: "list")]
        if kanban {
            views.append(ProjectView(id: 101, title: "Kanban", projectId: id, viewKind: "kanban"))
        }
        return Project(id: id, title: "Work", isArchived: archived, views: views)
    }

    func testBoardOfferedForAProjectWithAKanbanView() {
        XCTAssertTrue(ProjectViewPreference.boardAvailable(for: project()))
        XCTAssertTrue(ProjectViewPreference.boardAvailable(for: project(archived: false)))
    }

    func testNoBoardWithoutAKanbanViewOrProject() {
        XCTAssertFalse(ProjectViewPreference.boardAvailable(for: project(kanban: false)))
        XCTAssertFalse(ProjectViewPreference.boardAvailable(for: nil))
        // Views not loaded yet: nothing says there is a board to draw.
        XCTAssertFalse(ProjectViewPreference.boardAvailable(for: Project(id: 7, title: "Work")))
    }

    func testNoBoardForReadOnlyOrArchivedProjects() {
        XCTAssertFalse(ProjectViewPreference.boardAvailable(for: project(), readOnly: true))
        XCTAssertFalse(ProjectViewPreference.boardAvailable(for: project(archived: true)))
    }

    /// Saved filters (negative ids) get a board on iOS when the server gives
    /// them a Kanban view, so the Mac offers one too.
    func testSavedFilterWithAKanbanViewGetsABoard() {
        XCTAssertTrue(ProjectViewPreference.boardAvailable(for: project(id: -2)))
    }

    // MARK: - Displayed mode

    func testDisplayedModeFollowsTheRememberedChoiceThenTheDefault() {
        XCTAssertEqual(ProjectViewPreference.displayedMode(for: project(), defaults: defaults), .list)

        defaults.set(ProjectViewMode.board.rawValue, forKey: ProjectViewPreference.defaultStorageKey)
        XCTAssertEqual(ProjectViewPreference.displayedMode(for: project(), defaults: defaults), .board)

        ProjectViewPreference.save(.list, for: 7, defaults: defaults)
        XCTAssertEqual(ProjectViewPreference.displayedMode(for: project(), defaults: defaults), .list)
    }

    func testOverrideWinsOverWhatIsStored() {
        ProjectViewPreference.save(.list, for: 7, defaults: defaults)
        XCTAssertEqual(
            ProjectViewPreference.displayedMode(for: project(), override: .board, defaults: defaults),
            .board
        )
        ProjectViewPreference.save(.board, for: 7, defaults: defaults)
        XCTAssertEqual(
            ProjectViewPreference.displayedMode(for: project(), override: .list, defaults: defaults),
            .list
        )
    }

    func testDisplayedModeIsTheListWhereNoBoardCanBeDrawn() {
        defaults.set(ProjectViewMode.board.rawValue, forKey: ProjectViewPreference.defaultStorageKey)
        ProjectViewPreference.save(.board, for: 7, defaults: defaults)

        XCTAssertEqual(ProjectViewPreference.displayedMode(for: project(kanban: false), defaults: defaults), .list)
        XCTAssertEqual(
            ProjectViewPreference.displayedMode(for: project(), readOnly: true, override: .board, defaults: defaults),
            .list
        )
        XCTAssertEqual(ProjectViewPreference.displayedMode(for: project(archived: true), defaults: defaults), .list)
        XCTAssertEqual(ProjectViewPreference.displayedMode(for: nil, override: .board, defaults: defaults), .list)
    }
}
