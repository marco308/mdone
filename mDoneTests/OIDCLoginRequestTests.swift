import XCTest
@testable import mDone

/// The request that finishes an OIDC sign-in: the code the auth session
/// brought back goes to Vikunja's callback, which answers with a JWT and the
/// refresh cookie, exactly as the password login does.
///
/// The callback is on v2 like every other route. It used to be the one request
/// left on v1, because v2 registers it only while OpenID is enabled and so it
/// is missing from the `openapi.json` of a server without OIDC.
final class OIDCLoginRequestTests: XCTestCase {
    private var savedServerURL: String?

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
        savedServerURL = AuthService.shared.getServerURL()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        URLProtocol.unregisterClass(MockURLProtocol.self)
        AuthService.shared.clearSession()
        if let savedServerURL {
            AuthService.shared.saveServerURL(savedServerURL)
        } else {
            AuthService.shared.clearServerURL()
        }
        super.tearDown()
    }

    /// `completeLogin` talks to `APIClient.shared`, which is on
    /// `URLSession.shared`, so the mock has to be registered globally.
    @MainActor
    private func appState(
        callback: @escaping (URLRequest) -> (HTTPURLResponse, Data)
    ) -> AppState {
        URLProtocol.registerClass(MockURLProtocol.self)
        MockURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/info") {
                return Self.respond(200, Data(#"{"version": "v2.8.0"}"#.utf8), to: request)
            }
            if path.contains("/auth/openid/") {
                return callback(request)
            }
            return Self.respond(200, MockURLProtocol.page("[]"), to: request)
        }
        addTeardownBlock {
            await APIClient.shared.clearCredentials()
        }
        return AppState(serverInfoService: ServerInfoService(apiClient: MockURLProtocol.mockClient()))
    }

    private static func respond(
        _ status: Int,
        _ body: Data,
        headers: [String: String]? = nil,
        to request: URLRequest
    ) -> (HTTPURLResponse, Data) {
        (MockURLProtocol.makeResponse(statusCode: status, url: request.url, headers: headers), body)
    }

    private var callbackRequests: [URLRequest] {
        MockURLProtocol.capturedRequests.filter { $0.url?.path.contains("/auth/openid/") == true }
    }

    @MainActor
    func testCodeIsExchangedOnTheV2CallbackAndTheSessionKept() async throws {
        let appState = appState { request in
            Self.respond(
                200,
                Data(#"{"token":"jwt-from-oidc"}"#.utf8),
                headers: [
                    "Set-Cookie": "vikunja_refresh_token=refresh-from-oidc; Path=/api/v1/user/token/refresh; HttpOnly",
                ],
                to: request
            )
        }

        try await appState.loginWithOIDC(
            serverURL: "https://mock.vikunja.io",
            provider: "authelia",
            code: "auth-code-xyz",
            redirectURI: "mdone://oidc-callback"
        )

        let request = try XCTUnwrap(callbackRequests.first)
        XCTAssertEqual(callbackRequests.count, 1)
        XCTAssertEqual(request.url?.path, VikunjaAPI.path("/auth/openid/authelia/callback"))
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"), "the callback is unauthenticated")
        let body = try XCTUnwrap(request.decodedJSONBody)
        XCTAssertEqual(body["code"] as? String, "auth-code-xyz")
        XCTAssertEqual(
            body["redirect_url"] as? String,
            "mdone://oidc-callback",
            "must match the authorization request byte for byte, or the provider refuses the grant"
        )

        XCTAssertTrue(appState.isAuthenticated)
        XCTAssertEqual(AuthService.shared.getToken(), "jwt-from-oidc")
        XCTAssertEqual(
            AuthService.shared.getRefreshToken(),
            "refresh-from-oidc",
            "without the refresh cookie an SSO user is signed out when the first JWT expires"
        )
    }

    /// v2 reports a failed exchange as problem+json. The error keeps the
    /// server's `detail` (the setup screen shows its own wording), and nothing
    /// may be stored.
    @MainActor
    func testRejectedExchangeKeepsTheServerDetailAndStoresNothing() async {
        let appState = appState { request in
            Self.respond(
                400,
                Data(#"{"title":"Bad Request","status":400,"detail":"Could not authenticate against third party."}"#
                    .utf8),
                headers: ["Content-Type": "application/problem+json"],
                to: request
            )
        }

        do {
            try await appState.loginWithOIDC(
                serverURL: "https://mock.vikunja.io",
                provider: "authelia",
                code: "spent-code",
                redirectURI: "mdone://oidc-callback"
            )
            XCTFail("a rejected code must not sign in")
        } catch let NetworkError.serverError(statusCode, message) {
            XCTAssertEqual(statusCode, 400)
            XCTAssertEqual(message, "Could not authenticate against third party.")
        } catch {
            XCTFail("expected .serverError, got \(error)")
        }

        XCTAssertEqual(callbackRequests.first?.url?.path, VikunjaAPI.path("/auth/openid/authelia/callback"))
        XCTAssertFalse(
            MockURLProtocol.capturedRequests.contains { $0.url?.path == VikunjaAPI.path("/projects") },
            "no validation fetch without a token"
        )
        XCTAssertFalse(appState.isAuthenticated)
        XCTAssertFalse(appState.isLoading)
        XCTAssertNil(AuthService.shared.getToken())
    }
}
