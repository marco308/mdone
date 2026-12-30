import Foundation

/// Lightweight API client for widget use. Reads the server URL from shared App Group UserDefaults
/// and the API token from the shared keychain item, then fetches tasks directly from the
/// Vikunja REST API without depending on the main app module.
final class WidgetDataProvider: @unchecked Sendable {
    static let shared = WidgetDataProvider()

    private let session: URLSession
    private let decoder: JSONDecoder

    init(session: URLSession = .shared) {
        self.session = session

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let dateFormatter = ISO8601DateFormatter()
        dateFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let fallbackFormatter = ISO8601DateFormatter()
        fallbackFormatter.formatOptions = [.withInternetDateTime]
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let dateString = try container.decode(String.self)
            if dateString == "0001-01-01T00:00:00Z" {
                return Date.distantPast
            }
            if let date = dateFormatter.date(from: dateString) {
                return date
            }
            if let date = fallbackFormatter.date(from: dateString) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Cannot decode date: \(dateString)"
            )
        }
        self.decoder = decoder
    }

    // MARK: - Credentials

    private var serverURL: String? {
        SharedKeys.sharedDefaults.string(forKey: SharedKeys.serverURLKey)
    }

    private var apiToken: String? {
        SharedTokenStore.get()
    }

    var isAuthenticated: Bool {
        serverURL != nil && apiToken != nil
    }

    // MARK: - Fetch Widget Data

    /// Fetches today, upcoming, and overdue tasks and returns assembled `WidgetData`.
    func fetchWidgetData() async throws -> WidgetData {
        async let today = fetchTodayTasks()
        async let upcoming = fetchUpcomingTasks()
        async let overdue = fetchOverdueTasks()

        let widgetData = try await WidgetData(
            todayTasks: today,
            upcomingTasks: upcoming,
            overdueTasks: overdue,
            lastUpdated: Date()
        )

        // Cache to App Group for fallback
        cacheWidgetData(widgetData)

        return widgetData
    }

    /// Returns previously cached `WidgetData` from App Group UserDefaults, if available.
    func cachedWidgetData() -> WidgetData? {
        guard let data = SharedKeys.sharedDefaults.data(forKey: SharedKeys.widgetDataKey) else {
            return nil
        }
        return try? JSONDecoder().decode(WidgetData.self, from: data)
    }

    // MARK: - Task Queries

    private func fetchTodayTasks() async throws -> [WidgetTask] {
        let calendar = Calendar.current
        let now = Date()
        guard let endOfDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) else {
            return []
        }

        // Only tasks still upcoming today — anything already past its due time is returned by
        // fetchOverdueTasks instead, otherwise the same task would appear in both lists.
        let startStr = formatDate(now)
        let endStr = formatDate(endOfDay)
        let filter = "due_date > \"\(startStr)\" && due_date < \"\(endStr)\" && done = false"

        return try await fetchTasks(
            filter: filter,
            sortBy: "due_date",
            orderBy: "asc",
            perPage: 10
        )
    }

    private func fetchUpcomingTasks() async throws -> [WidgetTask] {
        let nowStr = formatDate(Date())
        let filter = "due_date > \"\(nowStr)\" && done = false"

        return try await fetchTasks(
            filter: filter,
            sortBy: "due_date",
            orderBy: "asc",
            perPage: 10
        )
    }

    private func fetchOverdueTasks() async throws -> [WidgetTask] {
        let nowStr = formatDate(Date())
        // Inclusive lower bound: a task whose due_date is exactly now is overdue, not upcoming.
        // Pairs with fetchTodayTasks' strict `due_date > now` so every timestamp falls in one bucket.
        let filter = "due_date <= \"\(nowStr)\" && due_date > \"0001-01-02T00:00:00Z\" && done = false"

        return try await fetchTasks(
            filter: filter,
            sortBy: "due_date",
            orderBy: "asc",
            perPage: 10
        )
    }

    // MARK: - Filtered Lists

    func fetchFilteredTasks(source: WidgetListSource) async throws -> FilteredWidgetData {
        guard let path = source.requestPath else { throw WidgetDataError.invalidURL }
        guard let serverURL, let apiToken else { throw WidgetDataError.unauthorized }
        // By id: the app republishes the catalog on every refresh, and a
        // renamed project is still the same list.
        guard FilteredWidgetStore.source(id: source.id) != nil else { throw WidgetDataError.sourceChanged }

        var rows: [APITask] = []
        var seen = Set<Int64>()
        var page = 1
        repeat {
            var queryItems = [
                URLQueryItem(name: "page", value: String(page)),
                URLQueryItem(name: "per_page", value: "30")
            ]
            if let filter = source.serverFilter {
                queryItems.append(URLQueryItem(name: "filter", value: filter))
            }

            // Saved filters use the server view's own filters and ordering.
            let response = try await fetchTaskPage(
                path: path, queryItems: queryItems, serverURL: serverURL, token: apiToken
            )
            let items = response.items ?? []
            rows += items.filter { seen.insert($0.id).inserted }
            guard !items.isEmpty, page < (response.totalPages ?? 1) else { break }
            page += 1
        } while rows.count < 10

        // The list left the catalog mid-fetch (deleted, or the user signed
        // out). Drop this result; it is not a lost session, so do not report one.
        guard FilteredWidgetStore.source(id: source.id) != nil else {
            throw WidgetDataError.sourceChanged
        }
        let snapshot = FilteredWidgetData(
            sourceID: source.id,
            tasks: widgetTasks(Array(rows.prefix(10))),
            lastUpdated: Date()
        )
        FilteredWidgetStore.write(snapshot)
        return snapshot
    }

    // MARK: - Complete Task

    /// Marks a task as done via the Vikunja API.
    ///
    /// A `PATCH` with only `done`, which the server merges onto the task, so a
    /// repeating task keeps repeating and rolls forward, and its description,
    /// priority, colour and progress are untouched (#283, #292).
    func completeTask(id: Int64, sourceID: String? = nil) async throws {
        guard let serverURL, let apiToken else {
            if sourceID != nil { throw WidgetDataError.unauthorized }
            return
        }
        if let sourceID, FilteredWidgetStore.source(id: sourceID) == nil {
            throw WidgetDataError.unauthorized
        }

        let urlString = serverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            + VikunjaAPI.path("/tasks/\(id)")
        guard let url = URL(string: urlString) else { return }

        var request = URLRequest(url: url)
        request.httpMethod = "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.completionBody

        let (_, httpResponse) = try await send(request, serverURL: serverURL, token: apiToken)
        switch httpResponse.statusCode {
        case 200 ... 299: return
        case 401: throw WidgetDataError.unauthorized
        default: throw WidgetDataError.requestFailed
        }
    }

    /// The whole body of a completion: nothing else is sent, so nothing else changes.
    static let completionBody = Data(#"{"done":true}"#.utf8)

    // MARK: - Caching

    func cacheWidgetData(_ widgetData: WidgetData) {
        guard let data = try? JSONEncoder().encode(widgetData) else { return }
        SharedKeys.sharedDefaults.set(data, forKey: SharedKeys.widgetDataKey)
    }

    // MARK: - Private Helpers

    /// Raw API task structure matching Vikunja's JSON response (snake_case decoded automatically).
    private struct APITask: Decodable {
        let id: Int64
        let title: String
        let done: Bool
        let dueDate: Date?
        let priority: Int64
        let projectId: Int64
    }

    /// The envelope v2 wraps a task list in. `items` can be `null` when empty.
    private struct APITaskPage: Decodable {
        let items: [APITask]?
        let totalPages: Int?
    }

    private func fetchTasks(
        filter: String,
        sortBy: String,
        orderBy: String,
        perPage: Int
    ) async throws -> [WidgetTask] {
        guard let serverURL, let apiToken else { return [] }

        let page = try await fetchTaskPage(
            path: "/tasks",
            queryItems: [
                URLQueryItem(name: "filter", value: filter),
                URLQueryItem(name: "sort_by", value: sortBy),
                URLQueryItem(name: "order_by", value: orderBy),
                URLQueryItem(name: "per_page", value: "\(perPage)")
            ],
            serverURL: serverURL, token: apiToken
        )
        return widgetTasks(page.items ?? [])
    }

    private func fetchTaskPage(
        path: String, queryItems: [URLQueryItem], serverURL: String, token: String
    ) async throws -> APITaskPage {
        let baseURL = serverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var components = URLComponents(string: baseURL + VikunjaAPI.path(path))
        components?.queryItems = queryItems

        guard let url = components?.url else { throw WidgetDataError.invalidURL }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let (data, httpResponse) = try await send(request, serverURL: serverURL, token: token)
        switch httpResponse.statusCode {
        case 200 ... 299: return try decoder.decode(APITaskPage.self, from: data)
        case 401: throw WidgetDataError.unauthorized
        default: throw WidgetDataError.requestFailed
        }
    }

    /// Sends `request` with the widgets' own token (`WidgetToken`) when the app
    /// has made one. That token is never rotated, so a lost reply cannot sign
    /// the user out.
    ///
    /// Without one, or if the server refuses it, `token` is sent instead: the
    /// login shared with the app. A 401 to that renews the JWT once through
    /// `WidgetSessionRefresher` and retries. Someone signed in with an API
    /// token has no refresh cookie, so their 401 comes straight back.
    private func send(
        _ request: URLRequest, serverURL: String, token: String
    ) async throws -> (Data, HTTPURLResponse) {
        if let widgetToken = WidgetTokenStore.usable(for: serverURL) {
            let own = try await perform(request, serverURL: serverURL, token: widgetToken.token)
            guard own.1.statusCode == 401 else { return own }
            // Revoked, most likely. The app replaces it next time it runs.
            WidgetTokenStore.rejectedID = widgetToken.id
        }

        let first = try await perform(request, serverURL: serverURL, token: token)
        guard first.1.statusCode == 401, SharedTokenStore.getRefreshToken() != nil else { return first }

        let renewed = try await WidgetSessionRefresher.shared.token(
            replacing: token, serverURL: serverURL, session: session
        )
        return try await perform(request, serverURL: serverURL, token: renewed)
    }

    private func perform(
        _ request: URLRequest, serverURL: String, token: String
    ) async throws -> (Data, HTTPURLResponse) {
        var request = request
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await request.vikunjaData(using: session, serverURL: serverURL)
        guard let httpResponse = response as? HTTPURLResponse else { throw WidgetDataError.requestFailed }
        return (data, httpResponse)
    }

    private func widgetTasks(_ apiTasks: [APITask]) -> [WidgetTask] {
        let now = Date()

        return apiTasks.map { task in
            let effectiveDueDate = effectiveDate(task.dueDate)
            let overdue: Bool = {
                guard let due = effectiveDueDate, !task.done else { return false }
                return due < now
            }()

            return WidgetTask(
                id: task.id,
                title: task.title,
                done: task.done,
                dueDate: effectiveDueDate,
                priority: Int(task.priority),
                projectId: task.projectId,
                projectTitle: nil,
                isOverdue: overdue
            )
        }
    }

    /// Returns nil for Vikunja's zero-date sentinel (year <= 1).
    private func effectiveDate(_ date: Date?) -> Date? {
        guard let date else { return nil }
        if Calendar.current.component(.year, from: date) <= 1 {
            return nil
        }
        return date
    }

    private func formatDate(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}

enum WidgetDataError: Error {
    case invalidURL
    case requestFailed
    case unauthorized
    case sourceChanged
}
