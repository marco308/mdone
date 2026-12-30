import Foundation

/// Gives the widgets a Vikunja API token of their own, so they do not have to
/// spend the refresh cookie the app signs in with.
///
/// Vikunja rotates that cookie on every use. When a widget spent it and the
/// reply was lost, the new cookie never arrived and the app was signed out. An
/// API token is not rotated, so there is nothing to lose.
///
/// Only password and single sign-on sessions need one. Someone who signed in
/// with an API token already has a token that never rotates. When a token
/// cannot be created the widgets carry on with `WidgetSessionRefresher`.
actor WidgetTokenService {
    static let shared = WidgetTokenService()

    /// The least the widgets need, checked against 2.5.0 and 2.8.0:
    /// `tasks.read_all` for Today, Upcoming, Overdue and labels,
    /// `projects_views_tasks.read_all` for projects and saved filters, and
    /// `tasks.update` to tick a task off. 2.5.0 also wants `tasks.read_one`
    /// for that `PATCH`, and answers 401 without it.
    static let permissions = [
        "tasks": ["read_all", "read_one", "update"],
        "projects_views_tasks": ["read_all"],
    ]

    /// Vikunja requires an expiry date. A year, renewed once half of it is
    /// gone, means a token left behind by a deleted app dies on its own while
    /// one in use never runs out.
    static let lifetime: TimeInterval = 365 * 24 * 60 * 60
    static let renewalMargin = lifetime / 2

    /// How long to wait between attempts, so a server that refuses is not
    /// asked again on every refresh.
    static let retryInterval: TimeInterval = 10 * 60

    /// Everything needed to talk to the server as the signed-in user, taken
    /// before a sign-out clears it.
    struct Session {
        fileprivate let client: APIClient
        fileprivate let title: String
    }

    private let session: URLSession
    private let baseRetryDelay: UInt64
    private let authService: AuthService

    /// Bumped when a session ends, so a token created for it is not stored
    /// for whoever signs in next.
    private var generation = 0
    private var isCreating = false
    private var isRevoking = false
    private var nextAttempt = Date.distantPast

    init(
        session: URLSession = .shared,
        baseRetryDelay: UInt64 = 1_000_000_000,
        authService: AuthService = .shared
    ) {
        self.session = session
        self.baseRetryDelay = baseRetryDelay
        self.authService = authService
    }

    // MARK: - Creating

    /// Makes sure the widgets hold a working token, creating or renewing it if
    /// needed. Costs nothing when they already do. Call it straight after a
    /// successful refresh, while the login is known to be fresh.
    func ensureToken() async {
        guard !isCreating, !isRevoking,
              let serverURL = authService.getServerURL(),
              let login = authService.getToken(), JWTHelpers.isJWT(login)
        else { return }
        isCreating = true
        defer { isCreating = false }
        let startedIn = generation

        guard await needsToken(for: serverURL), generation == startedIn, Date() >= nextAttempt else { return }
        nextAttempt = Date().addingTimeInterval(Self.retryInterval)

        // No refresh cookie: this client must never spend it, and a 401 here
        // must not end the app's session.
        guard let session = await makeSession(serverURL: serverURL, login: login, refreshToken: nil) else { return }
        let request = APITokenCreateRequest(
            title: session.title,
            permissions: Self.permissions,
            expiresAt: Date().addingTimeInterval(Self.lifetime)
        )
        guard let created: APITokenResponse = try? await session.client.send(Endpoint.createAPIToken, body: request)
        else { return }

        let stored = generation == startedIn && WidgetTokenStore.save(WidgetToken(
            id: created.id, token: created.token, serverURL: serverURL, expiresAt: request.expiresAt
        ))
        guard stored else {
            try? await session.client.delete(Endpoint.deleteAPIToken(id: created.id))
            return
        }
        WidgetTokenStore.rejectedID = nil
        // Whatever else this device left on the account: the token this one
        // replaces, one a sign-out could not revoke, or one whose creation
        // reply was lost.
        await deleteTokens(in: session, except: created.id)
    }

    private func needsToken(for serverURL: String) async -> Bool {
        guard let current = WidgetTokenStore.usable(for: serverURL),
              current.expiresAt.timeIntervalSinceNow > Self.renewalMargin
        else { return true }
        guard WidgetTokenStore.rejectedID == current.id else { return false }

        // A widget was answered 401. That can also come from a proxy in front
        // of the server, so ask again before replacing a token that works.
        let client = APIClient(session: session, baseRetryDelay: baseRetryDelay)
        await client.configure(serverURL: serverURL, token: current.token)
        do {
            let _: [VTask] = try await client.fetchList(Endpoint.allTasks(page: 1, perPage: 1))
            WidgetTokenStore.rejectedID = nil
            return false
        } catch NetworkError.unauthorized {
            return true
        } catch {
            return false
        }
    }

    // MARK: - Ending a session

    /// Forgets the token on this device. Returns what `revoke` needs to delete
    /// it from the server as well, or nil when this login has none to delete.
    /// Call it before the credentials are cleared.
    @discardableResult
    func endSession() async -> Session? {
        generation += 1
        nextAttempt = .distantPast
        WidgetTokenStore.delete()

        guard let serverURL = authService.getServerURL(),
              let login = authService.getToken(), JWTHelpers.isJWT(login)
        else { return nil }
        // The login has often expired by now, so this client may renew it. It
        // is the last use of the cookie: the app is signing out.
        return await makeSession(serverURL: serverURL, login: login, refreshToken: authService.getRefreshToken())
    }

    /// Deletes this device's tokens from the server after a sign-out. An API
    /// token cannot delete itself, so this uses the login that just ended. If
    /// the server cannot be reached the token stays until the next sign-in
    /// from this device clears it up, or until it expires.
    func revoke(_ session: Session) async {
        isRevoking = true
        defer { isRevoking = false }
        await deleteTokens(in: session, except: nil)
    }

    // MARK: - Helpers

    private func deleteTokens(in session: Session, except keptID: Int64?) async {
        guard let tokens: [APITokenSummary] = try? await session.client.fetchAllPages({ page, perPage in
            Endpoint.apiTokens(page: page, perPage: perPage)
        }) else { return }
        for token in tokens where token.title == session.title && token.id != keptID {
            try? await session.client.delete(Endpoint.deleteAPIToken(id: token.id))
        }
    }

    private func makeSession(serverURL: String, login: String, refreshToken: String?) async -> Session? {
        guard let deviceID = WidgetTokenStore.deviceID() else { return nil }
        // Read now: a sign-out deletes the headers before the token is revoked.
        let proxyHeaders = SharedProxyHeaderStore.get(for: serverURL)
        let client = APIClient(session: session, baseRetryDelay: baseRetryDelay)
        await client.configure(
            serverURL: serverURL, token: login, refreshToken: refreshToken, proxyHeaders: proxyHeaders
        )
        return Session(client: client, title: Self.title(deviceID: deviceID))
    }

    /// What the token is called in Vikunja's settings. It names the app for
    /// whoever reads that list, and the device so ours can be found again.
    static func title(deviceID: String) -> String {
        "mDone widgets (\(deviceID))"
    }
}
