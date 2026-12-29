import Foundation

/// The custom proxy headers on the setup screen, and which server they are for.
///
/// Pure, so the rules about when a secret may follow the user to another
/// server address can be tested without the view.
struct ProxyHeaderDraft: Equatable {
    struct Row: Identifiable, Equatable {
        let id = UUID()
        var field = ProxyHeaders.Field()
    }

    private(set) var server: URL?
    /// True while the rows came from the keychain, which ties them to `server`.
    private(set) var isSaved = false
    var rows: [Row] = []

    /// Follows the server address to `url`, where `saved` is what the keychain
    /// holds for it.
    ///
    /// Saved headers belong to one server and never move to another. Headers
    /// just typed in belong to whichever server the user is setting up, so
    /// they stay when the address is corrected.
    mutating func move(to url: URL?, saved: ProxyHeaders) {
        server = url
        guard isSaved || !saved.fields.isEmpty else { return }
        rows = saved.fields.map { Row(field: $0) }
        isSaved = !saved.fields.isEmpty
    }

    /// The headers to sign in to `url` with. Throws when a row is not usable.
    func headers(for url: URL) throws -> ProxyHeaders {
        guard server == url else { return .empty }
        return try ProxyHeaders(validating: rows.map(\.field))
    }

    /// The headers for the automatic check of what sign-in `url` offers.
    ///
    /// That check runs while the address is still being typed, so it can reach
    /// a half-typed or mistyped host. Typed headers are held back until the
    /// address is finished.
    func probeHeaders(for url: URL, addressIsFinal: Bool) throws -> ProxyHeaders {
        let all = try headers(for: url)
        return isSaved || addressIsFinal ? all : .empty
    }
}
