import CryptoKit
import Foundation

struct WidgetListSource: Codable, Hashable, Identifiable {
    enum Kind: String, Codable {
        case project
        case label
        case savedFilter
    }

    let scope: String
    let kind: Kind
    let itemID: Int64
    let title: String
    let viewID: Int64?

    var id: String { "\(scope).\(kind.rawValue).\(itemID)" }

    /// Use the same ID across reloads, while keeping equal IDs from other
    /// accounts or instances out of the widget's cached selection.
    static func accountScope(serverURL: String, userID: Int64) -> String {
        Data(SHA256.hash(data: Data("\(serverURL):\(userID)".utf8))).base64EncodedString()
    }

    var requestPath: String? {
        switch kind {
        case .project, .savedFilter:
            // Through the list view, so a project keeps the order its list
            // shows in the app, and a saved filter its own filters and order.
            guard let viewID else { return nil }
            return "/projects/\(itemID)/views/\(viewID)/tasks"
        case .label:
            return "/tasks"
        }
    }

    var serverFilter: String? {
        switch kind {
        case .project: "done = false"
        case .label: "labels = \(itemID) && done = false"
        case .savedFilter: nil
        }
    }
}

struct FilteredWidgetData: Codable {
    let sourceID: String
    let tasks: [WidgetTask]
    let lastUpdated: Date
}

enum FilteredWidgetStore {
    private static let catalogKey = "com.mdone.shared.widgetSources"
    private static let snapshotPrefix = "com.mdone.shared.filteredWidget."
    private static var defaults: UserDefaults { SharedKeys.sharedDefaults }

    static var sources: [WidgetListSource] {
        guard let data = defaults.data(forKey: catalogKey) else { return [] }
        return (try? JSONDecoder().decode([WidgetListSource].self, from: data)) ?? []
    }

    static func publish(_ sources: [WidgetListSource]) {
        guard let data = try? JSONEncoder().encode(sources) else { return }
        let removed = Set(Self.sources.map(\.id)).subtracting(sources.map(\.id))
        defaults.set(data, forKey: catalogKey)
        for id in removed {
            defaults.removeObject(forKey: snapshotPrefix + id)
        }
    }

    static func source(id: String) -> WidgetListSource? {
        sources.first { $0.id == id }
    }

    static func read(sourceID: String) -> FilteredWidgetData? {
        guard source(id: sourceID) != nil,
              let data = defaults.data(forKey: snapshotPrefix + sourceID)
        else { return nil }
        return try? JSONDecoder().decode(FilteredWidgetData.self, from: data)
    }

    static func write(_ snapshot: FilteredWidgetData) {
        guard source(id: snapshot.sourceID) != nil,
              let data = try? JSONEncoder().encode(snapshot)
        else { return }
        defaults.set(data, forKey: snapshotPrefix + snapshot.sourceID)
    }

    static func clear() {
        defaults.removeObject(forKey: catalogKey)
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(snapshotPrefix) {
            defaults.removeObject(forKey: key)
        }
    }
}

/// Links that open the app: from the widgets, the Live Activity and, for
/// `mdone://project/<id>`, from other apps. The widgets' scheme is
/// `MDONE_WIDGET_URL_SCHEME`, so a second build installed beside mDone opens
/// itself from its widgets. The app keeps registering `mdone` as well, for the
/// OIDC callback (`OIDCLogin.callbackScheme`) and links made before the scheme
/// was configurable, so it accepts both.
enum MDoneWidgetLinks {
    static let defaultScheme = "mdone"

    static var scheme: String {
        Bundle.main.infoDictionary?["MDoneWidgetURLScheme"] as? String ?? defaultScheme
    }

    static func accepts(_ url: URL) -> Bool {
        url.scheme == scheme || url.scheme == defaultScheme
    }

    static func url(_ destination: String, sourceID: String? = nil) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = destination
        if let sourceID {
            components.queryItems = [URLQueryItem(name: "source", value: sourceID)]
        }
        return components.url
    }

    static func source(from url: URL) -> WidgetListSource? {
        guard accepts(url), url.host == "widget-list",
              let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?
              .queryItems?.first(where: { $0.name == "source" })?.value
        else { return nil }
        return FilteredWidgetStore.source(id: id)
    }

    /// The id in `mdone://project/<id>`, the link other apps use to open one
    /// project (#336). Saved filters have negative ids and work too.
    static func projectID(from url: URL) -> Int64? {
        guard accepts(url), url.host == "project",
              url.pathComponents.count == 2, let id = Int64(url.pathComponents[1]), id != 0
        else { return nil }
        return id
    }
}
