import XCTest
@testable import mDone

@MainActor
final class AppStateTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    /// Builds an `AppState` whose `TaskService` talks to `MockURLProtocol`,
    /// so tests can drive `undoLastCompletion()`'s network path deterministically.
    private func makeMockedAppState() async -> AppState {
        let client = MockURLProtocol.mockClient()
        await client.configure(serverURL: "https://mock.vikunja.io", token: "test-token")
        return AppState(taskService: TaskService(apiClient: client))
    }

    /// Builds an `AppState` whose `ProjectService` talks to `MockURLProtocol`,
    /// so project create/edit/archive/delete paths can be driven deterministically.
    private func makeProjectMockedAppState() async -> AppState {
        let client = MockURLProtocol.mockClient()
        await client.configure(serverURL: "https://mock.vikunja.io", token: "test-token")
        return AppState(projectService: ProjectService(apiClient: client))
    }

    // MARK: - Project Collapse State

    func testProjectsExpandedByDefault() async {
        UserDefaults.standard.removeObject(forKey: "collapsedProjectIDs")
        let appState = await makeProjectMockedAppState()
        XCTAssertTrue(appState.isProjectExpanded(42))
    }

    func testCollapseAndExpandProjectPersists() async {
        UserDefaults.standard.removeObject(forKey: "collapsedProjectIDs")
        let appState = await makeProjectMockedAppState()

        appState.setProjectExpanded(false, for: 42)
        XCTAssertFalse(appState.isProjectExpanded(42))
        XCTAssertTrue(appState.collapsedProjectIDs.contains(42))

        // A fresh AppState reads the persisted collapse set back.
        let reloaded = await makeProjectMockedAppState()
        XCTAssertFalse(reloaded.isProjectExpanded(42))

        appState.setProjectExpanded(true, for: 42)
        XCTAssertTrue(appState.isProjectExpanded(42))
        XCTAssertFalse(appState.collapsedProjectIDs.contains(42))
        UserDefaults.standard.removeObject(forKey: "collapsedProjectIDs")
    }

    // MARK: - Project Mutations

    func testCreateProjectAppendsToProjects() async {
        let appState = await makeProjectMockedAppState()
        MockURLProtocol.requestHandler = { request in
            let json = #"{"id": 100, "title": "New", "is_archived": false, "is_favorite": false}"#.data(using: .utf8)!
            return (MockURLProtocol.makeResponse(statusCode: 201, url: request.url), json)
        }

        await appState.createProject(title: "New")
        XCTAssertEqual(appState.projects.map(\.id), [100])
        XCTAssertEqual(appState.projects.first?.title, "New")
    }

    func testCreateProjectIgnoresBlankTitle() async {
        let appState = await makeProjectMockedAppState()
        MockURLProtocol.requestHandler = { request in
            XCTFail("Blank title must not hit the network")
            return (MockURLProtocol.makeResponse(statusCode: 201, url: request.url), Data())
        }

        await appState.createProject(title: "   ")
        XCTAssertTrue(appState.projects.isEmpty)
        XCTAssertTrue(MockURLProtocol.capturedRequests.isEmpty)
    }

    func testUpdateProjectReplacesInPlace() async {
        let appState = await makeProjectMockedAppState()
        appState.projects = [Project(id: 5, title: "Old", isArchived: false, isFavorite: false)]
        MockURLProtocol.requestHandler = { request in
            let json = #"{"id": 5, "title": "Updated", "is_archived": false, "is_favorite": true}"#.data(using: .utf8)!
            return (MockURLProtocol.makeResponse(statusCode: 200, url: request.url), json)
        }

        await appState.updateProject(
            appState.projects[0], title: "Updated", description: "", hexColor: "", isFavorite: true,
            parentProjectId: nil
        )
        XCTAssertEqual(appState.projects.count, 1)
        XCTAssertEqual(appState.projects.first?.title, "Updated")
        XCTAssertEqual(appState.projects.first?.isFavorite, true)
    }

    func testCreateProjectUnderParentSendsParentId() async {
        let appState = await makeProjectMockedAppState()
        var capturedBody: [String: Any]?
        MockURLProtocol.requestHandler = { request in
            capturedBody = request.decodedJSONBody
            let json = #"{"id": 200, "title": "Child", "parent_project_id": 10}"#.data(using: .utf8)!
            return (MockURLProtocol.makeResponse(statusCode: 201, url: request.url), json)
        }

        await appState.createProject(title: "Child", parentProjectId: 10)
        XCTAssertEqual(capturedBody?["parent_project_id"] as? Int, 10)
        XCTAssertEqual(appState.projects.first?.parentProjectId, 10)
    }

    func testMoveProjectSendsNewParentAndNestsLocally() async {
        let appState = await makeProjectMockedAppState()
        appState.projects = [
            Project(id: 20, title: "Target"),
            Project(id: 5, title: "Mover", parentProjectId: nil),
        ]
        var capturedBody: [String: Any]?
        MockURLProtocol.requestHandler = { request in
            capturedBody = request.decodedJSONBody
            // Response omits parent_project_id; AppState must still trust intent.
            let json = #"{"id": 5, "title": "Mover", "is_archived": false}"#.data(using: .utf8)!
            return (MockURLProtocol.makeResponse(statusCode: 200, url: request.url), json)
        }

        await appState.moveProject(appState.projects[1], toParentId: 20)
        XCTAssertEqual(capturedBody?["parent_project_id"] as? Int, 20)
        XCTAssertEqual(appState.projects.first { $0.id == 5 }?.parentProjectId, 20)
    }

    func testMoveProjectToTopLevelSendsZero() async {
        let appState = await makeProjectMockedAppState()
        appState.projects = [Project(id: 5, title: "Mover", parentProjectId: 20)]
        var capturedBody: [String: Any]?
        MockURLProtocol.requestHandler = { request in
            capturedBody = request.decodedJSONBody
            let json = #"{"id": 5, "title": "Mover", "is_archived": false}"#.data(using: .utf8)!
            return (MockURLProtocol.makeResponse(statusCode: 200, url: request.url), json)
        }

        await appState.moveProject(appState.projects[0], toParentId: nil)
        XCTAssertEqual(capturedBody?["parent_project_id"] as? Int, 0)
        XCTAssertNil(appState.projects.first?.parentProjectId)
    }

    func testArchiveProjectMovesToArchivedList() async {
        let appState = await makeProjectMockedAppState()
        appState.projects = [Project(id: 8, title: "ToArchive", isArchived: false, isFavorite: false)]
        MockURLProtocol.requestHandler = { request in
            let json = #"{"id": 8, "title": "ToArchive", "is_archived": true, "is_favorite": false}"#
                .data(using: .utf8)!
            return (MockURLProtocol.makeResponse(statusCode: 200, url: request.url), json)
        }

        await appState.archiveProject(appState.projects[0])
        XCTAssertTrue(appState.projects.isEmpty, "Archived project should leave the active list")
        XCTAssertEqual(appState.archivedProjects.map(\.id), [8])
    }

    func testUnarchiveProjectMovesToActiveList() async {
        let appState = await makeProjectMockedAppState()
        appState.archivedProjects = [Project(id: 8, title: "Archived", isArchived: true, isFavorite: false)]
        // Server may echo is_archived inconsistently; AppState trusts the requested state.
        MockURLProtocol.requestHandler = { request in
            let json = #"{"id": 8, "title": "Archived", "is_archived": false, "is_favorite": false}"#
                .data(using: .utf8)!
            return (MockURLProtocol.makeResponse(statusCode: 200, url: request.url), json)
        }

        await appState.unarchiveProject(appState.archivedProjects[0])
        XCTAssertTrue(appState.archivedProjects.isEmpty)
        XCTAssertEqual(appState.projects.map(\.id), [8])
    }

    func testDeleteProjectRemovesProjectAndItsTasks() async {
        let appState = await makeProjectMockedAppState()
        appState.projects = [Project(id: 3, title: "Doomed", isArchived: false, isFavorite: false)]
        appState.tasks = [
            VTask(id: 1, title: "T1", done: false, priority: 0, projectId: 3),
            VTask(id: 2, title: "T2", done: false, priority: 0, projectId: 99),
        ]
        MockURLProtocol.requestHandler = { request in
            (MockURLProtocol.makeResponse(statusCode: 200, url: request.url), #"{"message":"ok"}"#.data(using: .utf8)!)
        }

        await appState.deleteProject(appState.projects[0])
        XCTAssertTrue(appState.projects.isEmpty)
        XCTAssertEqual(appState.tasks.map(\.id), [2], "Only the deleted project's tasks are removed locally")
    }

    func testDeleteProjectCascadesToDescendantSubprojects() async {
        let appState = await makeProjectMockedAppState()
        // 3 (parent) -> 4 (child) -> 5 (grandchild); 9 is unrelated.
        appState.projects = [
            Project(id: 3, title: "Parent"),
            Project(id: 4, title: "Child", parentProjectId: 3),
            Project(id: 5, title: "Grandchild", parentProjectId: 4),
            Project(id: 9, title: "Unrelated"),
        ]
        appState.tasks = [
            VTask(id: 1, title: "t-parent", done: false, priority: 0, projectId: 3),
            VTask(id: 2, title: "t-grandchild", done: false, priority: 0, projectId: 5),
            VTask(id: 3, title: "t-unrelated", done: false, priority: 0, projectId: 9),
        ]
        MockURLProtocol.requestHandler = { request in
            (MockURLProtocol.makeResponse(statusCode: 200, url: request.url), #"{"message":"ok"}"#.data(using: .utf8)!)
        }

        await appState.deleteProject(appState.projects[0]) // delete Parent (3)
        XCTAssertEqual(
            appState.projects.map(\.id).sorted(),
            [9],
            "Parent and all descendants are removed; unrelated kept"
        )
        XCTAssertEqual(appState.tasks.map(\.id).sorted(), [3], "Tasks of the parent and its descendants are removed")
    }

    func testDeleteProjectGuardsPseudoProject() async {
        let appState = await makeProjectMockedAppState()
        let pseudo = Project(id: -1, title: "Favorites")
        appState.projects = [pseudo]
        MockURLProtocol.requestHandler = { request in
            XCTFail("Pseudo-projects (id <= 0) must never hit the delete endpoint")
            return (MockURLProtocol.makeResponse(statusCode: 200, url: request.url), Data())
        }

        await appState.deleteProject(pseudo)
        XCTAssertEqual(appState.projects.count, 1, "Pseudo-project should remain")
        XCTAssertTrue(MockURLProtocol.capturedRequests.isEmpty)
    }

    func testFetchArchivedProjectsKeepsOnlyArchived() async {
        let appState = await makeProjectMockedAppState()
        MockURLProtocol.requestHandler = { request in
            // Vikunja returns active AND archived projects when include-archived is set.
            let json = """
            [
                {"id": 1, "title": "Active", "is_archived": false},
                {"id": 2, "title": "Archived", "is_archived": true}
            ]
            """.data(using: .utf8)!
            return (MockURLProtocol.makeResponse(statusCode: 200, url: request.url), MockURLProtocol.page(json))
        }

        await appState.fetchArchivedProjects()
        XCTAssertEqual(appState.archivedProjects.map(\.id), [2])
    }

    // MARK: - uniquedById

    func testUniquedByIdRemovesDuplicates() {
        let tasks = [
            VTask(id: 1, title: "First", done: false, priority: 0, projectId: 10),
            VTask(id: 2, title: "Second", done: false, priority: 0, projectId: 10),
            VTask(id: 1, title: "First (dup)", done: false, priority: 0, projectId: 10),
            VTask(id: 3, title: "Third", done: false, priority: 0, projectId: 10),
        ]

        let unique = AppState.uniquedById(tasks)

        XCTAssertEqual(unique.map(\.id), [1, 2, 3], "Should preserve order and keep the first occurrence")
        XCTAssertEqual(unique[0].title, "First", "Should keep the first occurrence, not a later duplicate")
    }

    func testUniquedByIdPreservesOrderWhenAllUnique() {
        let tasks = [
            VTask(id: 5, title: "A", done: false, priority: 0, projectId: 10),
            VTask(id: 3, title: "B", done: false, priority: 0, projectId: 10),
            VTask(id: 7, title: "C", done: false, priority: 0, projectId: 10),
        ]

        let unique = AppState.uniquedById(tasks)

        XCTAssertEqual(unique.map(\.id), [5, 3, 7])
    }

    func testUniquedByIdEmpty() {
        XCTAssertEqual(AppState.uniquedById([]).count, 0)
    }

    // MARK: - Calendar selection (#69)

    func testCalendarSelectionDidChangeBumpsFilterToken() async {
        let appState = AppState()
        let before = appState.calendarFilterToken
        await appState.calendarSelectionDidChange()
        XCTAssertNotEqual(
            appState.calendarFilterToken,
            before,
            "Toggling a calendar must change the token so calendar views re-query"
        )
    }

    func testCalendarSelectionTokenChangesEachCall() async {
        let appState = AppState()
        await appState.calendarSelectionDidChange()
        let first = appState.calendarFilterToken
        await appState.calendarSelectionDidChange()
        XCTAssertNotEqual(appState.calendarFilterToken, first)
    }

    // MARK: - tasksForProject with duplicate-cache regression (issue #54)

    /// Reproduces the crash that issue #54 reported. Before the fix, `tasksForProject`
    /// fed the cached task list (which can contain duplicate ids when Vikunja's
    /// view-tasks endpoint returns the same task more than once) into
    /// `Dictionary(uniqueKeysWithValues:)`, which traps with a `_MergeError` and
    /// brings down the whole UI.
    func testTasksForProjectDoesNotCrashWithDuplicateCache() {
        let projectId: Int64 = 99
        let appState = AppState()

        appState.tasks = [
            VTask(id: 1, title: "A", done: false, priority: 0, projectId: projectId),
            VTask(id: 2, title: "B", done: false, priority: 0, projectId: projectId),
            VTask(id: 3, title: "C", done: false, priority: 0, projectId: projectId),
        ]

        // Simulate the bad cache state Vikunja can produce: id 1 appears twice.
        appState.projectTaskCache[projectId] = [
            VTask(id: 1, title: "A", done: false, priority: 0, projectId: projectId),
            VTask(id: 2, title: "B", done: false, priority: 0, projectId: projectId),
            VTask(id: 3, title: "C", done: false, priority: 0, projectId: projectId),
            VTask(id: 1, title: "A (dup row)", done: false, priority: 0, projectId: projectId),
        ]

        // Before the fix this call traps. After the fix it returns the three tasks
        // ordered by their first appearance in the cache.
        let result = appState.tasksForProject(projectId)

        XCTAssertEqual(result.map(\.id), [1, 2, 3])
    }

    func testTasksForProjectOrdersFromCachePosition() {
        let projectId: Int64 = 42
        let appState = AppState()

        appState.tasks = [
            VTask(id: 10, title: "A", done: false, priority: 0, projectId: projectId),
            VTask(id: 20, title: "B", done: false, priority: 0, projectId: projectId),
            VTask(id: 30, title: "C", done: false, priority: 0, projectId: projectId),
        ]

        // Cache order is reversed compared to the canonical tasks array.
        appState.projectTaskCache[projectId] = [
            VTask(id: 30, title: "C", done: false, priority: 0, projectId: projectId),
            VTask(id: 20, title: "B", done: false, priority: 0, projectId: projectId),
            VTask(id: 10, title: "A", done: false, priority: 0, projectId: projectId),
        ]

        XCTAssertEqual(appState.tasksForProject(projectId).map(\.id), [30, 20, 10])
    }

    func testTasksForProjectExcludesDoneTasks() {
        let projectId: Int64 = 7
        let appState = AppState()

        appState.tasks = [
            VTask(id: 1, title: "Open", done: false, priority: 0, projectId: projectId),
            VTask(id: 2, title: "Done", done: true, priority: 0, projectId: projectId),
            VTask(id: 3, title: "Other project", done: false, priority: 0, projectId: 999),
        ]

        XCTAssertEqual(appState.tasksForProject(projectId).map(\.id), [1])
    }

    // MARK: - tasksForProject with virtual projects / saved filters (issue #209)

    /// Saved filters are exposed as virtual projects with negative IDs; the tasks they
    /// match keep their real, positive home project's `projectId`. Before the fix,
    /// `tasksForProject` filtered by `projectId == filterId`, which never matched, so
    /// the standard list view always showed nothing for a saved filter even though the
    /// view fetch had populated the cache correctly.
    func testTasksForProjectUsesCacheForVirtualProject() {
        let filterId: Int64 = -5
        let appState = AppState()

        appState.tasks = [
            VTask(id: 1, title: "Labeled A", done: false, priority: 0, projectId: 10),
            VTask(id: 2, title: "Labeled B", done: false, priority: 0, projectId: 20),
            VTask(id: 3, title: "Unrelated", done: false, priority: 0, projectId: 30),
        ]
        appState.projectTaskCache[filterId] = [
            VTask(id: 1, title: "Labeled A", done: false, priority: 0, projectId: 10),
            VTask(id: 2, title: "Labeled B", done: false, priority: 0, projectId: 20),
        ]

        XCTAssertEqual(appState.tasksForProject(filterId).map(\.id), [1, 2])
    }

    func testTasksForProjectVirtualProjectExcludesDoneAndUsesLatestData() {
        let filterId: Int64 = -2 // saved filter 1; -1 is Favorites, which reads from the tasks (#16)
        let appState = AppState()

        appState.tasks = [
            VTask(id: 1, title: "Still open", done: false, priority: 0, projectId: 10),
            VTask(id: 2, title: "Now done", done: true, priority: 0, projectId: 20),
        ]
        appState.projectTaskCache[filterId] = [
            VTask(id: 1, title: "Stale title", done: false, priority: 0, projectId: 10),
            VTask(id: 2, title: "Stale title", done: false, priority: 0, projectId: 20),
        ]

        let result = appState.tasksForProject(filterId)
        XCTAssertEqual(result.map(\.id), [1])
        XCTAssertEqual(result.first?.title, "Still open")
    }

    func testTasksForProjectVirtualProjectWithNoCacheReturnsEmpty() {
        let appState = AppState()
        appState.tasks = [VTask(id: 1, title: "A", done: false, priority: 0, projectId: 10)]

        XCTAssertEqual(appState.tasksForProject(-2), [])
    }

    /// `deleteTask` removes the task from `tasks` but does not touch `projectTaskCache`.
    /// For a virtual project, falling back to the stale cached entry would keep a
    /// deleted task visible until the next view refetch, unlike normal projects (where
    /// removal from `tasks` alone drops it). Deleted ids must be dropped instead.
    func testTasksForProjectVirtualProjectDropsDeletedTask() {
        let filterId: Int64 = -3
        let appState = AppState()

        appState.tasks = [
            VTask(id: 1, title: "Still exists", done: false, priority: 0, projectId: 10),
        ]
        appState.projectTaskCache[filterId] = [
            VTask(id: 1, title: "Still exists", done: false, priority: 0, projectId: 10),
            VTask(id: 2, title: "Deleted elsewhere", done: false, priority: 0, projectId: 20),
        ]

        XCTAssertEqual(appState.tasksForProject(filterId).map(\.id), [1])
    }

    /// The Mac list reads a saved filter's view when it is selected and then
    /// relies on `refreshAll` (toolbar, Command-R, app activation) to keep it
    /// current (#278). The filter's matches change on the server between the
    /// two reads.
    func testRefreshAllKeepsAnOpenedSavedFilterCurrent() async throws {
        let client = MockURLProtocol.mockClient()
        await client.configure(serverURL: "https://mock.vikunja.io", token: "test-token")
        let appState = AppState(
            taskService: TaskService(apiClient: client),
            projectService: ProjectService(apiClient: client),
            labelService: LabelService(apiClient: client)
        )
        func tasks(_ ids: [Int64]) -> Data {
            MockURLProtocol.page(
                ids
                    .map {
                        [
                            "id": $0,
                            "title": "Task \($0)",
                            "done": false,
                            "priority": 0,
                            "project_id": 4,
                        ] as [String: Any]
                    }
            )
        }
        let projects = MockURLProtocol.page([
            ["id": 4, "title": "Errands", "views": [["id": 13, "title": "List", "project_id": 4, "view_kind": "list"]]],
            [
                "id": -3,
                "title": "High priority",
                "views": [["id": 21, "title": "List", "project_id": -3, "view_kind": "list"]],
            ],
        ])
        let all = tasks([1, 2, 3, 14])
        let empty = MockURLProtocol.page([Any]())
        var matches = tasks([1, 3])
        MockURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            let response = MockURLProtocol.makeResponse(statusCode: 200, url: request.url)
            if path.hasSuffix("/projects/-3/views/21/tasks") {
                return (response, matches)
            }
            if path.hasSuffix("/projects") {
                return (response, projects)
            }
            if path.hasSuffix("/labels") {
                return (response, empty)
            }
            return (response, all)
        }

        await appState.refreshAll()
        let filter = try XCTUnwrap(appState.projects.first { $0.id == -3 })
        await appState.fetchProjectTasks(project: filter)
        XCTAssertEqual(appState.tasksForProject(-3).map(\.id), [1, 3])

        matches = tasks([3, 14])
        await appState.refreshAll()
        XCTAssertEqual(appState.tasksForProject(-3).map(\.id), [3, 14])
    }

    // MARK: - Session expiry vs logout (issue #80)

    func testExpireSessionKeepsServerURL() async {
        let auth = AuthService.shared
        auth.clearAll()
        defer { auth.clearAll() }

        auth.saveServerURL("https://vikunja.example.com")
        auth.saveToken("jwt-old")
        auth.saveRefreshToken("refresh-old")

        let appState = AppState()
        appState.isAuthenticated = true
        appState.tasks = [VTask(id: 1, title: "x", done: false, priority: 0, projectId: 1)]

        await appState.expireSession()

        XCTAssertFalse(appState.isAuthenticated, "Session expiry must flip auth state back to logged-out")
        XCTAssertTrue(appState.tasks.isEmpty, "Session expiry should wipe in-memory data")
        XCTAssertEqual(
            auth.getServerURL(),
            "https://vikunja.example.com",
            "Server URL must survive session expiry so the login screen can prefill it (issue #80)"
        )
        XCTAssertNil(auth.getToken(), "Stale access token must be removed")
        XCTAssertNil(auth.getRefreshToken(), "Stale refresh token must be removed")
    }

    func testRegisterAPIClientHandlersIsIdempotent() async {
        let appState = AppState()
        // Should be safe to call multiple times — second pass becomes a no-op.
        await appState.registerAPIClientHandlers()
        await appState.registerAPIClientHandlers()
        await appState.registerAPIClientHandlers()
        // If this hangs or crashes the test fails; the contract is just that
        // repeated calls don't accumulate handlers or block.
    }

    func testLogoutWipesEverything() async {
        let auth = AuthService.shared
        auth.clearAll()
        defer { auth.clearAll() }

        auth.saveServerURL("https://vikunja.example.com")
        auth.saveToken("jwt-old")
        auth.saveRefreshToken("refresh-old")

        let appState = AppState()
        appState.isAuthenticated = true

        await appState.logout()

        XCTAssertFalse(appState.isAuthenticated)
        XCTAssertNil(
            auth.getServerURL(),
            "Explicit logout is a deliberate sign-out: server URL goes too"
        )
        XCTAssertNil(auth.getToken())
        XCTAssertNil(auth.getRefreshToken())
    }

    // MARK: - Shake-to-undo completion tracking (#82)

    func testNoUndoTargetByDefault() {
        let appState = AppState()
        XCTAssertFalse(appState.canUndoLastCompletion)
        XCTAssertNil(appState.undoableCompletionTitle)
    }

    func testRecordingCompletionMakesItUndoable() {
        let appState = AppState()
        let task = VTask(id: 7, title: "Walk the dog", done: false, priority: 0, projectId: 10)

        appState.recordCompletionForUndo(task)

        XCTAssertTrue(appState.canUndoLastCompletion)
        XCTAssertEqual(appState.undoableCompletionTitle, "Walk the dog")
        XCTAssertEqual(appState.undoableCompletion?.id, 7)
    }

    func testRecordingNewerCompletionReplacesPrevious() {
        let appState = AppState()
        appState.recordCompletionForUndo(VTask(id: 1, title: "First", done: false, priority: 0, projectId: 10))
        appState.recordCompletionForUndo(VTask(id: 2, title: "Second", done: false, priority: 0, projectId: 10))

        XCTAssertEqual(
            appState.undoableCompletion?.id,
            2,
            "Only the most recent completion is undoable"
        )
        XCTAssertEqual(appState.undoableCompletionTitle, "Second")
    }

    func testClearUndoMatchingIdResets() {
        let appState = AppState()
        appState.recordCompletionForUndo(VTask(id: 5, title: "Task", done: false, priority: 0, projectId: 10))

        appState.clearUndoIfMatches(id: 5)

        XCTAssertFalse(
            appState.canUndoLastCompletion,
            "Un-completing the same task by other means clears the undo target"
        )
    }

    func testClearUndoNonMatchingIdKeepsTarget() {
        let appState = AppState()
        appState.recordCompletionForUndo(VTask(id: 5, title: "Task", done: false, priority: 0, projectId: 10))

        appState.clearUndoIfMatches(id: 99)

        XCTAssertTrue(
            appState.canUndoLastCompletion,
            "A different task changing state must not clear the pending undo"
        )
        XCTAssertEqual(appState.undoableCompletion?.id, 5)
    }

    // MARK: - Shake-to-undo network path: undoLastCompletion() (#82)

    func testUndoRestoresTaskInPlaceOnSuccess() async {
        let appState = await makeMockedAppState()
        let task = VTask(id: 42, title: "Buy milk", done: true, priority: 1, projectId: 3)
        appState.tasks = [task]
        appState.recordCompletionForUndo(task)

        MockURLProtocol.requestHandler = { request in
            let response = MockURLProtocol.makeResponse(statusCode: 200, url: request.url!)
            let json = """
            {"id": 42, "title": "Buy milk", "done": false, "priority": 1, "project_id": 3}
            """
            return (response, Data(json.utf8))
        }

        await appState.undoLastCompletion()

        XCTAssertEqual(appState.tasks.count, 1, "Undo must not duplicate the already-present task")
        XCTAssertEqual(appState.tasks.first?.id, 42)
        XCTAssertEqual(appState.tasks.first?.done, false, "Undo must mark the task not-done locally")
        XCTAssertFalse(appState.canUndoLastCompletion, "A successful undo consumes the pending target")
    }

    func testUndoReinsertsTaskWhenMissingFromList() async {
        let appState = await makeMockedAppState()
        // The completed task was dropped from `tasks` by an all-tasks refresh
        // (that endpoint returns only undone tasks), so it's no longer present.
        let task = VTask(id: 7, title: "Walk the dog", done: true, priority: 0, projectId: 10)
        appState.tasks = []
        appState.recordCompletionForUndo(task)

        MockURLProtocol.requestHandler = { request in
            let response = MockURLProtocol.makeResponse(statusCode: 200, url: request.url!)
            let json = """
            {"id": 7, "title": "Walk the dog", "done": false, "priority": 0, "project_id": 10}
            """
            return (response, Data(json.utf8))
        }

        await appState.undoLastCompletion()

        XCTAssertEqual(appState.tasks.map(\.id), [7], "A missing task must be re-inserted, not silently lost")
        XCTAssertEqual(appState.tasks.first?.done, false)
    }

    func testUndoPreservesDueDateFromSnapshotWhenResponseOmitsIt() async {
        let appState = await makeMockedAppState()
        let due = Date(timeIntervalSince1970: 1_750_000_000)
        var task = VTask(id: 99, title: "Pay rent", done: true, priority: 2, projectId: 5)
        task.dueDate = due
        appState.tasks = [task]
        appState.recordCompletionForUndo(task)

        // The un-complete response omits due_date — the bug that put the task in
        // the wrong Inbox section. The restore must rebuild from the snapshot.
        MockURLProtocol.requestHandler = { request in
            let response = MockURLProtocol.makeResponse(statusCode: 200, url: request.url!)
            let json = """
            {"id": 99, "title": "Pay rent", "done": false, "priority": 2, "project_id": 5}
            """
            return (response, Data(json.utf8))
        }

        await appState.undoLastCompletion()

        XCTAssertEqual(
            appState.tasks.first?.effectiveDueDate,
            due,
            "Undo must preserve the original due date so the task returns to its Inbox section"
        )
    }

    func testUndoPreservesScheduleChangedAfterCompletion() async throws {
        let appState = await makeMockedAppState()
        let originalStart = Date(timeIntervalSince1970: 1_750_000_000)
        let latestStart = Date(timeIntervalSince1970: 1_850_000_000)
        let undoTarget = VTask(
            id: 100,
            title: "Scheduled task",
            done: false,
            startDate: originalStart,
            priority: 0,
            projectId: 5
        )
        let current = VTask(
            id: 100,
            title: "Scheduled task",
            done: true,
            startDate: latestStart,
            priority: 0,
            projectId: 5
        )
        appState.tasks = [current]
        appState.recordCompletionForUndo(undoTarget)

        MockURLProtocol.requestHandler = { request in
            let response = MockURLProtocol.makeResponse(statusCode: 200, url: request.url!)
            let json = """
            {"id":100,"title":"Scheduled task","done":false,"priority":0,"project_id":5}
            """
            return (response, Data(json.utf8))
        }

        await appState.undoLastCompletion()

        let restored = try XCTUnwrap(appState.tasks.first)
        XCTAssertFalse(restored.done)
        XCTAssertEqual(restored.startDate, latestStart)
    }

    func testUndoKeepsTargetWhenRequestFails() async {
        let appState = await makeMockedAppState()
        let task = VTask(id: 11, title: "Flaky", done: true, priority: 0, projectId: 1)
        appState.tasks = [task]
        appState.recordCompletionForUndo(task)

        // 400 (not 5xx) so APIClient fails fast instead of retrying with backoff.
        MockURLProtocol.requestHandler = { request in
            let response = MockURLProtocol.makeResponse(statusCode: 400, url: request.url!)
            return (response, Data("{\"message\": \"bad request\"}".utf8))
        }

        await appState.undoLastCompletion()

        XCTAssertTrue(
            appState.canUndoLastCompletion,
            "A failed undo must keep the pending target so the user can retry"
        )
        XCTAssertEqual(appState.undoableCompletion?.id, 11)
    }

    // MARK: - Undo on Mac and iPad: completion events and undoCompletion(of:) (#325)

    func testRecordingCompletionAnnouncesEvent() {
        let appState = AppState()
        XCTAssertNil(appState.lastCompletionEvent)
        let task = VTask(id: 7, title: "Walk the dog", done: false, priority: 0, projectId: 10)

        appState.recordCompletionForUndo(task)
        let first = appState.lastCompletionEvent
        appState.recordCompletionForUndo(task)

        XCTAssertEqual(appState.lastCompletionEvent?.task.id, 7)
        XCTAssertEqual(appState.lastCompletionEvent?.task.done, false, "The event carries the pre-completion task")
        XCTAssertNotEqual(
            first?.id,
            appState.lastCompletionEvent?.id,
            "Completing the same task again must be a new event, or the undo stack would miss it"
        )
    }

    func testCompletingTaskAnnouncesEventWithPreCompletionTask() async {
        let appState = await makeMockedAppState()
        let task = VTask(id: 21, title: "Post letter", done: false, priority: 0, projectId: 2)
        appState.tasks = [task]

        MockURLProtocol.requestHandler = { request in
            let response = MockURLProtocol.makeResponse(statusCode: 200, url: request.url!)
            let json = """
            {"id": 21, "title": "Post letter", "done": true, "priority": 0, "project_id": 2}
            """
            return (response, Data(json.utf8))
        }

        await appState.toggleTaskDone(task)

        XCTAssertEqual(appState.tasks.first?.done, true)
        XCTAssertEqual(appState.lastCompletionEvent?.task.id, 21)
        XCTAssertEqual(appState.lastCompletionEvent?.task.done, false)
    }

    func testUndoOlderCompletionKeepsNewerPendingTarget() async {
        let appState = await makeMockedAppState()
        let older = VTask(id: 1, title: "First", done: true, priority: 0, projectId: 10)
        let newer = VTask(id: 2, title: "Second", done: true, priority: 0, projectId: 10)
        appState.tasks = [older, newer]
        appState.recordCompletionForUndo(older)
        appState.recordCompletionForUndo(newer)

        MockURLProtocol.requestHandler = { request in
            let response = MockURLProtocol.makeResponse(statusCode: 200, url: request.url!)
            let json = """
            {"id": 1, "title": "First", "done": false, "priority": 0, "project_id": 10}
            """
            return (response, Data(json.utf8))
        }

        // The Mac undo stack can reach back past the latest completion.
        await appState.undoCompletion(of: older)

        XCTAssertEqual(appState.tasks.first(where: { $0.id == 1 })?.done, false)
        XCTAssertEqual(appState.tasks.first(where: { $0.id == 2 })?.done, true, "The newer task is untouched")
        XCTAssertEqual(
            appState.undoableCompletion?.id,
            2,
            "Undoing an older completion must leave the shake-to-undo target alone"
        )
    }

    func testFailedUndoOfOlderCompletionDoesNotBecomePendingTarget() async {
        let appState = await makeMockedAppState()
        let older = VTask(id: 1, title: "First", done: true, priority: 0, projectId: 10)
        appState.tasks = [older]
        appState.recordCompletionForUndo(older)
        appState.clearUndoIfMatches(id: 1)

        MockURLProtocol.requestHandler = { request in
            let response = MockURLProtocol.makeResponse(statusCode: 400, url: request.url!)
            return (response, Data("{\"message\": \"bad request\"}".utf8))
        }

        await appState.undoCompletion(of: older)

        XCTAssertFalse(
            appState.canUndoLastCompletion,
            "Only a task that was the pending target is put back after a failed undo"
        )
        XCTAssertEqual(appState.tasks.first?.done, true)
    }

    // MARK: - Reschedule (#67)

    func testRescheduleTaskUpdatesDueDateOnSuccess() async throws {
        let appState = await makeMockedAppState()
        var task = VTask(id: 50, title: "Renew passport", done: false, priority: 1, projectId: 4)
        task.dueDate = Date(timeIntervalSince1970: 1_700_000_000)
        appState.tasks = [task]
        let newDate = Date(timeIntervalSince1970: 1_760_000_000)

        MockURLProtocol.requestHandler = { request in
            let response = MockURLProtocol.makeResponse(statusCode: 200, url: request.url!)
            // Vikunja echoes the new due date back as ISO8601.
            let iso = ISO8601DateFormatter().string(from: newDate)
            let json = """
            {"id": 50, "title": "Renew passport", "done": false, "priority": 1, \
            "project_id": 4, "due_date": "\(iso)"}
            """
            return (response, Data(json.utf8))
        }

        await appState.rescheduleTask(task, to: newDate)

        XCTAssertEqual(appState.tasks.count, 1, "Reschedule must not duplicate the task")
        XCTAssertEqual(appState.tasks.first?.id, 50)
        let resolved = try XCTUnwrap(appState.tasks.first?.effectiveDueDate)
        XCTAssertEqual(
            resolved.timeIntervalSince1970,
            newDate.timeIntervalSince1970,
            accuracy: 1,
            "Reschedule must adopt the new due date returned by the server"
        )
    }

    func testTogglePreservesScheduleWhenTaskOnlyExistsAsEmbeddedSnapshot() async throws {
        let appState = await makeMockedAppState()
        let due = Date(timeIntervalSince1970: 1_800_000_000)
        let start = Date(timeIntervalSince1970: 1_799_900_000)
        let end = Date(timeIntervalSince1970: 1_800_100_000)
        let task = VTask(
            id: 83,
            title: "Embedded",
            done: false,
            dueDate: due,
            startDate: start,
            endDate: end,
            priority: 0,
            projectId: 1,
            repeatAfter: 86400,
            repeatMode: 1
        )
        let parent = VTask(
            id: 900,
            title: "Parent",
            done: false,
            priority: 0,
            projectId: 1,
            relatedTasks: ["subtask": [task]]
        )
        appState.tasks = [parent]
        MockURLProtocol.requestHandler = { request in
            let json = #"{"id":83,"title":"Embedded","done":true,"priority":0,"project_id":1}"#
                .data(using: .utf8)!
            return (MockURLProtocol.makeResponse(statusCode: 200, url: request.url), json)
        }

        await appState.toggleTaskDone(task)

        let updated = try XCTUnwrap(
            appState.tasks.first(where: { $0.id == parent.id })?
                .relatedTasks?["subtask"]?.first
        )
        XCTAssertEqual(updated.dueDate, due)
        XCTAssertEqual(updated.startDate, start)
        XCTAssertEqual(updated.endDate, end)
        XCTAssertEqual(updated.repeatAfter, 86400)
        XCTAssertEqual(updated.repeatMode, 1)
    }

    /// Vikunja answers "done" on a repeating task with the task undone and
    /// its next date. The completion hook must still fire, or a Focus Run
    /// would sit on that task instead of moving to the next one.
    func testCompletingARepeatingTaskStillReportsCompletion() async {
        let appState = await makeMockedAppState()
        let task = VTask(
            id: 85,
            title: "Water plants",
            done: false,
            dueDate: Date(timeIntervalSince1970: 1_800_000_000),
            priority: 0,
            projectId: 1,
            repeatAfter: 86400,
            repeatMode: 0
        )
        appState.tasks = [task]
        var completed: [Int64] = []
        appState.onTaskCompleted = { completed.append($0) }
        MockURLProtocol.requestHandler = { request in
            let json = #"{"id":85,"title":"Water plants","done":false,"priority":0,"project_id":1}"#
                .data(using: .utf8)!
            return (MockURLProtocol.makeResponse(statusCode: 200, url: request.url), json)
        }

        await appState.toggleTaskDone(task)

        XCTAssertEqual(completed, [85])
        XCTAssertEqual(appState.tasks.first?.done, false)
    }

    func testUpdateTaskPreservesRequestedScheduleWithoutTopLevelTask() async throws {
        let appState = await makeMockedAppState()
        let start = Date(timeIntervalSince1970: 1_799_900_000)
        let end = Date(timeIntervalSince1970: 1_800_100_000)
        let reminder = TaskReminder(
            reminder: Date(timeIntervalSince1970: 1_800_050_000),
            relativePeriod: nil,
            relativeTo: nil
        )
        let embedded = VTask(
            id: 84,
            title: "Embedded",
            done: false,
            priority: 0,
            projectId: 1,
            repeatAfter: 2_592_000,
            repeatMode: 1,
            reminders: [reminder]
        )
        let parent = VTask(
            id: 901,
            title: "Parent",
            done: false,
            priority: 0,
            projectId: 1,
            relatedTasks: ["subtask": [embedded]]
        )
        appState.tasks = [parent]
        var capturedBody: [String: Any]?
        MockURLProtocol.requestHandler = { request in
            capturedBody = request.decodedJSONBody
            let json = #"{"id":84,"title":"Embedded","done":false,"priority":0,"project_id":1}"#
                .data(using: .utf8)!
            return (MockURLProtocol.makeResponse(statusCode: 200, url: request.url), json)
        }

        await appState.updateTask(
            id: 84,
            request: TaskUpdateRequest(startDate: start, endDate: end, repeatAfter: 2_592_000)
        )

        let updated = try XCTUnwrap(
            appState.tasks.first(where: { $0.id == parent.id })?
                .relatedTasks?["subtask"]?.first
        )
        // A PATCH leaves the untouched repeat mode and reminders to the server (#292).
        XCTAssertNil(capturedBody?["repeat_mode"])
        XCTAssertNil(capturedBody?["reminders"])
        XCTAssertEqual(updated.startDate, start)
        XCTAssertEqual(updated.endDate, end)
        XCTAssertEqual(updated.repeatAfter, 2_592_000)
        XCTAssertEqual(updated.repeatMode, 1)
        XCTAssertEqual(updated.reminders, [reminder])
    }

    func testPreservingScheduleHonorsExplicitClearOverStaleResponse() {
        let due = Date(timeIntervalSince1970: 1_800_000_000)
        let start = Date(timeIntervalSince1970: 1_799_900_000)
        let end = Date(timeIntervalSince1970: 1_800_100_000)
        let existing = VTask(
            id: 82,
            title: "Scheduled",
            done: false,
            dueDate: due,
            startDate: start,
            endDate: end,
            priority: 0,
            projectId: 1
        )
        let staleResponse = existing
        let request = TaskUpdateRequest(
            clearDueDate: true,
            clearStartDate: true,
            clearEndDate: true
        )

        let merged = AppState.preservingSchedule(
            existing: existing,
            response: staleResponse,
            request: request
        )

        XCTAssertNil(merged.dueDate)
        XCTAssertNil(merged.startDate)
        XCTAssertNil(merged.endDate)
    }

    func testUpdateTaskPreservesScheduleWhenResponseOmitsIt() async {
        let appState = await makeMockedAppState()
        let due = Date(timeIntervalSince1970: 1_800_000_000)
        let start = Date(timeIntervalSince1970: 1_799_900_000)
        let end = Date(timeIntervalSince1970: 1_800_100_000)
        let task = VTask(
            id: 52,
            title: "Scheduled",
            done: false,
            dueDate: due,
            startDate: start,
            endDate: end,
            priority: 1,
            projectId: 4,
            repeatAfter: 86400,
            repeatMode: 1
        )
        appState.tasks = [task]
        var capturedBody: [String: Any]?

        MockURLProtocol.requestHandler = { request in
            capturedBody = request.decodedJSONBody
            let response = MockURLProtocol.makeResponse(statusCode: 200, url: request.url!)
            let json = """
            {"id": 52, "title": "Updated", "done": false, "priority": 1, "project_id": 4}
            """
            return (response, Data(json.utf8))
        }

        await appState.updateTask(id: task.id, request: TaskUpdateRequest(title: "Updated"))

        // Only the title is sent; the server keeps the schedule (#292).
        XCTAssertEqual(capturedBody?.keys.sorted(), ["title"])
        XCTAssertEqual(appState.tasks.first?.dueDate, due)
        XCTAssertEqual(appState.tasks.first?.startDate, start)
        XCTAssertEqual(appState.tasks.first?.endDate, end)
        XCTAssertEqual(appState.tasks.first?.repeatAfter, 86400)
        XCTAssertEqual(appState.tasks.first?.repeatMode, 1)
    }

    func testConcurrentUpdatesForSameTaskPreserveLatestSchedule() async throws {
        let appState = await makeMockedAppState()
        let originalStart = Date(timeIntervalSince1970: 1_799_900_000)
        let originalEnd = Date(timeIntervalSince1970: 1_800_100_000)
        let latestStart = Date(timeIntervalSince1970: 1_809_900_000)
        let latestEnd = Date(timeIntervalSince1970: 1_810_100_000)
        let task = VTask(
            id: 53,
            title: "Concurrent",
            done: false,
            startDate: originalStart,
            endDate: originalEnd,
            priority: 0,
            projectId: 4
        )
        appState.tasks = [task]

        let firstRequestStarted = expectation(description: "first request started")
        let stateLock = NSLock()
        var requestCount = 0
        var completeFirstRequest: (() -> Void)?
        func withStateLock<T>(_ body: () -> T) -> T {
            stateLock.lock()
            defer { stateLock.unlock() }
            return body()
        }

        MockURLProtocol.asynchronousRequestHandler = { request, protocolInstance in
            let currentRequest = withStateLock {
                requestCount += 1
                return requestCount
            }

            let response = MockURLProtocol.makeResponse(statusCode: 200, url: request.url!)
            let title = currentRequest == 1 ? "First update" : "Latest update"
            let json = """
            {"id":53,"title":"\(title)","done":false,"priority":0,"project_id":4}
            """
            let completion = {
                protocolInstance.complete(response: response, data: Data(json.utf8))
            }

            if currentRequest == 1 {
                withStateLock { completeFirstRequest = completion }
                firstRequestStarted.fulfill()
            } else {
                completion()
            }
        }

        let firstUpdate = Task {
            await appState.updateTask(
                id: task.id,
                request: TaskUpdateRequest(title: "First update")
            )
        }
        await fulfillment(of: [firstRequestStarted], timeout: 1)

        let latestUpdate = Task {
            await appState.updateTask(
                id: task.id,
                request: TaskUpdateRequest(
                    title: "Latest update",
                    startDate: latestStart,
                    endDate: latestEnd
                )
            )
        }
        let cancelledUpdate = Task {
            await appState.updateTask(
                id: task.id,
                request: TaskUpdateRequest(title: "Cancelled update")
            )
        }

        // Without per-task serialization, the second response completes while
        // the first request is pending and increments this count to two.
        try await Task.sleep(for: .milliseconds(250))
        // A cancelled waiter must release its inherited slot without sending.
        cancelledUpdate.cancel()
        let (requestsBeforeFirstCompletion, finishFirst) = withStateLock {
            (requestCount, completeFirstRequest)
        }
        XCTAssertEqual(requestsBeforeFirstCompletion, 1)
        let finish = try XCTUnwrap(finishFirst)
        finish()
        await firstUpdate.value
        await latestUpdate.value
        await cancelledUpdate.value

        let updated = try XCTUnwrap(appState.tasks.first)
        XCTAssertEqual(updated.title, "Latest update")
        XCTAssertEqual(updated.startDate, latestStart)
        XCTAssertEqual(updated.endDate, latestEnd)
        XCTAssertEqual(withStateLock { requestCount }, 2)
    }

    func testRescheduleTaskRollsBackOnFailure() async {
        let appState = await makeMockedAppState()
        let original = Date(timeIntervalSince1970: 1_700_000_000)
        var task = VTask(id: 51, title: "Book dentist", done: false, priority: 0, projectId: 2)
        task.dueDate = original
        appState.tasks = [task]
        let newDate = Date(timeIntervalSince1970: 1_760_000_000)

        // 400 (not 5xx) so APIClient fails fast instead of retrying with backoff.
        MockURLProtocol.requestHandler = { request in
            let response = MockURLProtocol.makeResponse(statusCode: 400, url: request.url!)
            return (response, Data("{\"message\": \"bad request\"}".utf8))
        }

        await appState.rescheduleTask(task, to: newDate)

        XCTAssertEqual(
            appState.tasks.first?.dueDate,
            original,
            "A failed reschedule must restore the original due date"
        )
    }

    /// On a Sunday "Next Week" picks Monday, the day a task moved to
    /// "Tomorrow" is already due. That used to send a PATCH which Vikunja
    /// answered with 304, shown as "Something went wrong".
    func testRescheduleToTheCurrentDueDateSendsNothing() async {
        let appState = await makeMockedAppState()
        let monday = Date(timeIntervalSince1970: 1_795_392_000) // 2026-11-23T00:00:00Z
        var task = VTask(id: 52, title: "shotgun cartridges", done: false, priority: 0, projectId: 2)
        task.dueDate = monday
        appState.tasks = [task]

        MockURLProtocol.requestHandler = { request in
            XCTFail("No request should be made for an unchanged date: \(request.url?.absoluteString ?? "")")
            return (MockURLProtocol.makeResponse(statusCode: 500, url: request.url!), Data())
        }

        await appState.rescheduleTask(task, to: monday)

        XCTAssertTrue(MockURLProtocol.capturedRequests.isEmpty)
        XCTAssertNil(appState.activeError)
        XCTAssertEqual(appState.tasks.first?.dueDate, monday)
    }

    /// When the local copy is stale and the server already has the date,
    /// the PATCH comes back 304 with no body. That is not an error: the task
    /// is read back and adopted.
    func testRescheduleAnsweredWithNotModifiedIsNotAnError() async throws {
        let appState = await makeMockedAppState()
        let stale = Date(timeIntervalSince1970: 1_795_305_600) // 2026-11-22T00:00:00Z
        let monday = Date(timeIntervalSince1970: 1_795_392_000) // 2026-11-23T00:00:00Z
        var task = VTask(id: 53, title: "shotgun cartridges", done: false, priority: 0, projectId: 2)
        task.dueDate = stale
        appState.tasks = [task]

        MockURLProtocol.requestHandler = { request in
            if request.httpMethod == "PATCH" {
                return (MockURLProtocol.makeResponse(statusCode: 304, url: request.url!), Data())
            }
            let json = """
            {"id": 53, "title": "shotgun cartridges", "done": false, "priority": 0, \
            "project_id": 2, "due_date": "2026-11-23T00:00:00Z"}
            """
            return (MockURLProtocol.makeResponse(statusCode: 200, url: request.url!), Data(json.utf8))
        }

        await appState.rescheduleTask(task, to: monday)

        XCTAssertNil(appState.activeError, "A 304 must not put up an error banner")
        XCTAssertNil(appState.errorMessage)
        let due = try XCTUnwrap(appState.tasks.first?.effectiveDueDate)
        XCTAssertEqual(due.timeIntervalSince1970, monday.timeIntervalSince1970, accuracy: 1)
        XCTAssertEqual(
            MockURLProtocol.capturedRequests.map(\.httpMethod),
            ["PATCH", "GET"],
            "The task is read back after a 304"
        )
    }

    // MARK: - Calendar ranges (#17)

    func testCalendarIncludesTaskOnEveryDayOfRange() async throws {
        let appState = await makeMockedAppState()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Zurich"))
        let start = try XCTUnwrap(calendar.date(from: DateComponents(
            year: 2026, month: 10, day: 24, hour: 9
        )))
        let middle = try XCTUnwrap(calendar.date(from: DateComponents(
            year: 2026, month: 10, day: 25, hour: 12
        )))
        let end = try XCTUnwrap(calendar.date(from: DateComponents(
            year: 2026, month: 10, day: 26, hour: 17
        )))
        let task = VTask(
            id: 90,
            title: "Conference",
            done: false,
            startDate: start,
            endDate: end,
            priority: 0,
            projectId: 1
        )
        appState.tasks = [task]

        // Renamed from `tasksForDate` / `datesWithTasks` in #35; the behaviour
        // asserted here is unchanged, a range still occupies every day it spans.
        XCTAssertEqual(appState.occurrences(on: middle).map(\.task.id), [90])
        XCTAssertEqual(appState.occurrences(on: middle).map(\.isProjected), [false])
        let dayKey = Calendar.current.startOfDay(for: middle)
        XCTAssertEqual(appState.occurrencesByDay(in: middle)[dayKey]?.map(\.task.id), [90])
    }

    // MARK: - Calm Mode (#68)

    /// Seeds a deterministic spread of due dates: overdue, due-today,
    /// upcoming, no-date, and a done-but-overdue task.
    private func seedCalmModeTasks(_ appState: AppState) throws {
        let now = Date()
        let cal = Calendar.current
        let todayEndOfDay = try XCTUnwrap(cal.date(bySettingHour: 23, minute: 59, second: 59, of: now))
        appState.tasks = [
            VTask(
                id: 1,
                title: "Overdue",
                done: false,
                dueDate: cal.date(byAdding: .day, value: -2, to: now),
                priority: 0,
                projectId: 1
            ),
            VTask(
                id: 2,
                title: "Today",
                done: false,
                dueDate: todayEndOfDay,
                priority: 0,
                projectId: 1
            ),
            VTask(
                id: 3,
                title: "Upcoming",
                done: false,
                dueDate: cal.date(byAdding: .day, value: 3, to: now),
                priority: 0,
                projectId: 1
            ),
            VTask(id: 4, title: "No date", done: false, priority: 0, projectId: 1),
            VTask(
                id: 5,
                title: "Done overdue",
                done: true,
                dueDate: cal.date(byAdding: .day, value: -3, to: now),
                priority: 0,
                projectId: 1
            ),
        ]
    }

    func testCalmModeTodayTasksUnionsOverdueAndToday() async throws {
        let appState = await makeMockedAppState()
        try seedCalmModeTasks(appState)

        let ids = appState.calmModeTodayTasks.map(\.id)
        XCTAssertEqual(ids, [1, 2], "Calm Mode's Today list is overdue + today, overdue first")
    }

    func testCalmModeTodayTasksExcludesUpcomingNoDateAndDone() async throws {
        let appState = await makeMockedAppState()
        try seedCalmModeTasks(appState)

        let ids = Set(appState.calmModeTodayTasks.map(\.id))
        XCTAssertFalse(ids.contains(3), "Upcoming tasks stay out of Today")
        XCTAssertFalse(ids.contains(4), "No-date tasks stay out of Today")
        XCTAssertFalse(ids.contains(5), "Completed tasks are never overdue/today")
    }

    func testOverdueAndTodayAreDisjointSoCalmModeHasNoDuplicates() async throws {
        let appState = await makeMockedAppState()
        try seedCalmModeTasks(appState)

        // The union relies on these two sets never overlapping.
        let overdue = Set(appState.overdueTasks.map(\.id))
        let today = Set(appState.todayTasks.map(\.id))
        XCTAssertTrue(overdue.isDisjoint(with: today), "Overdue and Today must not overlap")

        let calmIds = appState.calmModeTodayTasks.map(\.id)
        XCTAssertEqual(calmIds.count, Set(calmIds).count, "Calm Mode list has no duplicates")
        XCTAssertEqual(calmIds.count, appState.overdueTasks.count + appState.todayTasks.count)
    }

    func testCalmModeKeyDefaultsOff() {
        // Default OFF is the contract the widget extension relies on.
        SharedKeys.sharedDefaults.removeObject(forKey: SharedKeys.calmModeKey)
        XCTAssertFalse(SharedKeys.sharedDefaults.bool(forKey: SharedKeys.calmModeKey))
    }

    func testCalmModeKeyRoundTripsThroughAppGroup() {
        SharedKeys.sharedDefaults.set(true, forKey: SharedKeys.calmModeKey)
        XCTAssertTrue(SharedKeys.sharedDefaults.bool(forKey: SharedKeys.calmModeKey))
        SharedKeys.sharedDefaults.removeObject(forKey: SharedKeys.calmModeKey)
    }

    // MARK: - updateTask result (#204)

    /// Views that show a change before saving it (checklist ticks) rely on
    /// the result to know whether to put the old state back.
    func testUpdateTaskReturnsTrueWhenServerSaves() async {
        let appState = await makeMockedAppState()
        let task = VTask(id: 60, title: "Pack", description: "old", done: false, priority: 0, projectId: 2)
        appState.tasks = [task]

        MockURLProtocol.requestHandler = { request in
            let response = MockURLProtocol.makeResponse(statusCode: 200, url: request.url!)
            let json = """
            {"id": 60, "title": "Pack", "description": "new", "done": false, "priority": 0, "project_id": 2}
            """
            return (response, Data(json.utf8))
        }

        let saved = await appState.updateTask(id: 60, request: TaskUpdateRequest(description: "new"))

        XCTAssertTrue(saved)
        XCTAssertEqual(appState.tasks.first?.description, "new")
        XCTAssertNil(appState.errorMessage)
    }

    func testUpdateTaskReturnsFalseAndKeepsLocalTaskWhenServerRefuses() async {
        let appState = await makeMockedAppState()
        let task = VTask(id: 61, title: "Pack", description: "old", done: false, priority: 0, projectId: 2)
        appState.tasks = [task]

        // 400 (not 5xx) so APIClient fails fast instead of retrying with backoff.
        MockURLProtocol.requestHandler = { request in
            let response = MockURLProtocol.makeResponse(statusCode: 400, url: request.url!)
            return (response, Data("{\"message\": \"bad request\"}".utf8))
        }

        let saved = await appState.updateTask(id: 61, request: TaskUpdateRequest(description: "new"))

        XCTAssertFalse(saved, "A refused update must report failure so the caller can revert")
        XCTAssertEqual(appState.tasks.first?.description, "old", "The local task keeps what the server still has")
        XCTAssertNotNil(appState.errorMessage, "The usual error banner still explains what went wrong")
    }
}
