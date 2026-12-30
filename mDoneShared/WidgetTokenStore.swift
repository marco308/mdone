import Foundation

/// The Vikunja API token the app creates for this device's widgets.
///
/// Unlike the login the app holds, an API token is never rotated, so a widget
/// that loses the reply to a request loses nothing else. It can only read
/// tasks and tick them off: see `WidgetTokenService` for its permissions.
struct WidgetToken: Codable, Equatable {
    let id: Int64
    let token: String
    /// The server that issued it. A widget never sends it anywhere else.
    let serverURL: String
    let expiresAt: Date
}

/// Keychain storage for `WidgetToken`, shared by the app and the widgets
/// through `SharedTokenStore`. Only the app writes the token; the widgets read
/// it, and leave a note when the server refuses it.
///
/// Both items stay on this device (`ThisDeviceOnly`). Restoring a backup onto
/// a new phone must not give two phones one token, or signing out on either
/// would cut off the other's widgets.
enum WidgetTokenStore {
    private static let account = StorageScope.keychainAccount("com.mdone.shared.widgetToken")
    private static let deviceAccount = StorageScope.keychainAccount("com.mdone.shared.widgetTokenDevice")

    static func get() -> WidgetToken? {
        guard let data = SharedTokenStore.readKeychain(for: account).data else { return nil }
        return try? JSONDecoder().decode(WidgetToken.self, from: data)
    }

    /// The token, if it belongs to `serverURL` and has not expired.
    static func usable(for serverURL: String) -> WidgetToken? {
        guard let stored = get(), stored.serverURL == serverURL, stored.expiresAt > Date() else { return nil }
        return stored
    }

    @discardableResult
    static func save(_ token: WidgetToken) -> Bool {
        guard let data = try? JSONEncoder().encode(token) else { return false }
        return SharedTokenStore.saveKeychain(data, for: account, thisDeviceOnly: true)
    }

    static func delete() {
        SharedTokenStore.deleteKeychain(for: account)
        rejectedID = nil
    }

    /// The id of a token the server answered 401. The widget cannot replace
    /// it, so it leaves this for the app to look into.
    static var rejectedID: Int64? {
        get { (SharedKeys.sharedDefaults.object(forKey: SharedKeys.rejectedWidgetTokenKey) as? NSNumber)?.int64Value }
        set { SharedKeys.sharedDefaults.set(
            newValue.map(NSNumber.init(value:)),
            forKey: SharedKeys.rejectedWidgetTokenKey
        ) }
    }

    /// Tells this device's tokens apart from another device's on the same
    /// account. Outlives a sign-out, so a token that could not be revoked then
    /// can still be found later. Nil when the keychain cannot keep it.
    static func deviceID() -> String? {
        if let data = SharedTokenStore.readKeychain(for: deviceAccount).data,
           let id = String(data: data, encoding: .utf8)
        {
            return id
        }
        let id = String(UUID().uuidString.prefix(8))
        return SharedTokenStore.saveKeychain(Data(id.utf8), for: deviceAccount, thisDeviceOnly: true) ? id : nil
    }

    /// Only for the unit tests. One left in the keychain by an earlier build
    /// makes macOS ask for permission to read it, which hangs the run.
    static func deleteDeviceID() {
        SharedTokenStore.deleteKeychain(for: deviceAccount)
    }
}
