import Foundation

actor APIClient {
    private let session: URLSession
    private let decoder: JSONDecoder
    private let encoder: JSONEncoder
    private var serverURL: String?
    private var apiToken: String?
    private var refreshToken: String?
    private var draftProxyHeaders: ProxyHeaders?
    private var isJWTSession: Bool = false

    /// Whether a request is currently being retried after a transient failure.
    /// Callers can observe this to show retry state in the UI.
    private(set) var isRetrying: Bool = false

    private let maxRetries = 3
    /// Base of the exponential backoff, in nanoseconds: 1s, then 2s, then 4s.
    /// Injectable so tests can exercise the retry paths without spending seven
    /// real seconds per request, which also kept requests in flight long after
    /// the test that started them had finished.
    private let baseRetryDelay: UInt64

    /// Total nanoseconds this client has actually spent in retry backoff.
    ///
    /// Read by the backoff test so it can assert the injected delay was honoured
    /// instead of timing the run: an absolute wall-clock bound only measures how
    /// busy the machine is, and failed on a loaded CI runner. Cumulative and
    /// monotonic, so it stays meaningful with several requests in flight.
    private(set) var retryBackoffApplied: UInt64 = 0

    private static let refreshCookieName = "vikunja_refresh_token"

    /// Per-request timeout, in seconds. URLSession's 60s default is far too
    /// long here: a network that drops packets rather than refusing the
    /// connection (VPN down, server off the LAN) burned 60s on every one of the
    /// four attempts, leaving the UI on a loading spinner for minutes (issue
    /// #144). 20s is still generous for a self-hosted Vikunja on a slow link.
    static let requestTimeout: TimeInterval = 20

    /// Fired when the access token (and optionally its refresh cookie) change
    /// because of a `/login` response or a refresh-on-401. Callers should
    /// persist both to the keychain so the new credentials survive relaunch.
    private var onTokensUpdated: (@Sendable (_ token: String, _ refreshToken: String?) -> Void)?

    /// Fired when a 401 cannot be recovered via refresh (no refresh token,
    /// API-token session, or refresh itself returned 401). Callers should
    /// clear the session and present the login screen.
    private var onSessionExpired: (@Sendable () -> Void)?

    /// Reads the token pair the widget shares (`SharedTokenStore`). The widget
    /// renews the JWT on its own and Vikunja rotates the refresh cookie each
    /// time, so the copy held here can go stale while the app is suspended.
    private var storedSession: (@Sendable () -> (token: String?, refreshToken: String?))?

    /// Deduplicates concurrent refresh attempts. The first 401-handler kicks
    /// off the refresh; subsequent handlers `await` the same task instead of
    /// racing each other with the now-invalidated cookie.
    private var inFlightRefresh: Task<Void, Error>?

    /// Single-flight for `probeAPITokenLiveness()`, same reasoning as
    /// `inFlightRefresh`: several requests can 401 at once right after launch
    /// and one probe answers for all of them.
    private var inFlightTokenProbe: Task<Bool, Error>?

    /// How many callers are currently parked on `inFlightTokenProbe` waiting
    /// for someone else's probe to answer. Read by the single-flight test so it
    /// can release a held probe only once the second 401 has actually joined
    /// it, instead of sleeping and hoping.
    private(set) var tokenProbeWaiterCount = 0

    /// The route used to tell a revoked API token from one that merely lacks a
    /// permission. Login proves a token by fetching projects, so no token that
    /// cannot read projects ever gets past the login screen. A 401 here means
    /// the token itself is dead; a 200 here after a 401 elsewhere means the
    /// token is alive and the other route was simply not granted (#178).
    private static let tokenLivenessEndpoint = Endpoint.projects(page: 1, perPage: 1)

    static let shared = APIClient()

    init(session: URLSession = .shared, baseRetryDelay: UInt64 = 1_000_000_000) {
        self.session = session
        self.baseRetryDelay = baseRetryDelay

        decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let dateFormatter = ISO8601DateFormatter()
        dateFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let fallbackFormatter = ISO8601DateFormatter()
        fallbackFormatter.formatOptions = [.withInternetDateTime]
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let dateString = try container.decode(String.self)
            if dateString == "0001-01-01T00:00:00Z" {
                return Date.distantPast
            }
            if let date = dateFormatter.date(from: dateString) {
                return date
            }
            if let date = fallbackFormatter.date(from: dateString) {
                return date
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Cannot decode date: \(dateString)")
        }

        encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
    }

    func configure(
        serverURL: String,
        token: String,
        refreshToken: String? = nil,
        proxyHeaders: ProxyHeaders? = nil
    ) {
        self.serverURL = serverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        apiToken = token
        self.refreshToken = refreshToken
        draftProxyHeaders = proxyHeaders
        isJWTSession = JWTHelpers.isJWT(token)
    }

    func clearCredentials() {
        serverURL = nil
        apiToken = nil
        refreshToken = nil
        draftProxyHeaders = nil
        isJWTSession = false
    }

    func setOnTokensUpdated(_ handler: @Sendable @escaping (_ token: String, _ refreshToken: String?) -> Void) {
        onTokensUpdated = handler
    }

    func setOnSessionExpired(_ handler: @Sendable @escaping () -> Void) {
        onSessionExpired = handler
    }

    func setStoredSessionProvider(_ provider: @Sendable @escaping () -> (token: String?, refreshToken: String?)) {
        storedSession = provider
    }

    /// Test/inspection hook for the currently stored refresh token.
    func currentRefreshToken() -> String? {
        refreshToken
    }

    /// Test/inspection hook for the currently stored access token.
    func currentToken() -> String? {
        apiToken
    }

    private func buildRequest(for endpoint: Endpoint) throws -> URLRequest {
        guard let serverURL else { throw NetworkError.invalidURL }

        var urlString = serverURL + endpoint.path
        if let queryItems = endpoint.queryItems {
            var components = URLComponents(string: urlString)
            components?.queryItems = queryItems
            urlString = components?.url?.absoluteString ?? urlString
        }

        guard let url = URL(string: urlString) else {
            throw NetworkError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = endpoint.method.rawValue
        request.timeoutInterval = APIClient.requestTimeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        // Pre-login requests configure the client with an empty token so a base
        // URL exists. Without the isEmpty guard that sends a literal
        // "Authorization: Bearer " with nothing after it. Vikunja ignores it,
        // because /info, /login and the OIDC callback sit outside its JWT
        // middleware, but a forward-auth proxy in front of it (Authelia,
        // Cloudflare Access, nginx auth_request) can reject the malformed
        // header, which would look like the server being unreachable.
        if let apiToken, !apiToken.isEmpty {
            request.setValue("Bearer \(apiToken)", forHTTPHeaderField: "Authorization")
        }

        return request
    }

    // MARK: - Retry Logic

    /// Determines whether a given error is transient and eligible for retry.
    private func isRetryableError(_ error: Error) -> Bool {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost:
                return true
            default:
                return false
            }
        }
        return false
    }

    /// Determines whether an HTTP status code is retryable (429 or 5xx).
    private func isRetryableStatusCode(_ statusCode: Int) -> Bool {
        statusCode == 429 || (500 ... 599).contains(statusCode)
    }

    /// Extracts the Retry-After delay from an HTTP response, if present.
    /// Returns the delay in nanoseconds, or nil if the header is not present.
    private func retryAfterDelay(from response: HTTPURLResponse) -> UInt64? {
        guard let retryAfter = response.value(forHTTPHeaderField: "Retry-After") else {
            return nil
        }
        // Retry-After can be seconds (integer) or an HTTP-date; we handle seconds only.
        if let seconds = Double(retryAfter), seconds > 0 {
            return UInt64(seconds * 1_000_000_000)
        }
        return nil
    }

    /// Performs an HTTP request with exponential backoff retry for transient failures.
    /// Returns the raw `(Data, HTTPURLResponse)` from the successful attempt.
    private func performRequest(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let serverURL else { throw NetworkError.invalidURL }
        let proxyHeaders = draftProxyHeaders
        var lastError: Error?

        for attempt in 0 ... maxRetries {
            do {
                let (data, response) = try await request.vikunjaData(
                    using: session, serverURL: serverURL, proxyHeaders: proxyHeaders
                )

                guard let httpResponse = response as? HTTPURLResponse else {
                    throw NetworkError.unknown(URLError(.badServerResponse))
                }

                // Auto-capture the refresh cookie whenever the server sets it
                // (login + refresh both emit it; the old value is invalidated).
                captureRefreshCookie(from: httpResponse, requestURL: request.url)

                // If the status code is retryable and we have retries left, back off and retry.
                if isRetryableStatusCode(httpResponse.statusCode), attempt < maxRetries {
                    let delay: UInt64 = if httpResponse.statusCode == 429,
                                           let retryDelay = retryAfterDelay(from: httpResponse)
                    {
                        retryDelay
                    } else {
                        // Exponential backoff: 1s, 2s, 4s
                        baseRetryDelay * (1 << UInt64(attempt))
                    }

                    isRetrying = true
                    #if DEBUG
                    print(
                        "[mDone] Retrying request (attempt \(attempt + 1)/\(maxRetries)) after \(delay / 1_000_000_000)s — HTTP \(httpResponse.statusCode)"
                    )
                    #endif
                    retryBackoffApplied += delay
                    try await Task.sleep(nanoseconds: delay)
                    continue
                }

                isRetrying = false
                return (data, httpResponse)

            } catch let error as NetworkError {
                // NetworkError thrown by our own guard (e.g. bad server response) — do not retry
                isRetrying = false
                throw error
            } catch {
                if isRetryableError(error), attempt < maxRetries {
                    let delay = baseRetryDelay * (1 << UInt64(attempt))
                    isRetrying = true
                    #if DEBUG
                    print(
                        "[mDone] Retrying request (attempt \(attempt + 1)/\(maxRetries)) after \(delay / 1_000_000_000)s — \(error.localizedDescription)"
                    )
                    #endif
                    retryBackoffApplied += delay
                    try await Task.sleep(nanoseconds: delay)
                    lastError = error
                    continue
                }

                isRetrying = false

                // Map URLError to NetworkError for non-retryable or exhausted
                // network errors. This has to cover every connectivity code, not
                // just `.notConnectedToInternet`: an unreachable server used to
                // surface as `.unknown`, which hid it from callers checking for
                // connectivity failures and gave the user a generic banner
                // instead of "can't reach the server" (issue #144).
                if let urlError = error as? URLError {
                    throw NetworkError.from(urlError)
                }
                throw NetworkError.unknown(error)
            }
        }

        isRetrying = false

        // All retries exhausted — surface the appropriate error
        if let lastError {
            if let urlError = lastError as? URLError {
                throw NetworkError.from(urlError)
            }
            throw NetworkError.unknown(lastError)
        }
        // Should not reach here, but guard against it
        throw NetworkError.unknown(URLError(.unknown))
    }

    /// Handles the HTTP response status codes and returns the data for successful responses.
    /// Throws appropriate NetworkError for error status codes.
    ///
    /// 304 Not Modified counts as success: Vikunja answers a task `PATCH` that
    /// changes nothing with it, and an empty body. A caller that needs the
    /// object back uses `sendUnlessUnchanged`, which tells that case apart.
    private func handleResponse(data: Data, httpResponse: HTTPURLResponse) throws -> Data {
        switch httpResponse.statusCode {
        case 200 ... 299, Self.notModified:
            data
        case 401:
            throw NetworkError.unauthorized
        case 429:
            throw NetworkError.rateLimited
        default:
            let apiError = try? decoder.decode(APIError.self, from: data)
            throw NetworkError.fromResponse(statusCode: httpResponse.statusCode, apiError: apiError)
        }
    }

    // MARK: - Refresh

    /// Runs the request once, and if it returns 401 attempts a single token
    /// refresh + retry. Falls back to surfacing `.unauthorized` and notifying
    /// `onSessionExpired` if recovery isn't possible.
    private func executeWithRefresh(
        _ build: () throws -> URLRequest
    ) async throws -> (Data, HTTPURLResponse) {
        let request = try build()
        let (data, httpResponse) = try await performRequest(request)

        // Fast path: not unauthorized, return as-is.
        if httpResponse.statusCode != 401 {
            return (data, httpResponse)
        }

        // API-token session. Vikunja answers 401 both for a revoked token and
        // for a route the token was never granted, so the status alone cannot
        // say whether the session is over. Ask a route every token has before
        // logging the user out: a token created without, say, the
        // notifications permission used to be kicked to the login screen by
        // the first notification fetch after launch (#178).
        guard isJWTSession else {
            if request.url?.path == Self.tokenLivenessPath {
                notifySessionExpired()
                return (data, httpResponse)
            }
            if try await probeAPITokenLiveness() {
                throw NetworkError.missingPermission
            }
            notifySessionExpired()
            return (data, httpResponse)
        }

        // JWT with no refresh capability — let the caller see it.
        guard refreshToken != nil else {
            notifySessionExpired()
            return (data, httpResponse)
        }

        // Try to refresh the JWT once. Snapshot the token we used so we can
        // tell whether a concurrent caller already refreshed for us while we
        // were awaiting elsewhere.
        let tokenBeforeRefresh = apiToken
        do {
            try await sharedRefresh()
        } catch NetworkError.unauthorized {
            // The server explicitly rejected the refresh — session is truly
            // unrecoverable, kick the user to login.
            notifySessionExpired()
            return (data, httpResponse)
        } catch {
            // Transient failure during refresh (offline, timeout, 5xx) — don't
            // wipe the session. Surface the underlying error so the UI can show
            // "try again" instead of bouncing to the login screen.
            throw error
        }

        // If neither our refresh nor a concurrent one updated the token, the
        // session is unrecoverable.
        guard apiToken != tokenBeforeRefresh else {
            notifySessionExpired()
            return (data, httpResponse)
        }

        // Rebuild the request so the new bearer token is attached, then retry.
        let retryRequest = try build()
        let (retryData, retryResponse) = try await performRequest(retryRequest)

        // If the retry also 401s (server raced the rotation, or the new token
        // is somehow already invalid), don't loop — treat the session as
        // unrecoverable so AppState shows the login screen.
        if retryResponse.statusCode == 401 {
            notifySessionExpired()
        }
        return (retryData, retryResponse)
    }

    /// Path of `tokenLivenessEndpoint`, for recognising the probe route when it
    /// is the request that 401'd in the first place.
    private static let tokenLivenessPath = tokenLivenessEndpoint.path

    /// Whether the current API token is still accepted by the server.
    ///
    /// Returns `true` when the liveness route answers 2xx and `false` when it
    /// answers 401. Any other outcome (transport failure, 5xx, rate limit)
    /// throws the matching `NetworkError` rather than guessing, because a
    /// wrong "dead" verdict clears the Keychain, which is far worse than
    /// showing a connectivity error and letting the caller retry.
    private func probeAPITokenLiveness() async throws -> Bool {
        if let inFlightTokenProbe {
            tokenProbeWaiterCount += 1
            defer { tokenProbeWaiterCount -= 1 }
            return try await inFlightTokenProbe.value
        }
        let task = Task<Bool, Error> { [self] in
            defer { self.inFlightTokenProbe = nil }
            let request = try buildRequest(for: Self.tokenLivenessEndpoint)
            let (data, response) = try await performRequest(request)
            if response.statusCode == 401 {
                return false
            }
            _ = try handleResponse(data: data, httpResponse: response)
            return true
        }
        inFlightTokenProbe = task
        return try await task.value
    }

    /// Single-flight wrapper around `performRefresh()`. Concurrent callers
    /// `await` the same in-flight task so they don't each try to spend the
    /// already-rotated refresh cookie.
    ///
    /// `inFlightRefresh` is cleared from inside the task body, not from the
    /// awaiter, so that if the awaiting caller's task is cancelled mid-await
    /// the in-flight ref stays set until the actual refresh finishes — a
    /// second caller can't slip in and start a duplicate refresh.
    private func sharedRefresh() async throws {
        if let inFlightRefresh {
            try await inFlightRefresh.value
            return
        }
        // APIClient.shared lives for the app's lifetime, so a strong capture
        // here is safe; weak self previously silently no-op'd on a nil self
        // which would have masked a real bug.
        let task = Task<Void, Error> { [self] in
            defer { self.inFlightRefresh = nil }
            try await performRefresh()
        }
        inFlightRefresh = task
        try await task.value
    }

    /// Calls Vikunja's refresh endpoint with the stored refresh-token cookie.
    /// - Throws `NetworkError.unauthorized` *only* when the server itself
    ///   rejects the refresh (401/403, malformed response, missing config).
    /// - Transport errors (offline, timeouts, 5xx) are surfaced unchanged so
    ///   `executeWithRefresh` can distinguish "session is dead" from "network
    ///   hiccup" and avoid bouncing users to login over a momentary outage.
    private func performRefresh() async throws {
        // Spend the newest cookie: the widget may have rotated the one we hold.
        if let stored = storedSession?().refreshToken {
            refreshToken = stored
        }
        let sentRefreshToken = refreshToken
        let failedToken = apiToken
        do {
            try await requestRefresh()
        } catch {
            // Losing a race with the widget for the cookie: Vikunja answers 401
            // when the widget spent it first, and 500 when both arrive at once
            // (seen on 2.9.1). The widget stores the new pair once its response
            // lands, so adopt that rather than reporting either. A transport
            // failure is not a lost race and goes straight back.
            guard Self.mayHaveLostRefreshRace(error),
                  let stored = await rotatedStoredSession(replacing: sentRefreshToken, failedToken: failedToken)
            else { throw error }
            apiToken = stored.token
            refreshToken = stored.refreshToken
            isJWTSession = JWTHelpers.isJWT(stored.token)
        }
    }

    private static func mayHaveLostRefreshRace(_ error: Error) -> Bool {
        switch error {
        case NetworkError.unauthorized: true
        case let NetworkError.serverError(statusCode, _): (500 ... 599).contains(statusCode)
        default: false
        }
    }

    /// Waits briefly for the widget to store the pair it won a refresh race
    /// with: the server rejects the loser before the winner has decoded its
    /// response and written the keychain.
    ///
    /// Both halves must have moved on: a new cookie beside the JWT that just
    /// failed is a pair caught mid-write, not one to adopt.
    private func rotatedStoredSession(
        replacing sent: String?, failedToken: String?
    ) async -> (token: String, refreshToken: String)? {
        guard let storedSession else { return nil }
        for attempt in 0 ..< Self.storedSessionPolls {
            if attempt > 0 {
                try? await Task.sleep(nanoseconds: Self.storedSessionPollInterval)
            }
            let stored = storedSession()
            if let token = stored.token, token != failedToken,
               let rotated = stored.refreshToken, rotated != sent
            {
                return (token, rotated)
            }
        }
        return nil
    }

    private static let storedSessionPolls = 4
    private static let storedSessionPollInterval: UInt64 = 300_000_000

    private func requestRefresh() async throws {
        guard let serverURL,
              let refreshToken,
              let url = URL(string: serverURL + Endpoint.refreshToken.path)
        else {
            throw NetworkError.unauthorized
        }

        var request = URLRequest(url: url)
        request.httpMethod = Endpoint.refreshToken.method.rawValue
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("\(Self.refreshCookieName)=\(refreshToken)", forHTTPHeaderField: "Cookie")
        // The cookie comes from the keychain; the widget rotates it too, so
        // this process's cookie jar can hold one that is already spent.
        request.httpShouldHandleCookies = false

        // URLErrors mean transport failure — wrap them as NetworkError so
        // callers see a consistent type, but keep them out of `.unauthorized`
        // so `executeWithRefresh` distinguishes "session dead" from "network
        // hiccup" and avoids bouncing the user to login over a momentary blip.
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await request.vikunjaData(
                using: session, serverURL: serverURL, proxyHeaders: draftProxyHeaders
            )
        } catch let urlError as URLError {
            if urlError.code == .notConnectedToInternet {
                throw NetworkError.networkUnavailable
            }
            throw NetworkError.unknown(urlError)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw NetworkError.unknown(URLError(.badServerResponse))
        }

        // Capture the rotated cookie even on non-2xx so a future attempt with
        // a valid cookie can still recover; the server invalidates the old one
        // either way.
        captureRefreshCookie(from: httpResponse, requestURL: url)

        switch httpResponse.statusCode {
        case 200 ... 299:
            break
        case 401, 403:
            throw NetworkError.unauthorized
        default:
            // 5xx or unexpected status — transient, let the caller retry the
            // original request later rather than expiring the session.
            throw NetworkError.serverError(statusCode: httpResponse.statusCode, message: nil)
        }

        let loginResponse: LoginResponse
        do {
            loginResponse = try decoder.decode(LoginResponse.self, from: data)
        } catch {
            // Malformed refresh response = server contract broken = treat as
            // auth failure rather than retrying with the same bad cookie.
            throw NetworkError.unauthorized
        }

        apiToken = loginResponse.token
        isJWTSession = JWTHelpers.isJWT(loginResponse.token)
        onTokensUpdated?(loginResponse.token, self.refreshToken)
    }

    /// Reads the `vikunja_refresh_token` cookie from a response and stores it.
    /// Callers that pair the cookie with a new access token (login, refresh)
    /// are responsible for firing `onTokensUpdated` so both get persisted.
    private func captureRefreshCookie(from response: HTTPURLResponse, requestURL: URL?) {
        guard let requestURL else { return }
        let headers = Self.stringHeaders(from: response.allHeaderFields)
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: headers, for: requestURL)
        guard let cookie = cookies.first(where: { $0.name == Self.refreshCookieName }),
              !cookie.value.isEmpty,
              cookie.value != refreshToken
        else { return }
        refreshToken = cookie.value
    }

    /// `HTTPURLResponse.allHeaderFields` is `[AnyHashable: Any]` and routinely
    /// contains `NSString` keys/values, which means `as? [String: String]`
    /// silently fails in production even though it works in mock tests. Bridge
    /// element-by-element so `HTTPCookie.cookies(withResponseHeaderFields:)`
    /// always sees the format it expects.
    static func stringHeaders(from raw: [AnyHashable: Any]) -> [String: String] {
        var headers: [String: String] = [:]
        for (key, value) in raw {
            guard let key = key as? String else { continue }
            if let stringValue = value as? String {
                headers[key] = stringValue
            } else if let nsStringValue = value as? NSString {
                headers[key] = nsStringValue as String
            }
        }
        return headers
    }

    private func notifySessionExpired() {
        guard let handler = onSessionExpired else { return }
        // Drop the refresh token so we don't loop forever on the same 401.
        refreshToken = nil
        handler()
    }

    // MARK: - Public API

    func fetch<T: Decodable>(_ endpoint: Endpoint) async throws -> T {
        let (data, httpResponse) = try await executeWithRefresh { try self.buildRequest(for: endpoint) }
        let responseData = try handleResponse(data: data, httpResponse: httpResponse)

        do {
            return try decoder.decode(T.self, from: responseData)
        } catch {
            throw NetworkError.decodingError(error)
        }
    }

    /// Fetches a list endpoint that answers in a single page: a project's views
    /// or users, a board's buckets. v2 wraps every list in the same envelope,
    /// so this unwraps `items` and ignores the page counts.
    func fetchList<T: Decodable>(_ endpoint: Endpoint) async throws -> [T] {
        try await fetchPage(endpoint).0
    }

    /// Fetches one page and the envelope's `total`, the number of items across
    /// every page. Live refresh reads a one-item page this way to learn
    /// whether anything changed without downloading the list (#241).
    func fetchPageWithTotal<T: Decodable>(_ endpoint: Endpoint) async throws -> (items: [T], total: Int?) {
        let page: ListPage<T> = try await decodePage(endpoint)
        return (page.items ?? [], page.total)
    }

    /// Fetches all pages of a paginated endpoint and returns the combined results.
    ///
    /// The first page says how many there are; the rest are then read a few
    /// at a time instead of one after another. Vikunja caps a page at 50
    /// tasks whatever `perPage` asks for, so a long list is many pages, and
    /// waiting for each in turn made a refresh slow on a distant server
    /// (#276). Results keep page order.
    func fetchAllPages<T: Decodable & Sendable>(
        _ endpointBuilder: (Int, Int) -> Endpoint,
        perPage: Int = 100
    ) async throws -> [T] {
        let (firstItems, totalPages) = try await fetchPage(endpointBuilder(1, perPage)) as ([T], Int)
        guard totalPages > 1, !firstItems.isEmpty else { return firstItems }

        let endpoints = (2 ... totalPages).map { endpointBuilder($0, perPage) }
        var pages = [[T]](repeating: [], count: endpoints.count)
        try await withThrowingTaskGroup(of: (Int, [T]).self) { group in
            var next = 0
            func addNext() {
                guard next < endpoints.count else { return }
                let index = next
                let endpoint = endpoints[index]
                group.addTask { try await (index, self.fetchPage(endpoint).0) }
                next += 1
            }
            for _ in 0 ..< Self.maxConcurrentPages {
                addNext()
            }
            while let (index, items) = try await group.next() {
                pages[index] = items
                addNext()
            }
        }
        return firstItems + pages.flatMap { $0 }
    }

    /// How many pages `fetchAllPages` reads at once. Enough to hide the
    /// round trips without hammering a small self-hosted server.
    static let maxConcurrentPages = 4

    /// HTTP 304 Not Modified. See `sendUnlessUnchanged`.
    static let notModified = 304

    private func fetchPage<T: Decodable>(_ endpoint: Endpoint) async throws -> ([T], Int) {
        let page: ListPage<T> = try await decodePage(endpoint)
        return (page.items ?? [], page.totalPages ?? 1)
    }

    private func decodePage<T: Decodable>(_ endpoint: Endpoint) async throws -> ListPage<T> {
        let (data, httpResponse) = try await executeWithRefresh { try self.buildRequest(for: endpoint) }
        let responseData = try handleResponse(data: data, httpResponse: httpResponse)
        do {
            return try decoder.decode(ListPage<T>.self, from: responseData)
        } catch {
            throw NetworkError.decodingError(error)
        }
    }

    func send<R: Decodable>(_ endpoint: Endpoint, body: some Encodable) async throws -> R {
        let bodyData = try encoder.encode(body)
        let (data, httpResponse) = try await executeWithRefresh {
            var request = try self.buildRequest(for: endpoint)
            request.httpBody = bodyData
            return request
        }
        let responseData = try handleResponse(data: data, httpResponse: httpResponse)

        do {
            return try decoder.decode(R.self, from: responseData)
        } catch {
            throw NetworkError.decodingError(error)
        }
    }

    /// Like `send`, but returns nil when the server answers 304 Not Modified,
    /// which Vikunja does, with no body, for a task `PATCH` that sets every
    /// field to the value it already has. Treating that as an error put up a
    /// "Something went wrong" banner when a task was rescheduled to the date
    /// it already had.
    func sendUnlessUnchanged<R: Decodable>(_ endpoint: Endpoint, body: some Encodable) async throws -> R? {
        let bodyData = try encoder.encode(body)
        let (data, httpResponse) = try await executeWithRefresh {
            var request = try self.buildRequest(for: endpoint)
            request.httpBody = bodyData
            return request
        }
        let responseData = try handleResponse(data: data, httpResponse: httpResponse)
        if httpResponse.statusCode == Self.notModified {
            return nil
        }

        do {
            return try decoder.decode(R.self, from: responseData)
        } catch {
            throw NetworkError.decodingError(error)
        }
    }

    func sendExpectingEmpty(_ endpoint: Endpoint, body: some Encodable) async throws {
        let bodyData = try encoder.encode(body)
        let (data, httpResponse) = try await executeWithRefresh {
            var request = try self.buildRequest(for: endpoint)
            request.httpBody = bodyData
            return request
        }
        _ = try handleResponse(data: data, httpResponse: httpResponse)
    }

    /// Sends a request with pre-encoded JSON body data. Used for replaying pending offline operations.
    func sendRawData(_ endpoint: Endpoint, bodyData: Data?) async throws {
        let (data, httpResponse) = try await executeWithRefresh {
            var request = try self.buildRequest(for: endpoint)
            request.httpBody = bodyData
            return request
        }
        _ = try handleResponse(data: data, httpResponse: httpResponse)
    }

    func delete(_ endpoint: Endpoint) async throws {
        let (data, httpResponse) = try await executeWithRefresh { try self.buildRequest(for: endpoint) }
        _ = try handleResponse(data: data, httpResponse: httpResponse)
    }
}
