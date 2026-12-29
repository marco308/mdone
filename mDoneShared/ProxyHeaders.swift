import Foundation

struct ProxyHeaders: Equatable, Sendable {
    struct Field: Codable, Equatable, Sendable {
        var name = ""
        var value = ""
    }

    static let empty = ProxyHeaders(fields: [])
    let fields: [Field]

    private static let nameCharacters = Set(
        "!#$%&'*+-.^_`|~0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
            .utf8
    )
    private static let reservedNames: Set<String> = [
        "authorization", "connection", "content-length", "content-type", "cookie", "host",
        "proxy-authorization", "transfer-encoding",
    ]

    private init(fields: [Field]) {
        self.fields = fields
    }

    init(validating fields: [Field]) throws {
        let whitespace = CharacterSet(charactersIn: " \t")
        var names: Set<String> = []
        var validated: [Field] = []
        for field in fields {
            let name = field.name.trimmingCharacters(in: whitespace)
            let value = field.value.trimmingCharacters(in: whitespace)
            if name.isEmpty, value.isEmpty { continue }
            guard !name.isEmpty, !value.isEmpty else { throw ValidationError.incompleteField }
            guard name.utf8.allSatisfy(Self.nameCharacters.contains) else { throw ValidationError.invalidName }
            guard value.utf8.allSatisfy({ $0 == 9 || (32 ... 126).contains($0) }) else {
                throw ValidationError.invalidValue
            }
            let canonicalName = name.lowercased()
            guard !Self.reservedNames.contains(canonicalName) else { throw ValidationError.reservedName(name) }
            guard names.insert(canonicalName).inserted else { throw ValidationError.duplicateName(name) }
            validated.append(Field(name: name, value: value))
        }
        self.init(fields: validated)
    }
}

extension ProxyHeaders {
    enum ValidationError: LocalizedError {
        case incompleteField
        case invalidName
        case invalidValue
        case reservedName(String)
        case duplicateName(String)

        var errorDescription: String? {
            switch self {
            case .incompleteField:
                String(localized: "Enter both a name and a value for each custom header.")
            case .invalidName:
                String(localized: "Enter a valid HTTP header name.")
            case .invalidValue:
                String(localized: "Custom header values must use single-line ASCII text.")
            case let .reservedName(name):
                String(localized: "mDone manages the \(name) header automatically.")
            case let .duplicateName(name):
                String(localized: "Enter the \(name) header only once.")
            }
        }
    }
}
