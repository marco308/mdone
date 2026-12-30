import Foundation

/// Renews the Vikunja JWT from the widget extension, so a widget keeps
/// working while the app is not running.
///
/// This is the fallback. Widgets normally use a token of their own
/// (`WidgetToken`), which needs no renewing, and only get here when the app
/// could not create one or the server no longer accepts it.
///
/// The pair lives in `SharedTokenStore`, shared with the app. Vikunja rotates
/// the refresh cookie on every use, so two things matter:
/// - one refresh at a time inside this process, because the widget fetches
///   several lists in parallel and each would otherwise spend the cookie;
/// - a rejected refresh is checked against the store before it counts as a
///   lost session, because the app may have spent the cookie meanwhile and
///   stored a newer pair.
///
/// This never deletes credentials: signing out is the app's call.
///
/// One window cannot be closed here, and is why `WidgetToken` exists: if the
/// system kills the extension after the server has rotated the cookie but
/// before the new one reaches the keychain, the cookie is lost for both
/// processes and the user has to sign in again.
actor WidgetSessionRefresher {
    static let shared = WidgetSessionRefresher()

    static let cookieName = "vikunja_refresh_token"

    private var inFlight: Task<String, Error>?

    /// Returns a token to retry with after `failedToken` was answered 401.
    /// Throws `WidgetDataError.unauthorized` when there is no way to renew it.
    func token(replacing failedToken: String, serverURL: String, session: URLSession) async throws -> String {
        if let current = SharedTokenStore.get(), current != failedToken {
            return current
        }
        if let inFlight {
            return try await inFlight.value
        }
        let task = Task<String, Error> {
            defer { self.inFlight = nil }
            return try await self.refresh(serverURL: serverURL, session: session)
        }
        inFlight = task
        return try await task.value
    }

    private func refresh(serverURL: String, session: URLSession) async throws -> String {
        guard let sentCookie = SharedTokenStore.getRefreshToken() else {
            throw WidgetDataError.unauthorized
        }
        let base = serverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: base + VikunjaAPI.path("/user/token/refresh")) else {
            throw WidgetDataError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("\(Self.cookieName)=\(sentCookie)", forHTTPHeaderField: "Cookie")
        // The keychain holds the cookie, not this process's cookie jar, which
        // can hold one the app has since spent.
        request.httpShouldHandleCookies = false

        let (data, response) = try await request.vikunjaData(using: session, serverURL: serverURL)
        guard let http = response as? HTTPURLResponse else { throw WidgetDataError.requestFailed }

        switch http.statusCode {
        case 200 ... 299:
            guard let body = try? JSONDecoder().decode(RefreshResponse.self, from: data) else {
                throw WidgetDataError.requestFailed
            }
            // Only write over the cookie this refresh spent. If the store no
            // longer holds it, the user signed out (or the app signed in
            // again) meanwhile, and writing back would undo that.
            guard SharedTokenStore.getRefreshToken() == sentCookie else {
                guard let token = SharedTokenStore.get() else { throw WidgetDataError.unauthorized }
                return token
            }
            // The JWT first, then the cookie: the app treats a changed cookie
            // as "the widget won the race" and adopts the stored JWT with it,
            // so the cookie must never be newer than the token beside it.
            SharedTokenStore.save(body.token)
            if let rotated = Self.rotatedCookie(from: http, url: url) {
                SharedTokenStore.saveRefreshToken(rotated)
            }
            return body.token
        case 401, 403:
            // The app may have spent the cookie while this request was out,
            // and stores the new pair only once its own response lands.
            if let token = try await tokenFromRaceWinner(sentCookie: sentCookie) { return token }
            throw WidgetDataError.unauthorized
        case 500 ... 599:
            // What Vikunja answers (2.9.1) when the app spends the same cookie
            // at the same instant. Otherwise a real server error.
            if let token = try await tokenFromRaceWinner(sentCookie: sentCookie) { return token }
            throw WidgetDataError.requestFailed
        default:
            throw WidgetDataError.requestFailed
        }
    }

    /// The token the app stored after spending `sentCookie` first, if it does
    /// so within about a second. The app writes the token before the cookie,
    /// so a changed cookie means the token beside it is the new one.
    private func tokenFromRaceWinner(sentCookie: String) async throws -> String? {
        for attempt in 0 ..< 4 {
            if attempt > 0 { try await Task.sleep(nanoseconds: 300_000_000) }
            if let stored = SharedTokenStore.getRefreshToken(), stored != sentCookie,
               let token = SharedTokenStore.get()
            {
                return token
            }
        }
        return nil
    }

    private struct RefreshResponse: Decodable {
        let token: String
    }

    /// `allHeaderFields` carries `NSString`s, so bridge each header before
    /// handing them to `HTTPCookie`, which ignores what it cannot read.
    static func rotatedCookie(from response: HTTPURLResponse, url: URL) -> String? {
        var headers: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            guard let key = key as? String else { continue }
            if let value = value as? String {
                headers[key] = value
            } else if let value = value as? NSString {
                headers[key] = value as String
            }
        }
        let cookie = HTTPCookie.cookies(withResponseHeaderFields: headers, for: url)
            .first { $0.name == cookieName }
        guard let value = cookie?.value, !value.isEmpty else { return nil }
        return value
    }
}
