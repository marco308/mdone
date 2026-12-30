import XCTest
@testable import mDone

/// The widgets' own API token: how the app creates, renews and revokes it, and
/// how a widget uses it in place of the login it shares with the app.
@MainActor
final class WidgetTokenTests: XCTestCase {
    private nonisolated static let serverURL = "https://mock.vikunja.io"
    private nonisolated static let tokensPath = VikunjaAPI.path("/tokens")

    private let auth = AuthService.shared
    private var server: FakeServer!

    override func setUp() async throws {
        try await super.setUp()
        MockURLProtocol.reset()
        auth.clearAll()
        SharedKeys.sharedDefaults.removeObject(forKey: SharedKeys.widgetDataKey)
        let server = FakeServer()
        self.server = server
        MockURLProtocol.requestHandler = { try server.respond(to: $0) }
    }

    override func tearDown() async throws {
        MockURLProtocol.reset()
        auth.clearAll()
        WidgetTokenStore.deleteDeviceID()
        SharedKeys.sharedDefaults.removeObject(forKey: SharedKeys.widgetDataKey)
        server = nil
        try await super.tearDown()
    }

    // MARK: - Creating

    func testCreatesATokenLimitedToWhatTheWidgetsDo() async throws {
        signIn()
        await makeService().ensureToken()

        let request = try XCTUnwrap(MockURLProtocol.capturedRequests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, Self.tokensPath)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(server.login)")
        let body = try XCTUnwrap(server.createBodies.first)
        XCTAssertEqual(body["permissions"] as? [String: [String]], [
            // 2.5.0 answers 401 to the completion PATCH without read_one.
            "tasks": ["read_all", "read_one", "update"],
            "projects_views_tasks": ["read_all"],
        ])

        let stored = try XCTUnwrap(WidgetTokenStore.usable(for: Self.serverURL))
        XCTAssertEqual(stored.token, "tk_1")
        XCTAssertEqual(stored.expiresAt.timeIntervalSinceNow, WidgetTokenService.lifetime, accuracy: 60)
        let sentExpiry = try XCTUnwrap(body["expires_at"] as? String)
        let parsedExpiry = try XCTUnwrap(ISO8601DateFormatter().date(from: sentExpiry))
        XCTAssertEqual(parsedExpiry.timeIntervalSince(stored.expiresAt), 0, accuracy: 1)
    }

    /// Everyone gets a token the same way, on the refresh that follows a
    /// sign-in or a launch, so this covers people who were already signed in.
    func testARefreshCreatesTheToken() async {
        signIn()
        let client = MockURLProtocol.mockClient()
        await client.configure(serverURL: Self.serverURL, token: server.login)
        let state = AppState(
            taskService: TaskService(apiClient: client),
            projectService: ProjectService(apiClient: client),
            labelService: LabelService(apiClient: client),
            userService: UserService(apiClient: client),
            widgetTokenService: makeService()
        )
        state.isAuthenticated = true

        await state.refreshAll()
        await state.refreshAll()

        XCTAssertEqual(WidgetTokenStore.get()?.token, "tk_1")
        XCTAssertEqual(server.createBodies.count, 1, "the second refresh already has one")
    }

    func testAnAPITokenSessionIsLeftAlone() async {
        auth.saveServerURL(Self.serverURL)
        auth.saveToken("tk_users_own")
        let service = makeService()

        await service.ensureToken()
        let ended = await service.endSession()

        XCTAssertNil(ended)
        XCTAssertNil(WidgetTokenStore.get())
        XCTAssertTrue(MockURLProtocol.capturedRequests.isEmpty)
    }

    func testCreatingSendsTheProxyHeaders() async throws {
        signIn()
        try saveProxyHeaders()
        await makeService().ensureToken()

        XCTAssertNotNil(WidgetTokenStore.get())
        for request in MockURLProtocol.capturedRequests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Proxy-ID"), "abc")
        }
    }

    func testRenewsATokenPastHalfItsLifeAndDeletesTheOldOne() async {
        signIn()
        let old = storeToken(expiresIn: WidgetTokenService.renewalMargin - 60)
        await makeService().ensureToken()

        XCTAssertNotEqual(WidgetTokenStore.get()?.id, old.id)
        XCTAssertEqual(server.tokenIDs, [WidgetTokenStore.get()?.id])
    }

    /// Only the server knows about a token whose creation reply was lost.
    func testClearsUpThisDevicesStraysAndNothingElse() async throws {
        signIn()
        let ours = try WidgetTokenService.title(deviceID: XCTUnwrap(WidgetTokenStore.deviceID()))
        server.addToken(id: 90, title: ours)
        server.addToken(id: 91, title: WidgetTokenService.title(deviceID: "OTHER"))
        server.addToken(id: 92, title: "Home Assistant")

        await makeService().ensureToken()

        XCTAssertEqual(server.tokenIDs, [1, 91, 92])
    }

    // MARK: - When a token cannot be created

    func testARefusedCreationIsNotRepeatedAndTheWidgetKeepsUsingTheCookie() async throws {
        signIn()
        server.createStatus = 403
        let service = makeService()
        await service.ensureToken()
        await service.ensureToken()

        XCTAssertNil(WidgetTokenStore.get())
        XCTAssertEqual(server.createBodies.count, 1)

        server.expireLogin()
        try await makeProvider().completeTask(id: 7)
        XCTAssertEqual(server.refreshes, 1)
        XCTAssertEqual(SharedTokenStore.getRefreshToken(), server.cookie)
    }

    /// Creating a token is a bonus. A 401 to it must not renew the login
    /// behind the app's back, let alone end the session.
    func testAnUnauthorizedCreationLeavesTheSessionAlone() async {
        signIn()
        server.expireLogin()
        let loginBefore = auth.getToken()
        await makeService().ensureToken()

        XCTAssertNil(WidgetTokenStore.get())
        XCTAssertEqual(server.refreshes, 0)
        XCTAssertEqual(auth.getToken(), loginBefore)
        XCTAssertEqual(auth.getRefreshToken(), server.cookie)
    }

    // MARK: - A token the server refused

    func testReplacesATokenRevokedOnTheServer() async {
        signIn()
        let dead = storeToken(knownToServer: false)
        WidgetTokenStore.rejectedID = dead.id
        await makeService().ensureToken()

        XCTAssertEqual(WidgetTokenStore.get()?.token, "tk_1")
        XCTAssertNil(WidgetTokenStore.rejectedID)
    }

    /// A proxy in front of the server can answer 401 too.
    func testKeepsARefusedTokenThatStillWorks() async {
        signIn()
        let alive = storeToken()
        WidgetTokenStore.rejectedID = alive.id
        await makeService().ensureToken()

        XCTAssertEqual(WidgetTokenStore.get(), alive)
        XCTAssertNil(WidgetTokenStore.rejectedID)
        XCTAssertTrue(server.createBodies.isEmpty)
    }

    /// Not knowing is no reason to throw a token away: the next refresh asks
    /// again.
    func testKeepsARefusedTokenWhenTheServerCannotBeAsked() async {
        signIn()
        let token = storeToken()
        WidgetTokenStore.rejectedID = token.id
        server.isUnreachable = true
        await makeService().ensureToken()

        XCTAssertEqual(WidgetTokenStore.get(), token)
        XCTAssertEqual(WidgetTokenStore.rejectedID, token.id)
        XCTAssertTrue(server.createBodies.isEmpty)
    }

    // MARK: - Signing out

    /// The login lasts minutes, so by the time someone signs out it has
    /// usually expired. The proxy headers are deleted by the sign-out as well.
    func testSigningOutRevokesTheTokenEvenWithAnExpiredLogin() async throws {
        signIn()
        try saveProxyHeaders()
        storeToken()
        server.addToken(id: 92, title: "Home Assistant")
        server.expireLogin()
        let state = AppState(widgetTokenService: makeService())
        state.isAuthenticated = true

        await state.logout()
        XCTAssertFalse(state.isAuthenticated)
        XCTAssertNil(WidgetTokenStore.get())
        await state.widgetTokenRevocation?.value

        XCTAssertEqual(server.tokenIDs, [92])
        XCTAssertNil(auth.getToken(), "renewing the login to revoke must not sign back in")
        XCTAssertNil(auth.getRefreshToken())
        for request in MockURLProtocol.capturedRequests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Proxy-ID"), "abc")
        }
    }

    func testSigningOutWorksWhenTheServerIsUnreachable() async {
        signIn()
        storeToken()
        server.isUnreachable = true
        let state = AppState(widgetTokenService: makeService())
        state.isAuthenticated = true

        await state.logout()
        await state.widgetTokenRevocation?.value

        XCTAssertFalse(state.isAuthenticated)
        XCTAssertNil(WidgetTokenStore.get())
        XCTAssertNil(auth.getServerURL())
    }

    func testAnExpiredSessionForgetsTheToken() async {
        signIn()
        storeToken()
        let state = AppState(widgetTokenService: makeService())
        await state.expireSession()

        XCTAssertNil(WidgetTokenStore.get())
        XCTAssertTrue(MockURLProtocol.capturedRequests.isEmpty, "there is no login left to revoke it with")
    }

    /// Otherwise the next account to sign in would find the last one's token.
    func testATokenCreatedWhileSigningOutIsDeletedNotStored() async throws {
        signIn()
        let service = makeService()
        let server = try XCTUnwrap(server)
        let creating = expectation(description: "creation reached the server")
        let signedOut = DispatchSemaphore(value: 0)
        MockURLProtocol.asynchronousRequestHandler = { request, proto in
            DispatchQueue.global().async {
                if request.httpMethod == "POST", request.url?.path == Self.tokensPath {
                    creating.fulfill()
                    _ = signedOut.wait(timeout: .now() + 5)
                }
                guard let (response, data) = try? server.respond(to: request) else { return }
                proto.complete(response: response, data: data)
            }
        }

        let ensuring = Task { await service.ensureToken() }
        await fulfillment(of: [creating], timeout: 5)
        await service.endSession()
        auth.clearAll()
        signedOut.signal()
        await ensuring.value

        XCTAssertEqual(server.createBodies.count, 1)
        XCTAssertNil(WidgetTokenStore.get())
        XCTAssertEqual(server.tokenIDs, [])
    }

    // MARK: - What a widget sends

    /// The bug this token exists for. The app's login has expired and the
    /// reply to any refresh a widget makes gets lost, which leaves the app
    /// holding a cookie the server has already spent.
    func testALostRefreshReplyInAWidgetCannotSignTheAppOut() async throws {
        signIn()
        storeToken()
        server.expireLogin()

        server.losesRefreshReplies = true
        _ = try? await makeProvider().fetchWidgetData()
        try? await makeProvider().completeTask(id: 7)
        server.losesRefreshReplies = false

        // The app comes back later and renews its login as usual.
        let app = MockURLProtocol.mockClient()
        let login = try XCTUnwrap(auth.getToken())
        await app.configure(serverURL: Self.serverURL, token: login, refreshToken: auth.getRefreshToken())
        let _: [VTask] = try await app.fetchList(Endpoint.allTasks())
        XCTAssertEqual(server.refreshes, 1, "only the app's own refresh may spend the cookie")
    }

    func testAWidgetFallsBackToTheLoginAndReportsARefusedToken() async throws {
        signIn()
        let dead = storeToken(knownToServer: false)
        server.expireLogin()
        try await makeProvider().completeTask(id: 7)

        XCTAssertEqual(WidgetTokenStore.rejectedID, dead.id)
        XCTAssertEqual(WidgetTokenStore.get(), dead, "replacing it is the app's job")
        XCTAssertEqual(SharedTokenStore.getRefreshToken(), server.cookie)
    }

    func testAnExpiredOrForeignTokenIsNotSent() async throws {
        signIn()
        storeToken(expiresIn: -60)
        try await makeProvider().completeTask(id: 7)
        storeToken(serverURL: "https://elsewhere.example.com")
        try await makeProvider().completeTask(id: 7)

        let sent = MockURLProtocol.capturedRequests.map { $0.value(forHTTPHeaderField: "Authorization") }
        XCTAssertEqual(sent, ["Bearer \(server.login)", "Bearer \(server.login)"])
    }

    func testAWidgetSendsTheProxyHeadersWithItsOwnToken() async throws {
        signIn()
        let token = storeToken()
        try saveProxyHeaders()
        try await makeProvider().completeTask(id: 7)

        let request = try XCTUnwrap(MockURLProtocol.capturedRequests.first)
        XCTAssertEqual(MockURLProtocol.capturedRequests.count, 1)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(token.token)")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Proxy-ID"), "abc")
    }

    // MARK: - Helpers

    private func makeService() -> WidgetTokenService {
        WidgetTokenService(session: MockURLProtocol.mockSession(), baseRetryDelay: 0)
    }

    private func makeProvider() -> WidgetDataProvider {
        WidgetDataProvider(session: MockURLProtocol.mockSession())
    }

    private func signIn() {
        auth.saveServerURL(Self.serverURL)
        auth.saveToken(server.login)
        auth.saveRefreshToken(server.cookie)
    }

    private func saveProxyHeaders() throws {
        try SharedProxyHeaderStore.save(
            ProxyHeaders(validating: [.init(name: "X-Proxy-ID", value: "abc")]), for: Self.serverURL
        )
    }

    @discardableResult
    private func storeToken(
        serverURL: String = serverURL,
        expiresIn: TimeInterval = WidgetTokenService.lifetime,
        knownToServer: Bool = true
    ) -> WidgetToken {
        let token = WidgetToken(
            id: 50, token: "tk_50", serverURL: serverURL, expiresAt: Date(timeIntervalSinceNow: expiresIn)
        )
        XCTAssertTrue(WidgetTokenStore.save(token))
        if knownToServer {
            let ours = WidgetTokenService.title(deviceID: WidgetTokenStore.deviceID() ?? "")
            server.addToken(id: token.id, title: ours)
        }
        return token
    }
}

/// The parts of Vikunja that matter here, behaving as 2.5.0 and 2.8.0 were
/// seen to: a refresh spends the cookie, and only a login, never an API token,
/// can manage API tokens.
private final class FakeServer: @unchecked Sendable {
    private let lock = NSLock()
    private var loginNumber = 1
    private var loginExpired = false
    private var tokens: [Int64: String] = [:]
    private var nextTokenID: Int64 = 1

    private var _createBodies: [[String: Any]] = []
    private var _refreshes = 0
    private var _createStatus = 201
    private var _isUnreachable = false
    private var _losesRefreshReplies = false

    /// A JWT as far as `JWTHelpers` can tell, different after every refresh.
    var login: String { lock.withLock { currentLogin } }
    var cookie: String { lock.withLock { currentCookie } }
    var tokenIDs: Set<Int64?> { lock.withLock { Set(tokens.keys) } }
    var createBodies: [[String: Any]] { lock.withLock { _createBodies } }
    var refreshes: Int { lock.withLock { _refreshes } }

    var createStatus: Int {
        get { lock.withLock { _createStatus } }
        set { lock.withLock { _createStatus = newValue } }
    }

    /// Requests never arrive.
    var isUnreachable: Bool {
        get { lock.withLock { _isUnreachable } }
        set { lock.withLock { _isUnreachable = newValue } }
    }

    /// A refresh arrives and spends the cookie, but the answer never gets back.
    var losesRefreshReplies: Bool {
        get { lock.withLock { _losesRefreshReplies } }
        set { lock.withLock { _losesRefreshReplies = newValue } }
    }

    private var currentLogin: String { "e30.e30.login\(loginNumber)" }
    private var currentCookie: String { "cookie-\(loginNumber)" }

    func expireLogin() {
        lock.withLock { loginExpired = true }
    }

    func addToken(id: Int64, title: String) {
        lock.withLock { tokens[id] = title }
    }

    func respond(to request: URLRequest) throws -> (HTTPURLResponse, Data) {
        if isUnreachable { throw URLError(.cannotConnectToHost) }
        let answer = lock.withLock { handle(request) }
        if losesRefreshReplies,
           request.url?.path == VikunjaAPI.path("/user/token/refresh") { throw URLError(.networkConnectionLost) }
        return answer
    }

    private func handle(_ request: URLRequest) -> (HTTPURLResponse, Data) {
        func reply(_ status: Int, _ body: Data = Data("{}".utf8), headers: [String: String]? = nil)
            -> (HTTPURLResponse, Data)
        {
            (MockURLProtocol.makeResponse(statusCode: status, url: request.url, headers: headers), body)
        }
        let path = request.url?.path ?? ""

        if path == VikunjaAPI.path("/user/token/refresh") {
            guard request.value(forHTTPHeaderField: "Cookie") == "vikunja_refresh_token=\(currentCookie)" else {
                return reply(401)
            }
            _refreshes += 1
            loginNumber += 1
            loginExpired = false
            return reply(200, Data(#"{"token":"\#(currentLogin)"}"#.utf8), headers: [
                "Set-Cookie": "vikunja_refresh_token=\(currentCookie); Path=/; HttpOnly",
            ])
        }

        let bearer = request.value(forHTTPHeaderField: "Authorization")?.replacingOccurrences(of: "Bearer ", with: "")
        let isLogin = !loginExpired && bearer == currentLogin
        let isToken = tokens.keys.contains { bearer == "tk_\($0)" }

        if path.hasPrefix(VikunjaAPI.path("/tokens")) {
            if request.httpMethod == "POST" { _createBodies.append(request.decodedJSONBody ?? [:]) }
            guard isLogin else { return reply(401) }
            switch request.httpMethod {
            case "POST":
                guard _createStatus == 201 else { return reply(_createStatus) }
                let id = nextTokenID
                nextTokenID += 1
                tokens[id] = _createBodies.last?["title"] as? String ?? ""
                return reply(201, Data(#"{"id":\#(id),"token":"tk_\#(id)"}"#.utf8))
            case "DELETE":
                let id = Int64(request.url?.lastPathComponent ?? "") ?? 0
                return tokens.removeValue(forKey: id) == nil ? reply(404) : reply(204, Data())
            default:
                return reply(200, MockURLProtocol.page(tokens.map { ["id": $0.key, "title": $0.value] }))
            }
        }

        guard isLogin || isToken else { return reply(401) }
        if path == VikunjaAPI.path("/user") { return reply(200, Data(#"{"id":7,"username":"devuser"}"#.utf8)) }
        return reply(200, MockURLProtocol.page([Any]()))
    }
}
