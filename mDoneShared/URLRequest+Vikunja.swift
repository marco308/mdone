import Foundation

extension URLRequest {
    /// A setup draft, including an empty one, takes precedence over Keychain.
    func vikunjaData(
        using session: URLSession,
        serverURL: String,
        proxyHeaders: ProxyHeaders? = nil
    ) async throws -> (Data, URLResponse) {
        guard let server = URL(string: serverURL), matchesOrigin(of: server) else {
            return try await session.data(for: self)
        }
        let headers = proxyHeaders ?? SharedProxyHeaderStore.get(for: serverURL)
        guard !headers.fields.isEmpty else { return try await session.data(for: self) }
        return try await session.data(for: applying(headers), delegate: VikunjaRequestDelegate(headers: headers))
    }

    private func applying(_ headers: ProxyHeaders) -> URLRequest {
        var request = self
        request.cachePolicy = .reloadIgnoringLocalCacheData
        for field in headers.fields {
            request.setValue(field.value, forHTTPHeaderField: field.name)
        }
        return request
    }

    private func matchesOrigin(of originalURL: URL?) -> Bool {
        guard let originalURL, let url,
              let scheme = originalURL.scheme?.lowercased(), scheme == url.scheme?.lowercased(),
              let host = originalURL.host?.lowercased(), host == url.host?.lowercased()
        else { return false }
        let defaultPort = scheme == "https" ? 443 : 80
        return (originalURL.port ?? defaultPort) == (url.port ?? defaultPort)
    }

    func vikunjaRedirect(from originalURL: URL?, proxyHeaders: ProxyHeaders) -> URLRequest? {
        guard matchesOrigin(of: originalURL) else { return nil }
        return applying(proxyHeaders)
    }
}

private final class VikunjaRequestDelegate: NSObject, URLSessionDataDelegate {
    let headers: ProxyHeaders

    init(headers: ProxyHeaders) {
        self.headers = headers
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(request.vikunjaRedirect(from: task.originalRequest?.url, proxyHeaders: headers))
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        willCacheResponse proposedResponse: CachedURLResponse,
        completionHandler: @escaping @Sendable (CachedURLResponse?) -> Void
    ) {
        completionHandler(nil)
    }
}
