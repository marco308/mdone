import Foundation
import Security

/// Keychain-backed store for the Vikunja API token shared between the main
/// app and the widget extension. Replaces the old copy in the app group
/// UserDefaults — preferences are written to disk in cleartext, so the token
/// now lives in a keychain item instead.
///
/// On iOS the app group ID (`group.com.mdone.app`) doubles as a keychain
/// access group — Apple includes `com.apple.security.application-groups`
/// entries in an app's keychain access group list, so both the app and the
/// widget extension can read the item without a keychain-sharing entitlement
/// (see "Sharing access to keychain items among a collection of apps").
/// macOS behaves the same way, but only in the data protection keychain, so
/// the Mac opts into it explicitly. Before the Mac widget extension (#240)
/// the Mac kept this item in the legacy file-based keychain with no access
/// group; `save` scrubs that copy once the shared one is written, and the
/// app re-saves the token on every launch (`AppState.checkAuth`), so existing
/// Mac users move over without signing in again.
enum SharedTokenStore {
    private static let account = StorageScope.keychainAccount("com.mdone.shared.apiToken")

    /// The `vikunja_refresh_token` cookie, shared so the widget can renew an
    /// expired JWT without the app (the JWT only lasts minutes). Vikunja
    /// rotates the cookie on every refresh, so this item is the one source of
    /// truth for both processes: whoever refreshes writes the new pair here.
    private static let refreshAccount = StorageScope.keychainAccount("com.mdone.shared.refreshToken")

    private static func sharedQuery(account: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: account,
            kSecAttrAccessGroup as String: SharedKeys.appGroupID,
        ]
        #if os(macOS)
        query[kSecUseDataProtectionKeychain as String] = true
        #endif
        return query
    }

    #if os(macOS)
    /// The pre-#240 Mac item: the app's own file-based keychain, no access
    /// group. Also the fallback for builds signed without a team (CI's
    /// ad-hoc signed test host), which the data protection keychain rejects
    /// with `errSecMissingEntitlement`. The widget never needs this copy: any
    /// build that ships the widget is properly signed.
    ///
    /// The explicit `false` matters: with the key left out, a delete on a
    /// team-signed Mac also matched the shared data protection item, so
    /// scrubbing the old copy wiped the token just saved.
    static var legacyMacQuery: [String: Any] { legacyQuery(account: account) }

    private static func legacyQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: false,
        ]
    }
    #endif

    static func get() -> String? {
        let (token, status) = read(account: account)
        if let token { return token }
        // Migrate only when the item is genuinely absent. Any other status
        // (entitlement or configuration problems) must not touch the legacy
        // copy: it may be the only working credential source.
        guard status == errSecItemNotFound else { return nil }
        return migrateLegacyToken()
    }

    @discardableResult
    static func save(_ token: String) -> Bool {
        guard write(token, account: account) else { return false }
        // Scrub the pre-1.6.3 cleartext copy only once the keychain write
        // actually succeeded, so the token is never lost from both places.
        SharedKeys.sharedDefaults.removeObject(forKey: SharedKeys.apiTokenKey)
        return true
    }

    // MARK: - Refresh token

    static func getRefreshToken() -> String? {
        read(account: refreshAccount).value
    }

    @discardableResult
    static func saveRefreshToken(_ token: String) -> Bool {
        write(token, account: refreshAccount)
    }

    static func deleteRefreshToken() {
        remove(account: refreshAccount)
    }

    // MARK: - Keychain access

    private static func read(account: String) -> (value: String?, status: OSStatus) {
        var query = sharedQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: AnyObject?
        var status = SecItemCopyMatching(query as CFDictionary, &result)
        #if os(macOS)
        if status == errSecMissingEntitlement {
            var legacy = legacyQuery(account: account)
            legacy[kSecReturnData as String] = true
            legacy[kSecMatchLimit as String] = kSecMatchLimitOne
            status = SecItemCopyMatching(legacy as CFDictionary, &result)
        }
        #endif
        guard status == errSecSuccess, let data = result as? Data else { return (nil, status) }
        return (String(data: data, encoding: .utf8), status)
    }

    private static func write(_ token: String, account: String) -> Bool {
        guard let data = token.data(using: .utf8) else { return false }

        var status = upsert(data, query: sharedQuery(account: account))
        #if os(macOS)
        if status == errSecMissingEntitlement {
            status = upsert(data, query: legacyQuery(account: account))
        } else if status == errSecSuccess {
            // The shared item landed, so the pre-#240 copy is now redundant.
            SecItemDelete(legacyQuery(account: account) as CFDictionary)
        }
        #endif
        return status == errSecSuccess
    }

    private static func remove(account: String) {
        SecItemDelete(sharedQuery(account: account) as CFDictionary)
        #if os(macOS)
        SecItemDelete(legacyQuery(account: account) as CFDictionary)
        #endif
    }

    /// Update-or-add so a failed write can never leave us with no token at
    /// all; the old item stays in place unless the new value lands.
    private static func upsert(_ data: Data, query: [String: Any]) -> OSStatus {
        let update: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = query
            // AfterFirstUnlock so widget refreshes keep working after a reboot
            // once the device has been unlocked; same policy as AuthService.
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            status = SecItemAdd(addQuery as CFDictionary, nil)
        }
        return status
    }

    static func delete() {
        remove(account: account)
        // Deliberate credential removal (logout/session expiry): scrub the
        // pre-1.6.3 cleartext copy too, wherever it might still linger.
        SharedKeys.sharedDefaults.removeObject(forKey: SharedKeys.apiTokenKey)
    }

    /// Releases before 1.6.3 kept the token in the app group UserDefaults.
    /// Move it into the keychain the first time the app or the widget looks
    /// for it; `save` removes the cleartext copy once the keychain write
    /// succeeds, and leaves it in place otherwise so the credential survives.
    private static func migrateLegacyToken() -> String? {
        guard let legacy = SharedKeys.sharedDefaults.string(forKey: SharedKeys.apiTokenKey) else {
            return nil
        }
        save(legacy)
        return legacy
    }
}
