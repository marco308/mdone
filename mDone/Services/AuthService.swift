import Foundation
import Security

actor AuthService {
    static let shared = AuthService()

    private let serverURLKey = "com.mdone.serverURL"
    private let tokenKeychainKey = StorageScope.keychainAccount("com.mdone.apiToken")
    private let refreshTokenKeychainKey = StorageScope.keychainAccount("com.mdone.refreshToken")

    /// The server URL lives here rather than in `UserDefaults.standard`
    /// directly so that unit tests get a scratch copy (see `StorageScope`).
    nonisolated private var defaults: UserDefaults {
        StorageScope.appDefaults
    }

    init() {
        // The keychain outlives a test process, unlike the scratch defaults,
        // so a test run starts by clearing what the last one left.
        if StorageScope.isHostingUnitTests {
            clearSession()
            SharedProxyHeaderStore.delete()
            WidgetTokenStore.deleteDeviceID()
        }
    }

    // MARK: - Server URL (UserDefaults)

    nonisolated func getServerURL() -> String? {
        defaults.string(forKey: serverURLKey)
    }

    nonisolated func saveServerURL(_ url: String) {
        defaults.set(url, forKey: serverURLKey)
        SharedKeys.sharedDefaults.set(url, forKey: SharedKeys.serverURLKey)
    }

    nonisolated func clearServerURL() {
        defaults.removeObject(forKey: serverURLKey)
        SharedKeys.sharedDefaults.removeObject(forKey: SharedKeys.serverURLKey)
    }

    // MARK: - API Token (Keychain)

    /// The shared copy first: the widget renews the JWT on its own and
    /// writes only there (see `WidgetSessionRefresher`).
    nonisolated func getToken() -> String? {
        SharedTokenStore.get() ?? readKeychain(account: tokenKeychainKey)
    }

    nonisolated func saveToken(_ token: String) {
        writeKeychain(account: tokenKeychainKey, value: token)
        // Reads prefer the shared copy, so one that failed to update must go
        // rather than outlive the token that replaced it (another account's,
        // say). The widget then asks to sign in instead of using it.
        if !SharedTokenStore.save(token) {
            SharedTokenStore.delete()
        }
    }

    nonisolated func deleteToken() {
        deleteKeychain(account: tokenKeychainKey)
        SharedTokenStore.delete()
    }

    // MARK: - Refresh Token (Keychain)

    /// Shared with the widget so it can renew the JWT while the app is not
    /// running. Vikunja rotates the cookie on every refresh, so the shared
    /// copy, which either side may have rotated, wins over the private one.
    nonisolated func getRefreshToken() -> String? {
        SharedTokenStore.getRefreshToken() ?? readKeychain(account: refreshTokenKeychainKey)
    }

    /// Copies the private credentials into the shared store for builds that
    /// kept them private, and only where the shared item is missing: the
    /// widget may have rotated the shared pair, and writing the private copy
    /// back over it would hand both sides a spent cookie.
    nonisolated func shareCredentialsIfMissing() {
        if SharedTokenStore.get() == nil, let token = readKeychain(account: tokenKeychainKey) {
            SharedTokenStore.save(token)
        }
        if SharedTokenStore.getRefreshToken() == nil,
           let refreshToken = readKeychain(account: refreshTokenKeychainKey)
        {
            SharedTokenStore.saveRefreshToken(refreshToken)
        }
    }

    nonisolated func saveRefreshToken(_ token: String) {
        writeKeychain(account: refreshTokenKeychainKey, value: token)
        // As in `saveToken`: a stale shared cookie would win over this one.
        if !SharedTokenStore.saveRefreshToken(token) {
            SharedTokenStore.deleteRefreshToken()
        }
    }

    nonisolated func deleteRefreshToken() {
        deleteKeychain(account: refreshTokenKeychainKey)
        SharedTokenStore.deleteRefreshToken()
    }

    // MARK: - Auth State

    nonisolated func isAuthenticated() -> Bool {
        getServerURL() != nil && getToken() != nil
    }

    /// Clears the session credentials (JWT + refresh token) but keeps the
    /// server URL so the user only has to re-enter their password. Use this
    /// when the session expires unexpectedly; use `clearAll()` for a deliberate
    /// user-initiated logout.
    nonisolated func clearSession() {
        FilteredWidgetStore.clear()
        WidgetTokenStore.delete()
        deleteToken()
        deleteRefreshToken()
    }

    nonisolated func clearAll() {
        clearServerURL()
        clearSession()
        SharedProxyHeaderStore.delete()
    }

    // MARK: - Keychain helpers

    nonisolated private func readKeychain(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        guard status == errSecSuccess, let data = result as? Data else {
            return nil
        }

        return String(data: data, encoding: .utf8)
    }

    nonisolated private func writeKeychain(account: String, value: String) {
        deleteKeychain(account: account)

        guard let data = value.data(using: .utf8) else { return }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]

        SecItemAdd(query as CFDictionary, nil)
    }

    nonisolated private func deleteKeychain(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: account
        ]

        SecItemDelete(query as CFDictionary)
    }
}
