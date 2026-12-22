import XCTest
@testable import mDone

final class ProxyHeadersTests: XCTestCase {
    func testNormalizesNamesAndValuesAndIgnoresBlankRows() throws {
        let headers = try ProxyHeaders(validating: [
            .init(),
            .init(name: " X-Proxy-ID ", value: " abc "),
            .init(name: "X-Proxy-Secret", value: "Bearer def"),
        ])

        XCTAssertEqual(headers.fields, [
            .init(name: "X-Proxy-ID", value: "abc"),
            .init(name: "X-Proxy-Secret", value: "Bearer def"),
        ])
    }

    func testRejectsIncompleteInvalidAndReservedFields() {
        let invalid: [ProxyHeaders.Field] = [
            .init(name: "X-Proxy-ID"),
            .init(value: "secret"),
            .init(name: "X-Proxy:ID", value: "abc"),
            .init(name: "X-Proxy-ID", value: "abc\r\nX-Other: def"),
            .init(name: "authorization", value: "different token"),
            .init(name: "Host", value: "other.example.com"),
            .init(name: "Cookie", value: "session=abc"),
        ]
        for field in invalid {
            XCTAssertThrowsError(try ProxyHeaders(validating: [field]))
        }
    }

    func testRejectsDuplicateNamesRegardlessOfCase() {
        XCTAssertThrowsError(try ProxyHeaders(validating: [
            .init(name: "X-Proxy-ID", value: "abc"),
            .init(name: "x-proxy-id", value: "def"),
        ]))
    }

    func testRequestUsesSavedHeadersUnlessSetupSuppliesADraft() async throws {
        let serverURL = "https://mock.vikunja.io"
        let saved = try ProxyHeaders(validating: [.init(name: "X-Proxy-Token", value: "saved")])
        let draft = try ProxyHeaders(validating: [.init(name: "X-Proxy-Token", value: "draft")])
        let previous = SharedProxyHeaderStore.get(for: serverURL)
        addTeardownBlock { try SharedProxyHeaderStore.save(previous, for: serverURL) }
        try SharedProxyHeaderStore.save(saved, for: serverURL)

        MockURLProtocol.reset()
        defer { MockURLProtocol.reset() }
        MockURLProtocol.requestHandler = { request in
            (MockURLProtocol.makeResponse(statusCode: 200, url: request.url), Data())
        }
        let session = MockURLProtocol.mockSession()
        let request = URLRequest(url: try XCTUnwrap(URL(string: serverURL + VikunjaAPI.path("/info"))))
        let unrelated = URLRequest(url: try XCTUnwrap(URL(string: "https://other.example.com")))

        _ = try await request.vikunjaData(using: session, serverURL: serverURL)
        _ = try await request.vikunjaData(using: session, serverURL: serverURL, proxyHeaders: draft)
        _ = try await request.vikunjaData(using: session, serverURL: serverURL, proxyHeaders: .empty)
        _ = try await unrelated.vikunjaData(using: session, serverURL: serverURL)

        XCTAssertEqual(
            MockURLProtocol.capturedRequests.map { $0.value(forHTTPHeaderField: "X-Proxy-Token") },
            ["saved", "draft", nil, nil]
        )
    }
}
