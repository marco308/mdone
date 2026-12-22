import Foundation

enum SharedProxyHeaderStore {
    private static let account = StorageScope.keychainAccount("com.mdone.shared.proxyHeaders")

    private struct Record: Codable {
        let serverURL: String
        let fields: [ProxyHeaders.Field]
    }

    static func get(for serverURL: String) -> ProxyHeaders {
        guard let data = SharedTokenStore.readKeychain(for: account).data,
              let record = try? JSONDecoder().decode(Record.self, from: data),
              record.serverURL == serverURL,
              let headers = try? ProxyHeaders(validating: record.fields)
        else { return .empty }
        return headers
    }

    static func save(_ headers: ProxyHeaders, for serverURL: String) throws {
        if headers.fields.isEmpty {
            guard SharedTokenStore.readKeychain(for: account).data == nil || delete() else {
                throw StorageError.writeFailed
            }
            return
        }
        let data = try JSONEncoder().encode(Record(serverURL: serverURL, fields: headers.fields))
        guard SharedTokenStore.saveKeychain(data, for: account) else { throw StorageError.writeFailed }
    }

    @discardableResult
    static func delete() -> Bool {
        SharedTokenStore.deleteKeychain(for: account)
    }

    private enum StorageError: LocalizedError {
        case writeFailed

        var errorDescription: String? {
            String(localized: "Couldn't save custom headers in Keychain.")
        }
    }
}
