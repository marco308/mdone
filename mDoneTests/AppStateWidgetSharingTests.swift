import XCTest
@testable import mDone

/// What `AppState` hands to the widgets: the lists offered in Edit Widget
/// (#320), and the session they sign in with.
@MainActor
final class AppStateWidgetSharingTests: XCTestCase {
    private nonisolated static let serverURL = "https://mock.vikunja.io"
    private let auth = AuthService.shared
    private var registeredGlobally = false

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
        auth.clearAll()
        FilteredWidgetStore.clear()
        SharedKeys.sharedDefaults.removeObject(forKey: SharedKeys.serverURLKey)
    }

    override func tearDown() async throws {
        if registeredGlobally {
            URLProtocol.unregisterClass(MockURLProtocol.self)
            registeredGlobally = false
        }
        MockURLProtocol.reset()
        await APIClient.shared.clearCredentials()
        auth.clearAll()
        FilteredWidgetStore.clear()
        SharedKeys.sharedDefaults.removeObject(forKey: SharedKeys.serverURLKey)
        try await super.tearDown()
    }

    // MARK: - Lists offered in Edit Widget

    func testRefreshOffersProjectsSavedFiltersAndLabels() async {
        let state = await makeRefreshingState(projects: [
            Self.project(5, "Groceries", viewKinds: ["kanban", "list"]),
            Self.project(-3, "High priority", viewKinds: ["list"]),
        ])
        await state.refreshAll()

        let sources = FilteredWidgetStore.sources
        XCTAssertEqual(sources.map(\.itemID), [5, -3, 9])
        XCTAssertEqual(sources.map(\.kind), [.project, .savedFilter, .label])
        XCTAssertEqual(sources.map(\.title), ["Groceries", "High priority", "Errands"])
        // The list view, not the board that comes first.
        XCTAssertEqual(sources.map(\.viewID), [51, -30, nil])
        let scope = WidgetListSource.accountScope(serverURL: Self.serverURL, userID: 7)
        XCTAssertEqual(Set(sources.map(\.scope)), [scope])
    }

    /// A widget reads through the list view, so a project without one would
    /// only ever show an error. Favorites is neither a project nor a filter.
    func testRefreshLeavesOutFavoritesAndProjectsWithoutAListView() async {
        let state = await makeRefreshingState(projects: [
            Self.project(Project.favoritesId, "Favorites", viewKinds: ["list"]),
            Self.project(5, "Groceries", viewKinds: ["list"]),
            Self.project(6, "Board only", viewKinds: ["kanban"]),
        ])
        await state.refreshAll()

        XCTAssertEqual(state.projects.count, 3, "all three must have reached the app")
        XCTAssertEqual(FilteredWidgetStore.sources.map(\.itemID), [5, 9])
    }

    // MARK: - Signing in

    func testAPITokenLoginDropsTheCookieOfAnEarlierSession() async throws {
        auth.saveToken("jwt-old")
        auth.saveRefreshToken("cookie-old")
        let state = makeLoginState()

        try await state.login(serverURL: Self.serverURL, token: "tk_new")

        XCTAssertTrue(state.isAuthenticated)
        XCTAssertEqual(auth.getToken(), "tk_new")
        XCTAssertNil(auth.getRefreshToken())
        XCTAssertEqual(SharedTokenStore.get(), "tk_new")
        XCTAssertNil(SharedTokenStore.getRefreshToken(), "the widget must not spend the old cookie")
    }

    func testPasswordLoginSharesItsCookieWithTheWidget() async throws {
        auth.saveRefreshToken("cookie-old")
        let state = makeLoginState()

        try await state.loginWithCredentials(
            serverURL: Self.serverURL, username: "devuser", password: "devpassword"
        )

        XCTAssertEqual(SharedTokenStore.get(), "jwt-new")
        XCTAssertEqual(SharedTokenStore.getRefreshToken(), "cookie-new")
    }

    // MARK: - Launching while signed in

    func testLaunchSharesASessionTheWidgetDoesNotHaveYet() async {
        auth.saveServerURL(Self.serverURL)
        auth.saveToken("jwt-private")
        auth.saveRefreshToken("cookie-private")
        SharedTokenStore.delete()
        SharedTokenStore.deleteRefreshToken()
        SharedKeys.sharedDefaults.removeObject(forKey: SharedKeys.serverURLKey)

        let state = AppState()
        await state.checkAuth()

        XCTAssertTrue(state.isAuthenticated)
        XCTAssertEqual(SharedKeys.sharedDefaults.string(forKey: SharedKeys.serverURLKey), Self.serverURL)
        XCTAssertEqual(SharedTokenStore.get(), "jwt-private")
        XCTAssertEqual(SharedTokenStore.getRefreshToken(), "cookie-private")
    }

    func testLaunchKeepsASessionTheWidgetRenewed() async {
        auth.saveServerURL(Self.serverURL)
        auth.saveToken("jwt-private")
        auth.saveRefreshToken("cookie-private")
        SharedTokenStore.save("jwt-widget")
        SharedTokenStore.saveRefreshToken("cookie-widget")

        await AppState().checkAuth()

        XCTAssertEqual(SharedTokenStore.get(), "jwt-widget")
        XCTAssertEqual(SharedTokenStore.getRefreshToken(), "cookie-widget")
    }

    // MARK: - Helpers

    /// A signed-in state whose server has `projects`, one label and no tasks.
    private func makeRefreshingState(projects: [[String: Any]]) async -> AppState {
        auth.saveServerURL(Self.serverURL)
        let client = MockURLProtocol.mockClient()
        await client.configure(serverURL: Self.serverURL, token: "test-token")
        let projectsPage = MockURLProtocol.page(projects)
        MockURLProtocol.requestHandler = { request in
            let body = switch request.url?.path {
            case VikunjaAPI.path("/user"): Data(#"{"id": 7, "username": "devuser"}"#.utf8)
            case VikunjaAPI.path("/projects"): projectsPage
            case VikunjaAPI.path("/labels"): MockURLProtocol.page([["id": 9, "title": "Errands"]])
            default: MockURLProtocol.page([Any]())
            }
            return (MockURLProtocol.makeResponse(statusCode: 200, url: request.url), body)
        }
        let state = AppState(
            taskService: TaskService(apiClient: client),
            projectService: ProjectService(apiClient: client),
            labelService: LabelService(apiClient: client),
            userService: UserService(apiClient: client)
        )
        state.isAuthenticated = true
        return state
    }

    /// Signing in talks to `APIClient.shared`, which is on `URLSession.shared`,
    /// so the mock has to be registered globally to answer it.
    private func makeLoginState() -> AppState {
        URLProtocol.registerClass(MockURLProtocol.self)
        registeredGlobally = true
        MockURLProtocol.requestHandler = { request in
            var headers: [String: String]?
            let body: Data
            switch request.url?.path {
            case VikunjaAPI.path("/info"):
                body = Data(#"{"version": "v2.8.0"}"#.utf8)
            case VikunjaAPI.path("/login"):
                headers = ["Set-Cookie": "vikunja_refresh_token=cookie-new; Path=/; HttpOnly"]
                body = Data(#"{"token": "jwt-new"}"#.utf8)
            default:
                body = MockURLProtocol.page([Any]())
            }
            return (MockURLProtocol.makeResponse(statusCode: 200, url: request.url, headers: headers), body)
        }
        return AppState(serverInfoService: ServerInfoService(apiClient: MockURLProtocol.mockClient()))
    }

    private static func project(_ id: Int64, _ title: String, viewKinds: [String]) -> [String: Any] {
        let views = viewKinds.enumerated().map { index, kind in
            ["id": id * 10 + Int64(index), "title": kind, "project_id": id, "view_kind": kind] as [String: Any]
        }
        return ["id": id, "title": title, "views": views]
    }
}
