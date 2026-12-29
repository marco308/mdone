import XCTest
@testable import mDone

/// Coverage for the JWT-refresh path added for issue #80. The bug was that a
/// stale short-lived JWT caused the app to log the user out on the next
/// request after ~10 minutes. APIClient now:
/// - captures the `vikunja_refresh_token` cookie from `/login` responses
/// - on 401, transparently refreshes the JWT and retries the request once
/// - fires `onSessionExpired` only when refresh isn't possible or itself fails
final class APIClientRefreshTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    private func makeClient() -> APIClient {
        MockURLProtocol.mockClient()
    }

    // MARK: - Cookie capture

    func testLoginCapturesRefreshCookie() async throws {
        let client = makeClient()
        await client.configure(serverURL: "https://mock.vikunja.io", token: "")

        let loginJSON = try XCTUnwrap(#"{"token":"\#(Self.validJWT())"}"#.data(using: .utf8))

        MockURLProtocol.requestHandler = { request in
            let response = MockURLProtocol.makeResponse(
                statusCode: 200,
                url: request.url,
                headers: ["Set-Cookie": "vikunja_refresh_token=refresh-cookie-abc; Path=/; HttpOnly"]
            )
            return (response, loginJSON)
        }

        let _: LoginResponse = try await client.send(
            Endpoint.login,
            body: LoginRequest(username: "u", password: "p")
        )

        let captured = await client.currentRefreshToken()
        XCTAssertEqual(captured, "refresh-cookie-abc")
    }

    func testNonLoginResponsesWithoutCookieLeaveRefreshTokenUntouched() async throws {
        let client = makeClient()
        await client.configure(
            serverURL: "https://mock.vikunja.io",
            token: Self.validJWT(),
            refreshToken: "existing-refresh"
        )

        MockURLProtocol.requestHandler = { request in
            let response = MockURLProtocol.makeResponse(statusCode: 200, url: request.url)
            return (response, Self.sampleTaskJSON(id: 1))
        }

        let _: VTask = try await client.fetch(Endpoint.task(id: 1))
        let stored = await client.currentRefreshToken()
        XCTAssertEqual(stored, "existing-refresh", "Successful non-auth responses must not clobber the refresh token")
    }

    // MARK: - 401 + refresh + retry

    func testJWT401TriggersRefreshAndRetriesOriginalRequest() async throws {
        let client = makeClient()
        let originalJWT = Self.validJWT()
        let refreshedJWT = Self.validJWT(payloadOverride: ["exp": 9_999_999_999])
        let proxyHeaders = try ProxyHeaders(validating: [.init(name: "X-Proxy-Token", value: "proxy-token")])
        await client.configure(
            serverURL: "https://mock.vikunja.io",
            token: originalJWT,
            refreshToken: "refresh-1",
            proxyHeaders: proxyHeaders
        )

        let counter = RequestCounter()

        MockURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
            counter.record(path: path, authorization: auth, cookie: request.value(forHTTPHeaderField: "Cookie"))

            if path.hasSuffix("/user/token/refresh") {
                let resp = MockURLProtocol.makeResponse(
                    statusCode: 200,
                    url: request.url,
                    headers: ["Set-Cookie": "vikunja_refresh_token=refresh-2; Path=/; HttpOnly"]
                )
                return (resp, #"{"token":"\#(refreshedJWT)"}"#.data(using: .utf8)!)
            }

            // /api/v2/tasks/1: first attempt 401, retry succeeds.
            let attemptForTask = counter.count(forPath: path)
            if attemptForTask == 1 {
                return (MockURLProtocol.makeResponse(statusCode: 401, url: request.url), Data())
            }
            return (
                MockURLProtocol.makeResponse(statusCode: 200, url: request.url),
                Self.sampleTaskJSON(id: 1)
            )
        }

        let task: VTask = try await client.fetch(Endpoint.task(id: 1))
        XCTAssertEqual(task.id, 1)

        // Three HTTP calls in total: failing fetch → refresh → retried fetch.
        XCTAssertEqual(counter.totalCount, 3)
        for request in MockURLProtocol.capturedRequests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Proxy-Token"), "proxy-token")
        }
        let taskCalls = counter.entries(forPath: VikunjaAPI.path("/tasks/1"))
        XCTAssertEqual(taskCalls.count, 2, "Original endpoint should be retried exactly once")
        XCTAssertEqual(taskCalls[0].authorization, "Bearer \(originalJWT)")
        XCTAssertEqual(
            taskCalls[1].authorization,
            "Bearer \(refreshedJWT)",
            "Retry must use the freshly refreshed JWT"
        )

        let refreshCalls = counter.entries(forPath: VikunjaAPI.path("/user/token/refresh"))
        XCTAssertEqual(refreshCalls.count, 1)
        XCTAssertEqual(
            refreshCalls[0].cookie,
            "vikunja_refresh_token=refresh-1",
            "Refresh must send the stored refresh-token cookie"
        )

        // Rotated cookie should have replaced the old refresh token.
        let stored = await client.currentRefreshToken()
        XCTAssertEqual(stored, "refresh-2")
        let storedJWT = await client.currentToken()
        XCTAssertEqual(storedJWT, refreshedJWT)
    }

    func testJWT401WithFailedRefreshFiresSessionExpired() async {
        let client = makeClient()
        await client.configure(
            serverURL: "https://mock.vikunja.io",
            token: Self.validJWT(),
            refreshToken: "stale-refresh"
        )

        let expiredFlag = AsyncBox<Bool>()
        await client.setOnSessionExpired { expiredFlag.set(true) }

        MockURLProtocol.requestHandler = { request in
            // Refresh endpoint also returns 401 → unrecoverable.
            let resp = MockURLProtocol.makeResponse(statusCode: 401, url: request.url)
            return (resp, Data())
        }

        do {
            let _: VTask = try await client.fetch(Endpoint.task(id: 1))
            XCTFail("Expected unauthorized")
        } catch let error as NetworkError {
            guard case .unauthorized = error else {
                return XCTFail("Expected .unauthorized, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }

        XCTAssertEqual(expiredFlag.value, true)
        // Should also have dropped the refresh token so we don't loop forever.
        let stored = await client.currentRefreshToken()
        XCTAssertNil(stored)
    }

    func testJWT401WithoutRefreshTokenSurfacesUnauthorized() async {
        let client = makeClient()
        await client.configure(serverURL: "https://mock.vikunja.io", token: Self.validJWT())

        let expiredFlag = AsyncBox<Bool>()
        await client.setOnSessionExpired { expiredFlag.set(true) }

        var refreshAttempted = false
        MockURLProtocol.requestHandler = { request in
            if (request.url?.path ?? "").contains("/user/token/refresh") {
                refreshAttempted = true
            }
            return (MockURLProtocol.makeResponse(statusCode: 401, url: request.url), Data())
        }

        do {
            let _: VTask = try await client.fetch(Endpoint.task(id: 1))
            XCTFail("Expected unauthorized")
        } catch let error as NetworkError {
            guard case .unauthorized = error else {
                return XCTFail("Expected .unauthorized, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }

        XCTAssertFalse(refreshAttempted, "Without a refresh cookie, no refresh request should be made")
        XCTAssertEqual(expiredFlag.value, true)
    }

    func testAPITokenSession401DoesNotAttemptRefresh() async {
        let client = makeClient()
        await client.configure(
            serverURL: "https://mock.vikunja.io",
            token: "tk_apikey_abcdef123456",
            refreshToken: "irrelevant" // shouldn't matter — API token sessions never refresh
        )

        let expiredFlag = AsyncBox<Bool>()
        await client.setOnSessionExpired { expiredFlag.set(true) }

        var refreshAttempted = false
        MockURLProtocol.requestHandler = { request in
            if (request.url?.path ?? "").contains("/user/token/refresh") {
                refreshAttempted = true
            }
            return (MockURLProtocol.makeResponse(statusCode: 401, url: request.url), Data())
        }

        do {
            let _: VTask = try await client.fetch(Endpoint.task(id: 1))
            XCTFail("Expected unauthorized")
        } catch let error as NetworkError {
            guard case .unauthorized = error else {
                return XCTFail("Expected .unauthorized, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }

        XCTAssertFalse(refreshAttempted, "API-token sessions must never hit the refresh endpoint")
        XCTAssertEqual(expiredFlag.value, true)
    }

    // MARK: - API token scope vs revoked token (#178)

    func testAPIToken401WithLiveProbeThrowsMissingPermissionWithoutExpiring() async {
        let client = makeClient()
        await client.configure(serverURL: "https://mock.vikunja.io", token: "tk_apikey_abcdef123456")

        let expiredFlag = AsyncBox<Bool>()
        await client.setOnSessionExpired { expiredFlag.set(true) }

        let counter = RequestCounter()
        MockURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            counter.record(
                path: path,
                authorization: request.value(forHTTPHeaderField: "Authorization") ?? "",
                cookie: nil
            )
            if path.hasSuffix("/projects") {
                return (
                    MockURLProtocol.makeResponse(statusCode: 200, url: request.url),
                    MockURLProtocol.page("[]", totalPages: 0)
                )
            }
            // The token was created without the notifications permission.
            return (MockURLProtocol.makeResponse(statusCode: 401, url: request.url), Data())
        }

        do {
            let _: [VNotification] = try await client.fetchList(Endpoint.notifications())
            XCTFail("Expected missingPermission")
        } catch let error as NetworkError {
            guard case .missingPermission = error else {
                return XCTFail("Expected .missingPermission, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }

        XCTAssertNil(expiredFlag.value, "A token that still reads projects is alive; the session must survive")
        let probes = counter.entries(forPath: VikunjaAPI.path("/projects"))
        XCTAssertEqual(probes.count, 1, "Exactly one liveness probe")
        XCTAssertEqual(
            probes.first?.authorization,
            "Bearer tk_apikey_abcdef123456",
            "The probe must use the same token that was refused"
        )
        XCTAssertEqual(counter.totalCount, 2, "Original request plus one probe, nothing else")
    }

    func testAPIToken401WithDeadProbeSurfacesUnauthorizedAndExpires() async {
        let client = makeClient()
        await client.configure(serverURL: "https://mock.vikunja.io", token: "tk_apikey_abcdef123456")

        let expiredFlag = AsyncBox<Bool>()
        await client.setOnSessionExpired { expiredFlag.set(true) }

        let counter = RequestCounter()
        MockURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            counter.record(path: path, authorization: "", cookie: nil)
            // Revoked token: every route 401s, including the probe.
            return (MockURLProtocol.makeResponse(statusCode: 401, url: request.url), Data())
        }

        do {
            let _: [VNotification] = try await client.fetchList(Endpoint.notifications())
            XCTFail("Expected unauthorized")
        } catch let error as NetworkError {
            guard case .unauthorized = error else {
                return XCTFail("Expected .unauthorized, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }

        XCTAssertEqual(expiredFlag.value, true, "A token the probe route also refuses is dead")
        XCTAssertEqual(counter.count(forPath: VikunjaAPI.path("/projects")), 1)
    }

    func testAPIToken401OnTheProbeRouteItselfExpiresWithoutProbing() async {
        let client = makeClient()
        await client.configure(serverURL: "https://mock.vikunja.io", token: "tk_apikey_abcdef123456")

        let expiredFlag = AsyncBox<Bool>()
        await client.setOnSessionExpired { expiredFlag.set(true) }

        let counter = RequestCounter()
        MockURLProtocol.requestHandler = { request in
            counter.record(path: request.url?.path ?? "", authorization: "", cookie: nil)
            return (MockURLProtocol.makeResponse(statusCode: 401, url: request.url), Data())
        }

        do {
            let _: [Project] = try await client.fetch(Endpoint.projects(page: 1, perPage: 50))
            XCTFail("Expected unauthorized")
        } catch let error as NetworkError {
            guard case .unauthorized = error else {
                return XCTFail("Expected .unauthorized, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }

        XCTAssertEqual(expiredFlag.value, true)
        XCTAssertEqual(counter.totalCount, 1, "Probing the route that just 401'd would only repeat the answer")
    }

    func testAPIToken401WithProbeTransportFailureDoesNotExpire() async {
        let client = makeClient()
        await client.configure(serverURL: "https://mock.vikunja.io", token: "tk_apikey_abcdef123456")

        let expiredFlag = AsyncBox<Bool>()
        await client.setOnSessionExpired { expiredFlag.set(true) }

        MockURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/projects") {
                throw URLError(.notConnectedToInternet)
            }
            return (MockURLProtocol.makeResponse(statusCode: 401, url: request.url), Data())
        }

        do {
            let _: [VNotification] = try await client.fetchList(Endpoint.notifications())
            XCTFail("Expected a connectivity error")
        } catch let error as NetworkError {
            XCTAssertTrue(error.isConnectivityFailure, "Expected a connectivity error, got \(error)")
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }

        XCTAssertNil(expiredFlag.value, "Not knowing whether the token is alive must never clear the Keychain")
    }

    func testConcurrentAPIToken401sShareOneProbe() async {
        let client = makeClient()
        await client.configure(serverURL: "https://mock.vikunja.io", token: "tk_apikey_abcdef123456")

        let expiredFlag = AsyncBox<Bool>()
        await client.setOnSessionExpired { expiredFlag.set(true) }

        let counter = RequestCounter()
        let probeGate = HeldRequests()
        MockURLProtocol.asynchronousRequestHandler = { request, proto in
            let path = request.url?.path ?? ""
            counter.record(path: path, authorization: "", cookie: nil)
            if path.hasSuffix("/projects") {
                // Hold the probe open until both 401s have queued behind it.
                probeGate.hold(proto, url: request.url)
                return
            }
            proto.complete(response: MockURLProtocol.makeResponse(statusCode: 401, url: request.url), data: Data())
        }

        let outcomes = OutcomeBox()
        let firstDone = Task {
            do {
                let _: [VNotification] = try await client.fetchList(Endpoint.notifications())
                outcomes.append(nil)
            } catch {
                outcomes.append(error)
            }
        }
        let secondDone = Task {
            do {
                let _: [VNotification] = try await client.fetchList(Endpoint.notifications())
                outcomes.append(nil)
            } catch {
                outcomes.append(error)
            }
        }

        let probeHeld = await probeGate.waitUntilHeld(count: 1)
        XCTAssertTrue(probeHeld, "The first 401 should have started a probe that the mock is holding")
        // Release the probe only once the second 401 has actually joined it.
        // Released any earlier, the second caller could legitimately start a
        // probe of its own and the shared-probe assertion below would be
        // testing a race rather than the client.
        let secondJoined = await waitUntil { await client.tokenProbeWaiterCount == 1 }
        XCTAssertTrue(secondJoined, "The second 401 should be parked on the first caller's probe")
        probeGate.releaseAll(statusCode: 200, data: MockURLProtocol.page("[]", totalPages: 0))
        await firstDone.value
        await secondDone.value

        XCTAssertEqual(outcomes.errors.count, 2)
        for error in outcomes.errors {
            guard case NetworkError.missingPermission? = error as? NetworkError else {
                return XCTFail("Expected .missingPermission, got \(String(describing: error))")
            }
        }

        XCTAssertNil(expiredFlag.value)
        XCTAssertEqual(counter.count(forPath: VikunjaAPI.path("/projects")), 1, "Both 401s must share one probe")
    }

    // MARK: - Callback contract

    func testRefreshFiresOnTokensUpdatedCallback() async throws {
        let client = makeClient()
        let originalJWT = Self.validJWT()
        let refreshedJWT = Self.validJWT(payloadOverride: ["exp": 8_888_888_888])
        await client.configure(
            serverURL: "https://mock.vikunja.io",
            token: originalJWT,
            refreshToken: "refresh-old"
        )

        let captured = AsyncBox<(token: String, refresh: String?)>()
        await client.setOnTokensUpdated { token, refresh in
            captured.set((token: token, refresh: refresh))
        }

        let counter = RequestCounter()
        MockURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            counter.record(path: path, authorization: "", cookie: nil)
            if path.hasSuffix("/user/token/refresh") {
                return (
                    MockURLProtocol.makeResponse(
                        statusCode: 200,
                        url: request.url,
                        headers: ["Set-Cookie": "vikunja_refresh_token=refresh-new; Path=/; HttpOnly"]
                    ),
                    #"{"token":"\#(refreshedJWT)"}"#.data(using: .utf8)!
                )
            }
            let attempt = counter.count(forPath: path)
            if attempt == 1 {
                return (MockURLProtocol.makeResponse(statusCode: 401, url: request.url), Data())
            }
            return (
                MockURLProtocol.makeResponse(statusCode: 200, url: request.url),
                Self.sampleTaskJSON(id: 1)
            )
        }

        let _: VTask = try await client.fetch(Endpoint.task(id: 1))

        let result = captured.value
        XCTAssertEqual(result?.token, refreshedJWT)
        XCTAssertEqual(result?.refresh, "refresh-new")
    }

    // MARK: - Edge cases surfaced by PR review

    /// Real `HTTPURLResponse.allHeaderFields` is `[AnyHashable: Any]` whose
    /// values may be `NSString`. Cookie capture must still work in that case.
    func testStringHeadersNormalisesMixedKeyValueTypes() {
        let raw: [AnyHashable: Any] = [
            "Set-Cookie": "vikunja_refresh_token=value1; Path=/",
            "X-Foo" as NSString: "swift-string-value",
            "X-Bar": "nsstring-value" as NSString,
            // NSString key + NSString value — the previous `as? [String: String]`
            // cast in `captureRefreshCookie` would silently drop this one even
            // though Foundation can deliver it from a real response.
            "X-Baz" as NSString: "both-ns" as NSString,
            // Non-string values should be skipped rather than crashing.
            "X-Ignored": 42,
        ]

        let normalised = APIClient.stringHeaders(from: raw)
        XCTAssertEqual(normalised["Set-Cookie"], "vikunja_refresh_token=value1; Path=/")
        XCTAssertEqual(normalised["X-Foo"], "swift-string-value")
        XCTAssertEqual(normalised["X-Bar"], "nsstring-value")
        XCTAssertEqual(normalised["X-Baz"], "both-ns")
        XCTAssertNil(normalised["X-Ignored"])
    }

    /// Transport failure during refresh (offline, timeout, DNS) must not be
    /// mistaken for an auth failure. Previously this called `expireSession()`
    /// and bounced users to the login screen over a momentary network blip.
    func testTransportErrorDuringRefreshDoesNotExpireSession() async {
        let client = makeClient()
        await client.configure(
            serverURL: "https://mock.vikunja.io",
            token: Self.validJWT(),
            refreshToken: "refresh-token-1"
        )

        let expiredFlag = AsyncBox<Bool>()
        await client.setOnSessionExpired { expiredFlag.set(true) }

        MockURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/user/token/refresh") {
                // Simulate offline mid-refresh.
                throw URLError(.notConnectedToInternet)
            }
            return (MockURLProtocol.makeResponse(statusCode: 401, url: request.url), Data())
        }

        do {
            let _: VTask = try await client.fetch(Endpoint.task(id: 1))
            XCTFail("Expected the transport error to propagate")
        } catch let error as NetworkError {
            // Either .networkUnavailable or .unknown — what matters is that
            // we did NOT silently swallow the failure as .unauthorized.
            if case .unauthorized = error {
                XCTFail("Transport error during refresh must not surface as .unauthorized")
            }
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }

        XCTAssertNotEqual(
            expiredFlag.value,
            true,
            "Session must survive a transient refresh failure"
        )
        let stillStored = await client.currentRefreshToken()
        XCTAssertEqual(
            stillStored,
            "refresh-token-1",
            "Refresh token must not be dropped on transport error so the next attempt can succeed"
        )
    }

    /// A 5xx from the refresh endpoint is transient — let the caller retry the
    /// original request later rather than killing the session.
    func testServerErrorDuringRefreshDoesNotExpireSession() async {
        let client = makeClient()
        await client.configure(
            serverURL: "https://mock.vikunja.io",
            token: Self.validJWT(),
            refreshToken: "refresh-token-1"
        )

        let expiredFlag = AsyncBox<Bool>()
        await client.setOnSessionExpired { expiredFlag.set(true) }

        MockURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/user/token/refresh") {
                return (MockURLProtocol.makeResponse(statusCode: 500, url: request.url), Data())
            }
            return (MockURLProtocol.makeResponse(statusCode: 401, url: request.url), Data())
        }

        do {
            let _: VTask = try await client.fetch(Endpoint.task(id: 1))
            XCTFail("Expected server error to propagate")
        } catch let error as NetworkError {
            if case .unauthorized = error {
                XCTFail("5xx during refresh must not surface as .unauthorized")
            }
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }

        XCTAssertNotEqual(expiredFlag.value, true)
    }

    /// If the retried request also returns 401 (server raced the rotation, or
    /// the freshly-issued JWT is somehow already invalid), we still need to
    /// notify session-expired so AppState can surface the login screen instead
    /// of leaving the user stuck on a broken-but-not-flagged session.
    func testRetriedRequestAlso401FiresSessionExpired() async {
        let client = makeClient()
        let originalJWT = Self.validJWT()
        let refreshedJWT = Self.validJWT(payloadOverride: ["exp": 9_000_000_000])
        await client.configure(
            serverURL: "https://mock.vikunja.io",
            token: originalJWT,
            refreshToken: "refresh-1"
        )

        let expiredFlag = AsyncBox<Bool>()
        await client.setOnSessionExpired { expiredFlag.set(true) }

        MockURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/user/token/refresh") {
                let resp = MockURLProtocol.makeResponse(
                    statusCode: 200,
                    url: request.url,
                    headers: ["Set-Cookie": "vikunja_refresh_token=refresh-2; Path=/"]
                )
                return (resp, #"{"token":"\#(refreshedJWT)"}"#.data(using: .utf8)!)
            }
            // Every call to the original endpoint 401s, even after refresh.
            return (MockURLProtocol.makeResponse(statusCode: 401, url: request.url), Data())
        }

        do {
            let _: VTask = try await client.fetch(Endpoint.task(id: 1))
            XCTFail("Expected unauthorized")
        } catch let error as NetworkError {
            guard case .unauthorized = error else {
                return XCTFail("Expected .unauthorized, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }

        XCTAssertEqual(
            expiredFlag.value,
            true,
            "Persistent 401 after a successful refresh must escalate to session expiry"
        )
    }

    // MARK: - Helpers

    /// Builds a JWT-shaped token. We never verify signatures — only the
    /// three-segments + base64-decodable-payload shape matters to APIClient.
    // MARK: - Sharing the session with the widget

    /// The widget refreshes the JWT on its own and Vikunja rotates the cookie
    /// each time, so the app must refresh with the cookie in the shared store,
    /// not the one it read at launch, or it signs itself out.
    func testRefreshSpendsTheCookieTheWidgetRotated() async throws {
        let client = makeClient()
        let refreshedJWT = Self.validJWT(payloadOverride: ["exp": 9_999_999_999])
        await client.configure(serverURL: "https://mock.vikunja.io", token: Self.validJWT(), refreshToken: "stale")
        await client.setStoredSessionProvider { (Self.validJWT(), "rotated-by-widget") }
        let counter = RequestCounter()

        MockURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
            counter.record(path: path, authorization: auth, cookie: request.value(forHTTPHeaderField: "Cookie"))
            if path.hasSuffix("/user/token/refresh") {
                return (MockURLProtocol.makeResponse(statusCode: 200, url: request.url),
                        Data(#"{"token":"\#(refreshedJWT)"}"#.utf8))
            }
            let status = auth == "Bearer \(refreshedJWT)" ? 200 : 401
            return (MockURLProtocol.makeResponse(statusCode: status, url: request.url), Self.sampleTaskJSON(id: 1))
        }

        let task: VTask = try await client.fetch(Endpoint.task(id: 1))
        XCTAssertEqual(task.id, 1)
        let refreshCalls = counter.entries(forPath: VikunjaAPI.path("/user/token/refresh"))
        XCTAssertEqual(refreshCalls.map(\.cookie), ["vikunja_refresh_token=rotated-by-widget"])
    }

    /// If the widget spends the cookie while the app's refresh is in flight,
    /// the app's refresh is rejected. It must adopt the pair the widget stored
    /// instead of sending the user to the login screen.
    func testLosingTheRefreshRaceToTheWidgetAdoptsItsTokens() async throws {
        let client = makeClient()
        let widgetJWT = Self.validJWT(payloadOverride: ["exp": 9_999_999_999])
        await client.configure(serverURL: "https://mock.vikunja.io", token: Self.validJWT(), refreshToken: "refresh-1")
        let store = StoredSession(token: Self.validJWT(), refreshToken: "refresh-1")
        await client.setStoredSessionProvider { store.value }
        let expired = ExpectationFlag()
        await client.setOnSessionExpired { expired.set() }

        MockURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/user/token/refresh") {
                store.value = (widgetJWT, "refresh-widget")
                return (MockURLProtocol.makeResponse(statusCode: 401, url: request.url), Data())
            }
            let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
            let status = auth == "Bearer \(widgetJWT)" ? 200 : 401
            return (MockURLProtocol.makeResponse(statusCode: status, url: request.url), Self.sampleTaskJSON(id: 1))
        }

        let task: VTask = try await client.fetch(Endpoint.task(id: 1))
        XCTAssertEqual(task.id, 1)
        XCTAssertFalse(expired.isSet, "Losing the race to the widget is not an expired session")
        let refreshToken = await client.currentRefreshToken()
        XCTAssertEqual(refreshToken, "refresh-widget")
    }

    /// Vikunja (2.9.1) answers 500, not 401, to the loser of two refreshes
    /// spending one cookie at the same instant. The app adopts the widget's
    /// pair instead of showing a server error.
    func testASimultaneousRefreshWithTheWidgetAdoptsItsTokens() async throws {
        let client = makeClient()
        let failedJWT = Self.validJWT()
        let widgetJWT = Self.validJWT(payloadOverride: ["exp": 9_999_999_999])
        await client.configure(serverURL: "https://mock.vikunja.io", token: failedJWT, refreshToken: "refresh-1")
        let store = StoredSequence([(failedJWT, "refresh-1")])
        await client.setStoredSessionProvider { store.next() }

        MockURLProtocol.requestHandler = { request in
            if request.url?.path.hasSuffix("/user/token/refresh") == true {
                store.replace(with: [(widgetJWT, "refresh-widget")])
                return (MockURLProtocol.makeResponse(statusCode: 500, url: request.url), Data())
            }
            let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
            let status = auth == "Bearer \(widgetJWT)" ? 200 : 401
            return (MockURLProtocol.makeResponse(statusCode: status, url: request.url), Self.sampleTaskJSON(id: 1))
        }

        let task: VTask = try await client.fetch(Endpoint.task(id: 1))
        XCTAssertEqual(task.id, 1)
    }

    /// A new cookie beside the JWT that just failed is a pair caught between
    /// its two keychain writes. Adopting it retried with the dead JWT and
    /// signed the user out; the client must wait for the token to move too.
    func testAPairCaughtMidWriteIsNotAdopted() async throws {
        let client = makeClient()
        let failedJWT = Self.validJWT()
        let widgetJWT = Self.validJWT(payloadOverride: ["exp": 9_999_999_999])
        await client.configure(serverURL: "https://mock.vikunja.io", token: failedJWT, refreshToken: "refresh-1")
        let store = StoredSequence([(failedJWT, "refresh-1")])
        await client.setStoredSessionProvider { store.next() }
        let expired = ExpectationFlag()
        await client.setOnSessionExpired { expired.set() }

        MockURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/user/token/refresh") {
                // The first poll sees the cookie written but not the token.
                store.replace(with: [(failedJWT, "refresh-widget"), (widgetJWT, "refresh-widget")])
                return (MockURLProtocol.makeResponse(statusCode: 401, url: request.url), Data())
            }
            let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
            let status = auth == "Bearer \(widgetJWT)" ? 200 : 401
            return (MockURLProtocol.makeResponse(statusCode: status, url: request.url), Self.sampleTaskJSON(id: 1))
        }

        let task: VTask = try await client.fetch(Endpoint.task(id: 1))
        XCTAssertEqual(task.id, 1)
        XCTAssertFalse(expired.isSet)
        let token = await client.currentToken()
        XCTAssertEqual(token, widgetJWT)
    }

    private static func validJWT(payloadOverride: [String: Any] = [:]) -> String {
        let header = base64URL(Data(#"{"alg":"HS256"}"#.utf8))
        var payload: [String: Any] = ["sub": "1", "exp": 1_700_000_000]
        for (k, v) in payloadOverride {
            payload[k] = v
        }
        let payloadData = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
        let body = base64URL(payloadData)
        let sig = base64URL(Data("sig".utf8))
        return "\(header).\(body).\(sig)"
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func sampleTaskJSON(id: Int) -> Data {
        #"""
        {
            "id": \#(id),
            "title": "Task \#(id)",
            "done": false,
            "priority": 0,
            "project_id": 1,
            "created": "2026-03-15T08:00:00Z",
            "updated": "2026-03-15T08:00:00Z"
        }
        """#.data(using: .utf8)!
    }
}

// MARK: - Test-local concurrency helpers

/// Thread-safe value collector used to capture closure callbacks fired from
/// actor methods or background mocks.
private final class AsyncBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T?

    var value: T? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func set(_ value: T) {
        lock.lock()
        defer { lock.unlock() }
        stored = value
    }
}

/// Records the requests that hit MockURLProtocol so refresh-flow tests can
/// assert on the sequence (path → which attempt → which Authorization/Cookie).
private final class RequestCounter: @unchecked Sendable {
    struct Entry {
        let authorization: String
        let cookie: String?
    }

    private let lock = NSLock()
    private var perPath: [String: [Entry]] = [:]
    private var total = 0

    var totalCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return total
    }

    func record(path: String, authorization: String, cookie: String?) {
        lock.lock()
        defer { lock.unlock() }
        perPath[path, default: []].append(Entry(authorization: authorization, cookie: cookie))
        total += 1
    }

    func count(forPath path: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return perPath[path]?.count ?? 0
    }

    func entries(forPath path: String) -> [Entry] {
        lock.lock()
        defer { lock.unlock() }
        return perPath[path] ?? []
    }
}

/// Collects the errors (or nil for success) of concurrently finishing tasks.
private final class OutcomeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Error?] = []

    var errors: [Error?] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func append(_ error: Error?) {
        lock.lock()
        defer { lock.unlock() }
        stored.append(error)
    }
}

/// Parks in-flight mock requests so a test can release them together.
private final class HeldRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var held: [(MockURLProtocol, URL?)] = []

    func hold(_ proto: MockURLProtocol, url: URL?) {
        lock.lock()
        defer { lock.unlock() }
        held.append((proto, url))
    }

    /// Polls until at least `count` requests are parked. Returns `false` if
    /// that never happens within the bound, so a test can fail on the
    /// precondition instead of carrying on into an assertion that then fails
    /// for a confusing reason.
    func waitUntilHeld(count: Int) async -> Bool {
        await waitUntil { [self] in lock.withLock { held.count } >= count }
    }

    func releaseAll(statusCode: Int, data: Data) {
        let toRelease = lock.withLock { () -> [(MockURLProtocol, URL?)] in
            let copy = held
            held = []
            return copy
        }
        for (proto, url) in toRelease {
            proto.complete(response: MockURLProtocol.makeResponse(statusCode: statusCode, url: url), data: data)
        }
    }
}

/// Polls `condition` every 10ms for up to two seconds. Returns whether it
/// became true, so tests can assert the state they were waiting for rather
/// than sleeping for a fixed time and hoping the other side got there.
private func waitUntil(_ condition: () async -> Bool) async -> Bool {
    for _ in 0 ..< 200 {
        if await condition() {
            return true
        }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return false
}

/// A stand-in for the shared keychain pair the widget writes to.
private final class StoredSession: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: (token: String?, refreshToken: String?)

    init(token: String?, refreshToken: String?) {
        stored = (token, refreshToken)
    }

    var value: (token: String?, refreshToken: String?) {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

private final class ExpectationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var isSet: Bool { lock.withLock { flag } }
    func set() { lock.withLock { flag = true } }
}

/// Hands out stored pairs in order, then keeps returning the last one, so a
/// test can say exactly what each read of the shared store sees.
private final class StoredSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [(token: String?, refreshToken: String?)]

    init(_ pairs: [(token: String?, refreshToken: String?)]) {
        queue = pairs
    }

    func replace(with pairs: [(token: String?, refreshToken: String?)]) {
        lock.withLock { queue = pairs }
    }

    func next() -> (token: String?, refreshToken: String?) {
        lock.withLock {
            queue.count > 1 ? queue.removeFirst() : queue[0]
        }
    }
}
