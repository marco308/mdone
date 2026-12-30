import AppIntents
import XCTest
@testable import mDone

/// `mdone://project/<id>` and the Open Project action (#336).
@MainActor
final class OpenProjectLinkTests: XCTestCase {
    private let work = Project(id: 3, title: "Work")
    private let home = Project(id: 9, title: "Home")

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    // MARK: - The link

    private func projectID(_ link: String) throws -> Int64? {
        try MDoneWidgetLinks.projectID(from: XCTUnwrap(URL(string: link)))
    }

    func testReadsTheProjectID() throws {
        XCTAssertEqual(try projectID("mdone://project/42"), 42)
        XCTAssertEqual(try projectID("mdone://project/42/"), 42)
        // Saved filters are projects with a negative id.
        XCTAssertEqual(try projectID("mdone://project/-2"), -2)
    }

    func testIgnoresOtherLinks() throws {
        for link in [
            "mdone://project", "mdone://project/", "mdone://project/0", "mdone://project/work",
            "mdone://project/42/tasks", "mdone://project/99999999999999999999",
            "mdone://create", "mdone://task/42", "https://project/42",
        ] {
            XCTAssertNil(try projectID(link), link)
        }
    }

    // MARK: - Finding the project

    func testOpensAKnownProjectWithoutARequest() async {
        let state = await makeState(serverProjects: [])
        state.projects = [work, home]
        state.projectIdToOpen = home.id

        let project = await state.takeProjectToOpen()

        XCTAssertEqual(project?.id, home.id)
        XCTAssertNil(state.projectIdToOpen, "the same link has to work a second time")
        XCTAssertTrue(MockURLProtocol.capturedRequests.isEmpty)
    }

    func testRefreshesForAProjectThisDeviceHasNotSeen() async {
        let state = await makeState(serverProjects: [["id": 3, "title": "Work"], ["id": 9, "title": "Home"]])
        state.projects = [work]
        state.projectIdToOpen = home.id

        let project = await state.takeProjectToOpen()

        XCTAssertEqual(project?.title, "Home")
        XCTAssertNil(state.projectIdToOpen)
    }

    func testAnUnknownProjectOpensNothing() async {
        let state = await makeState(serverProjects: [["id": 3, "title": "Work"]])
        state.projects = [work]
        state.projectIdToOpen = 404

        let project = await state.takeProjectToOpen()

        XCTAssertNil(project)
        XCTAssertNil(state.projectIdToOpen)
    }

    func testNothingAskedForOpensNothing() async {
        let state = await makeState(serverProjects: [])
        state.projects = [work]

        let project = await state.takeProjectToOpen()

        XCTAssertNil(project)
        XCTAssertTrue(MockURLProtocol.capturedRequests.isEmpty)
    }

    /// Add Task tapped while the refresh for an unknown project still runs
    /// clears the request, and the late answer must not pull the app away.
    func testARequestDroppedDuringTheRefreshOpensNothing() async {
        let state = await makeState(serverProjects: [["id": 9, "title": "Home"]]) { state in
            state.projectIdToOpen = nil
        }
        state.projectIdToOpen = home.id

        let project = await state.takeProjectToOpen()

        XCTAssertEqual(state.projects.map(\.id), [home.id], "the refresh must have run")
        XCTAssertNil(project)
    }

    func testANewerLinkReplacesTheOneBeingLookedUp() async {
        let state = await makeState(serverProjects: [["id": 3, "title": "Work"], ["id": 9, "title": "Home"]]) { state in
            state.projectIdToOpen = 3
        }
        state.projectIdToOpen = home.id

        let first = await state.takeProjectToOpen()
        let second = await state.takeProjectToOpen()

        XCTAssertNil(first)
        XCTAssertEqual(second?.id, work.id)
    }

    // MARK: - Over the startup project

    func testALinkedProjectReplacesTheStartupProject() {
        var opener = StartupProjectOpener(projectId: work.id)
        opener.replace(with: home)

        XCTAssertNil(opener.takeProject(from: [work, home]))
        XCTAssertFalse(opener.isGone(home, from: [work, home]))
        XCTAssertTrue(opener.isGone(home, from: [work]), "a deleted project closes after the first refresh")
    }

    // MARK: - Shortcuts

    func testIntentAsksForTheChosenProject() async throws {
        let state = AppState()
        let intent = OpenProjectIntent()
        intent.target = ProjectEntity(project: home)

        _ = try await intent.perform()

        XCTAssertEqual(state.projectIdToOpen, home.id)
    }

    // MARK: - Helpers

    /// A state whose server has `serverProjects` and nothing else.
    /// `duringRefresh` runs on the main actor before the projects are answered.
    private func makeState(
        serverProjects: [[String: Any]],
        duringRefresh: (@MainActor (AppState) -> Void)? = nil
    ) async -> AppState {
        let client = MockURLProtocol.mockClient()
        await client.configure(serverURL: "https://mock.vikunja.io", token: "test-token")
        let state = AppState(
            taskService: TaskService(apiClient: client),
            projectService: ProjectService(apiClient: client),
            labelService: LabelService(apiClient: client),
            userService: UserService(apiClient: client)
        )
        let page = MockURLProtocol.page(serverProjects)
        MockURLProtocol.requestHandler = { request in
            let isProjects = request.url?.path == VikunjaAPI.path("/projects")
            if isProjects, let duringRefresh {
                DispatchQueue.main.sync { MainActor.assumeIsolated { duringRefresh(state) } }
            }
            return (
                MockURLProtocol.makeResponse(statusCode: 200, url: request.url),
                isProjects ? page : MockURLProtocol.page([Any]())
            )
        }
        return state
    }
}
