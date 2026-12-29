import XCTest
@testable import mDone

final class ProxyHeaderDraftTests: XCTestCase {
    private let mistyped = URL(string: "https://tasks.example.co")!
    private let corrected = URL(string: "https://tasks.example.com")!
    private let typed = ProxyHeaders.Field(name: "X-Proxy-Token", value: "typed")

    private func saved() throws -> ProxyHeaders {
        try ProxyHeaders(validating: [.init(name: "X-Proxy-Token", value: "saved")])
    }

    private func typedDraft(at url: URL) -> ProxyHeaderDraft {
        var draft = ProxyHeaderDraft()
        draft.move(to: url, saved: .empty)
        draft.rows = [.init(field: typed)]
        return draft
    }

    func testTypedHeadersSurviveCorrectingTheAddress() throws {
        var draft = typedDraft(at: mistyped)

        // Clearing the field on the way passes through no address at all.
        draft.move(to: nil, saved: .empty)
        draft.move(to: corrected, saved: .empty)

        XCTAssertEqual(try draft.headers(for: corrected).fields, [typed])
        XCTAssertEqual(try draft.headers(for: mistyped), .empty)
    }

    func testTypedHeadersAreNotProbedUntilTheAddressIsFinal() throws {
        var draft = typedDraft(at: mistyped)
        draft.move(to: corrected, saved: .empty)

        XCTAssertEqual(try draft.probeHeaders(for: corrected, addressIsFinal: false), .empty)
        XCTAssertEqual(try draft.probeHeaders(for: corrected, addressIsFinal: true).fields, [typed])
    }

    func testSavedHeadersNeverMoveToAnotherServer() throws {
        var draft = ProxyHeaderDraft()
        try draft.move(to: corrected, saved: saved())
        XCTAssertEqual(try draft.probeHeaders(for: corrected, addressIsFinal: false), try saved())

        draft.move(to: mistyped, saved: .empty)

        XCTAssertTrue(draft.rows.isEmpty)
        XCTAssertEqual(try draft.headers(for: mistyped), .empty)
    }

    func testSavedHeadersReplaceTypedOnesForTheirOwnServer() throws {
        var draft = typedDraft(at: mistyped)

        try draft.move(to: corrected, saved: saved())

        XCTAssertEqual(try draft.headers(for: corrected), try saved())
    }

    func testAnUnusableRowIsReported() {
        var draft = typedDraft(at: corrected)
        draft.rows.append(.init(field: .init(name: "X-Proxy-ID")))

        XCTAssertThrowsError(try draft.headers(for: corrected))
    }
}
