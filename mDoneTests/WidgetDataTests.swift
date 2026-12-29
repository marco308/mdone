import SwiftUI
import XCTest
@testable import mDone

final class WidgetDataTests: XCTestCase {
    // MARK: - Test Helpers

    private func makeSampleTask(
        id: Int64 = 1,
        title: String = "Buy groceries",
        done: Bool = false,
        dueDate: Date? = Date(),
        priority: Int = 3,
        projectId: Int64 = 10,
        projectTitle: String? = "Shopping",
        isOverdue: Bool = false
    ) -> WidgetTask {
        WidgetTask(
            id: id,
            title: title,
            done: done,
            dueDate: dueDate,
            priority: priority,
            projectId: projectId,
            projectTitle: projectTitle,
            isOverdue: isOverdue
        )
    }

    private func makeSampleWidgetData(
        todayTasks: [WidgetTask]? = nil,
        upcomingTasks: [WidgetTask]? = nil,
        overdueTasks: [WidgetTask]? = nil,
        lastUpdated: Date = Date()
    ) -> WidgetData {
        WidgetData(
            todayTasks: todayTasks ?? [makeSampleTask(id: 1, title: "Morning standup", priority: 2)],
            upcomingTasks: upcomingTasks ?? [makeSampleTask(id: 2, title: "Dentist appointment", priority: 1)],
            overdueTasks: overdueTasks ?? [makeSampleTask(id: 3, title: "Submit report", priority: 4, isOverdue: true)],
            lastUpdated: lastUpdated
        )
    }

    // MARK: - WidgetTask Priority Colors

    func testWidgetTaskPriorityColors() {
        let taskPriority0 = makeSampleTask(priority: 0)
        let taskPriority1 = makeSampleTask(priority: 1)
        let taskPriority2 = makeSampleTask(priority: 2)
        let taskPriority3 = makeSampleTask(priority: 3)
        let taskPriority4 = makeSampleTask(priority: 4)
        let taskPriority5 = makeSampleTask(priority: 5)
        let taskPriority99 = makeSampleTask(priority: 99)

        XCTAssertEqual(taskPriority0.priorityColor, .gray, "Priority 0 should be gray")
        XCTAssertEqual(taskPriority1.priorityColor, .blue, "Priority 1 should be blue")
        XCTAssertEqual(taskPriority2.priorityColor, .yellow, "Priority 2 should be yellow")
        XCTAssertEqual(taskPriority3.priorityColor, .orange, "Priority 3 should be orange")
        XCTAssertEqual(taskPriority4.priorityColor, .red, "Priority 4 should be red")
        XCTAssertEqual(taskPriority5.priorityColor, .purple, "Priority 5 should be purple")
        XCTAssertEqual(taskPriority99.priorityColor, .gray, "Unknown priority should default to gray")
    }

    // MARK: - WidgetTask Codable

    func testWidgetTaskCodable() throws {
        let dueDate = Date(timeIntervalSince1970: 1_710_500_000)
        let original = makeSampleTask(
            id: 42,
            title: "Write unit tests",
            done: false,
            dueDate: dueDate,
            priority: 4,
            projectId: 7,
            projectTitle: "Engineering",
            isOverdue: true
        )

        let encoder = JSONEncoder()
        let data = try encoder.encode(original)

        let decoder = JSONDecoder()
        let decoded = try decoder.decode(WidgetTask.self, from: data)

        XCTAssertEqual(decoded.id, 42)
        XCTAssertEqual(decoded.title, "Write unit tests")
        XCTAssertFalse(decoded.done)
        XCTAssertEqual(decoded.dueDate?.timeIntervalSince1970 ?? 0, dueDate.timeIntervalSince1970, accuracy: 1.0)
        XCTAssertEqual(decoded.priority, 4)
        XCTAssertEqual(decoded.projectId, 7)
        XCTAssertEqual(decoded.projectTitle, "Engineering")
        XCTAssertTrue(decoded.isOverdue)
    }

    // MARK: - WidgetTask Identifiable

    func testWidgetTaskIdentifiable() {
        let task = makeSampleTask(id: 99)
        XCTAssertEqual(task.id, 99, "Identifiable id should match the task id")

        let taskA = makeSampleTask(id: 1)
        let taskB = makeSampleTask(id: 2)
        XCTAssertNotEqual(taskA.id, taskB.id, "Different tasks should have different ids")
    }

    // MARK: - WidgetTask with nil dueDate

    func testWidgetTaskWithNilDueDate() throws {
        let original = makeSampleTask(
            id: 5,
            title: "No deadline task",
            dueDate: nil,
            priority: 1
        )

        XCTAssertNil(original.dueDate)

        let encoder = JSONEncoder()
        let data = try encoder.encode(original)

        let decoder = JSONDecoder()
        let decoded = try decoder.decode(WidgetTask.self, from: data)

        XCTAssertNil(decoded.dueDate, "Nil dueDate should round-trip as nil")
        XCTAssertEqual(decoded.id, 5)
        XCTAssertEqual(decoded.title, "No deadline task")
    }

    // MARK: - WidgetData Codable

    func testWidgetDataCodable() throws {
        let lastUpdated = Date(timeIntervalSince1970: 1_710_600_000)
        let todayTasks = [
            makeSampleTask(id: 10, title: "Code review", priority: 3),
            makeSampleTask(id: 11, title: "Team sync", priority: 2),
        ]
        let upcomingTasks = [
            makeSampleTask(id: 20, title: "Sprint planning", priority: 2),
        ]
        let overdueTasks = [
            makeSampleTask(id: 30, title: "File taxes", priority: 5, isOverdue: true),
        ]

        let original = WidgetData(
            todayTasks: todayTasks,
            upcomingTasks: upcomingTasks,
            overdueTasks: overdueTasks,
            lastUpdated: lastUpdated
        )

        let encoder = JSONEncoder()
        let data = try encoder.encode(original)

        let decoder = JSONDecoder()
        let decoded = try decoder.decode(WidgetData.self, from: data)

        XCTAssertEqual(decoded.todayTasks.count, 2)
        XCTAssertEqual(decoded.todayTasks[0].title, "Code review")
        XCTAssertEqual(decoded.todayTasks[1].title, "Team sync")
        XCTAssertEqual(decoded.upcomingTasks.count, 1)
        XCTAssertEqual(decoded.upcomingTasks[0].title, "Sprint planning")
        XCTAssertEqual(decoded.overdueTasks.count, 1)
        XCTAssertEqual(decoded.overdueTasks[0].title, "File taxes")
        XCTAssertTrue(decoded.overdueTasks[0].isOverdue)
        XCTAssertEqual(decoded.lastUpdated.timeIntervalSince1970, lastUpdated.timeIntervalSince1970, accuracy: 1.0)
    }

    // MARK: - WidgetData Empty Arrays

    func testWidgetDataEmptyArrays() throws {
        let lastUpdated = Date(timeIntervalSince1970: 1_710_700_000)
        let original = WidgetData(
            todayTasks: [],
            upcomingTasks: [],
            overdueTasks: [],
            lastUpdated: lastUpdated
        )

        let encoder = JSONEncoder()
        let data = try encoder.encode(original)

        let decoder = JSONDecoder()
        let decoded = try decoder.decode(WidgetData.self, from: data)

        XCTAssertTrue(decoded.todayTasks.isEmpty)
        XCTAssertTrue(decoded.upcomingTasks.isEmpty)
        XCTAssertTrue(decoded.overdueTasks.isEmpty)
        XCTAssertEqual(decoded.lastUpdated.timeIntervalSince1970, lastUpdated.timeIntervalSince1970, accuracy: 1.0)
    }

    // MARK: - WidgetData lastUpdated

    func testWidgetDataLastUpdated() throws {
        let specificDate = Date(timeIntervalSince1970: 1_700_000_000)
        let original = makeSampleWidgetData(lastUpdated: specificDate)

        let encoder = JSONEncoder()
        let data = try encoder.encode(original)

        let decoder = JSONDecoder()
        let decoded = try decoder.decode(WidgetData.self, from: data)

        XCTAssertEqual(
            decoded.lastUpdated.timeIntervalSince1970,
            specificDate.timeIntervalSince1970,
            accuracy: 1.0,
            "lastUpdated should survive encoding/decoding round-trip"
        )
    }

    // MARK: - WidgetDataProvider isAuthenticated

    func testIsAuthenticatedFalseByDefault() {
        let provider = WidgetDataProvider()
        // A fresh provider with no credentials should not be authenticated.
        // We clear the stored credentials (URL in shared defaults, token in
        // the shared keychain item) to ensure a clean state.
        let defaults = SharedKeys.sharedDefaults
        let savedServerURL = defaults.string(forKey: SharedKeys.serverURLKey)
        let savedApiToken = SharedTokenStore.get()

        defaults.removeObject(forKey: SharedKeys.serverURLKey)
        SharedTokenStore.delete()

        addTeardownBlock {
            // Restore original values
            if let url = savedServerURL {
                defaults.set(url, forKey: SharedKeys.serverURLKey)
            }
            if let token = savedApiToken {
                SharedTokenStore.save(token)
            }
        }

        let freshProvider = WidgetDataProvider()
        XCTAssertFalse(
            freshProvider.isAuthenticated,
            "A provider with no stored credentials should not be authenticated"
        )
    }

    // MARK: - WidgetDataProvider Cache and Retrieve

    func testCacheAndRetrieveWidgetData() throws {
        let defaults = SharedKeys.sharedDefaults
        let savedData = defaults.data(forKey: SharedKeys.widgetDataKey)

        addTeardownBlock {
            // Restore original cached data
            if let data = savedData {
                defaults.set(data, forKey: SharedKeys.widgetDataKey)
            } else {
                defaults.removeObject(forKey: SharedKeys.widgetDataKey)
            }
        }

        let lastUpdated = Date(timeIntervalSince1970: 1_710_800_000)
        let widgetData = WidgetData(
            todayTasks: [
                makeSampleTask(id: 100, title: "Deploy to staging", priority: 4, projectId: 5, projectTitle: "DevOps"),
            ],
            upcomingTasks: [
                makeSampleTask(id: 101, title: "Quarterly review", priority: 2, projectId: 3, projectTitle: "HR"),
            ],
            overdueTasks: [],
            lastUpdated: lastUpdated
        )

        let provider = WidgetDataProvider()
        provider.cacheWidgetData(widgetData)

        let retrieved = provider.cachedWidgetData()
        XCTAssertNotNil(retrieved, "cachedWidgetData should return data after caching")

        let cached = try XCTUnwrap(retrieved)
        XCTAssertEqual(cached.todayTasks.count, 1)
        XCTAssertEqual(cached.todayTasks[0].id, 100)
        XCTAssertEqual(cached.todayTasks[0].title, "Deploy to staging")
        XCTAssertEqual(cached.todayTasks[0].priority, 4)
        XCTAssertEqual(cached.todayTasks[0].projectId, 5)
        XCTAssertEqual(cached.todayTasks[0].projectTitle, "DevOps")
        XCTAssertEqual(cached.upcomingTasks.count, 1)
        XCTAssertEqual(cached.upcomingTasks[0].title, "Quarterly review")
        XCTAssertTrue(cached.overdueTasks.isEmpty)
        XCTAssertEqual(cached.lastUpdated.timeIntervalSince1970, lastUpdated.timeIntervalSince1970, accuracy: 1.0)
    }

    // MARK: - WidgetDataProvider Cached Returns Nil When Empty

    func testCachedWidgetDataReturnsNilWhenEmpty() {
        let defaults = SharedKeys.sharedDefaults
        let savedData = defaults.data(forKey: SharedKeys.widgetDataKey)

        addTeardownBlock {
            if let data = savedData {
                defaults.set(data, forKey: SharedKeys.widgetDataKey)
            } else {
                defaults.removeObject(forKey: SharedKeys.widgetDataKey)
            }
        }

        defaults.removeObject(forKey: SharedKeys.widgetDataKey)

        let provider = WidgetDataProvider()
        XCTAssertNil(provider.cachedWidgetData(), "cachedWidgetData should return nil when nothing is cached")
    }

    // MARK: - SharedKeys Constants

    func testSharedKeysConstants() {
        let keys = [
            SharedKeys.appGroupID,
            SharedKeys.apiTokenKey,
            SharedKeys.serverURLKey,
            SharedKeys.widgetDataKey,
        ]

        // All keys should be non-empty
        for key in keys {
            XCTAssertFalse(key.isEmpty, "SharedKeys constant should not be empty: got '\(key)'")
        }

        // All keys should be unique
        let uniqueKeys = Set(keys)
        XCTAssertEqual(uniqueKeys.count, keys.count, "All SharedKeys constants should be unique")
    }

    // MARK: - SharedKeys sharedDefaults

    func testSharedDefaultsNotNil() {
        let defaults = SharedKeys.sharedDefaults
        // UserDefaults(suiteName:) can return nil, but SharedKeys falls back to .standard
        // Either way, the computed property should never return nil
        XCTAssertNotNil(defaults, "sharedDefaults should return a valid UserDefaults instance")

        // Verify it's usable by writing and reading a test value
        let testKey = "com.mdone.test.tempKey.\(UUID().uuidString)"
        defaults.set("testValue", forKey: testKey)
        XCTAssertEqual(defaults.string(forKey: testKey), "testValue")

        // Clean up
        defaults.removeObject(forKey: testKey)
    }

    func testFilteredWidgetUsesEachSourceAndKeepsItsOwnCache() async throws {
        useMockServer("https://mock.vikunja.io")
        addTeardownBlock { FilteredWidgetStore.clear() }
        let project = WidgetListSource(scope: "one", kind: .project, itemID: 4, title: "Work", viewID: 12)
        let label = WidgetListSource(scope: "one", kind: .label, itemID: 4, title: "Urgent", viewID: nil)
        let savedFilter = WidgetListSource(scope: "one", kind: .savedFilter, itemID: -2, title: "Today", viewID: 18)
        FilteredWidgetStore.publish([project, label, savedFilter])

        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            let filter = query?.first(where: { $0.name == "filter" })?.value
            let taskID: Int
            switch url.path {
            case "/api/v2/projects/4/views/12/tasks":
                // Through the list view, so the widget keeps the app's order (#323).
                XCTAssertEqual(filter, "done = false")
                taskID = 1
            case "/api/v2/tasks":
                XCTAssertEqual(filter, "labels = 4 && done = false")
                taskID = 2
            case "/api/v2/projects/-2/views/18/tasks":
                XCTAssertNil(filter)
                taskID = 3
            default:
                XCTFail("Unexpected request: \(url.path)")
                taskID = 0
            }
            let data = Data("""
            {"items":[{"id":\(taskID),"title":"Test","done":false,"priority":0,"project_id":4}]}
            """.utf8)
            return (MockURLProtocol.makeResponse(statusCode: 200, url: url), data)
        }

        let provider = WidgetDataProvider(session: MockURLProtocol.mockSession())
        for source in [project, label, savedFilter] {
            _ = try await provider.fetchFilteredTasks(source: source)
            let link = try XCTUnwrap(MDoneWidgetLinks.url("widget-list", sourceID: source.id))
            XCTAssertEqual(MDoneWidgetLinks.source(from: link), source)
        }
        XCTAssertEqual(FilteredWidgetStore.read(sourceID: project.id)?.tasks.map(\.id), [1])
        XCTAssertEqual(FilteredWidgetStore.read(sourceID: label.id)?.tasks.map(\.id), [2])
        XCTAssertEqual(FilteredWidgetStore.read(sourceID: savedFilter.id)?.tasks.map(\.id), [3])

        FilteredWidgetStore.publish([label])
        XCTAssertNil(FilteredWidgetStore.read(sourceID: project.id))
        XCTAssertNil(MDoneWidgetLinks.source(from: try XCTUnwrap(
            MDoneWidgetLinks.url("widget-list", sourceID: savedFilter.id)
        )))
    }

    // MARK: - WidgetDataProvider completeTask (#283, #292)

    /// Points the provider at the mock server with a test token, restoring the real
    /// credentials afterwards.
    private func useMockServer(_ serverURL: String) {
        let defaults = SharedKeys.sharedDefaults
        let savedServerURL = defaults.string(forKey: SharedKeys.serverURLKey)
        let savedApiToken = SharedTokenStore.get()
        let savedRefreshToken = SharedTokenStore.getRefreshToken()
        defaults.set(serverURL, forKey: SharedKeys.serverURLKey)
        SharedTokenStore.save("widget-test-token")
        SharedTokenStore.deleteRefreshToken()
        MockURLProtocol.reset()

        addTeardownBlock {
            MockURLProtocol.reset()
            if let url = savedServerURL {
                defaults.set(url, forKey: SharedKeys.serverURLKey)
            } else {
                defaults.removeObject(forKey: SharedKeys.serverURLKey)
            }
            if let token = savedApiToken {
                SharedTokenStore.save(token)
            } else {
                SharedTokenStore.delete()
            }
            if let refreshToken = savedRefreshToken {
                SharedTokenStore.saveRefreshToken(refreshToken)
            } else {
                SharedTokenStore.deleteRefreshToken()
            }
        }
    }

    // MARK: - WidgetDataProvider token refresh

    private static let refreshPath = VikunjaAPI.path("/user/token/refresh")

    private static func refreshResponse(_ request: URLRequest, token: String, cookie: String) -> (HTTPURLResponse, Data) {
        let response = MockURLProtocol.makeResponse(
            statusCode: 200, url: request.url,
            headers: ["Set-Cookie": "vikunja_refresh_token=\(cookie); Path=/; HttpOnly"]
        )
        return (response, Data(#"{"token":"\#(token)"}"#.utf8))
    }

    /// The access JWT lives about ten minutes. A widget that only had that
    /// token asked the user to open the app as soon as it expired; it now
    /// spends the shared refresh cookie itself and retries.
    func testWidgetRefreshesAnExpiredTokenAndRetries() async throws {
        useMockServer("https://mock.vikunja.io")
        SharedTokenStore.save("expired-jwt")
        SharedTokenStore.saveRefreshToken("refresh-1")

        MockURLProtocol.requestHandler = { request in
            if request.url?.path == Self.refreshPath {
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "vikunja_refresh_token=refresh-1")
                return Self.refreshResponse(request, token: "fresh-jwt", cookie: "refresh-2")
            }
            let auth = request.value(forHTTPHeaderField: "Authorization")
            let status = auth == "Bearer fresh-jwt" ? 200 : 401
            return (MockURLProtocol.makeResponse(statusCode: status, url: request.url), Data("{}".utf8))
        }

        let provider = WidgetDataProvider(session: MockURLProtocol.mockSession())
        try await provider.completeTask(id: 7)

        XCTAssertEqual(SharedTokenStore.get(), "fresh-jwt")
        XCTAssertEqual(SharedTokenStore.getRefreshToken(), "refresh-2")
        let paths = MockURLProtocol.capturedRequests.compactMap(\.url?.path)
        XCTAssertEqual(paths, [VikunjaAPI.path("/tasks/7"), Self.refreshPath, VikunjaAPI.path("/tasks/7")])
    }

    /// Behind something like Cloudflare Access, a request without the custom
    /// headers never reaches Vikunja, so the refresh and the retry need them
    /// as much as the first request does (#319).
    func testWidgetSendsProxyHeadersWhenRefreshing() async throws {
        let server = "https://mock.vikunja.io"
        useMockServer(server)
        SharedTokenStore.save("expired-jwt")
        SharedTokenStore.saveRefreshToken("refresh-1")
        try SharedProxyHeaderStore.save(
            ProxyHeaders(validating: [.init(name: "X-Proxy-ID", value: "abc")]), for: server
        )
        addTeardownBlock { SharedProxyHeaderStore.delete() }

        MockURLProtocol.requestHandler = { request in
            guard request.value(forHTTPHeaderField: "X-Proxy-ID") == "abc" else {
                return (MockURLProtocol.makeResponse(statusCode: 403, url: request.url), Data())
            }
            if request.url?.path == Self.refreshPath {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "vikunja_refresh_token=refresh-1")
                return Self.refreshResponse(request, token: "fresh-jwt", cookie: "refresh-2")
            }
            let auth = request.value(forHTTPHeaderField: "Authorization")
            let status = auth == "Bearer fresh-jwt" ? 200 : 401
            return (MockURLProtocol.makeResponse(statusCode: status, url: request.url), Data("{}".utf8))
        }

        try await WidgetDataProvider(session: MockURLProtocol.mockSession()).completeTask(id: 7)

        XCTAssertEqual(SharedTokenStore.get(), "fresh-jwt")
        XCTAssertEqual(SharedTokenStore.getRefreshToken(), "refresh-2")
        XCTAssertEqual(MockURLProtocol.capturedRequests.count, 3)
    }

    /// Vikunja rotates the cookie on every refresh, so the three lists a widget
    /// fetches in parallel must share one refresh, not each spend the cookie.
    func testParallelWidgetFetchesShareOneRefresh() async throws {
        useMockServer("https://mock.vikunja.io")
        preserveCachedWidgetData()
        SharedTokenStore.save("expired-jwt")
        SharedTokenStore.saveRefreshToken("refresh-1")

        // The refresh answers only once all three fetches have been refused,
        // so every one of them reaches the refresher while it is in flight.
        // Without single-flight each would spend the cookie itself.
        // The wait happens off the loader thread so the other fetches can
        // still be answered while the refresh is held.
        let refused = DispatchSemaphore(value: 0)
        MockURLProtocol.asynchronousRequestHandler = { request, proto in
            if request.url?.path == Self.refreshPath {
                DispatchQueue.global().async {
                    for _ in 0 ..< 3 {
                        XCTAssertEqual(refused.wait(timeout: .now() + 5), .success)
                    }
                    // Give the refused fetches time to reach the refresher.
                    Thread.sleep(forTimeInterval: 0.2)
                    let (response, data) = Self.refreshResponse(request, token: "fresh-jwt", cookie: "refresh-2")
                    proto.complete(response: response, data: data)
                }
                return
            }
            let auth = request.value(forHTTPHeaderField: "Authorization")
            let status = auth == "Bearer fresh-jwt" ? 200 : 401
            proto.complete(response: MockURLProtocol.makeResponse(statusCode: status, url: request.url),
                           data: MockURLProtocol.page("[]"))
            if status == 401 { refused.signal() }
        }

        _ = try await WidgetDataProvider(session: MockURLProtocol.mockSession()).fetchWidgetData()

        let refreshes = MockURLProtocol.capturedRequests.filter { $0.url?.path == Self.refreshPath }
        XCTAssertEqual(refreshes.count, 1)
    }

    func testWidgetReportsUnauthorizedWhenTheRefreshIsRejected() async throws {
        useMockServer("https://mock.vikunja.io")
        SharedTokenStore.save("expired-jwt")
        SharedTokenStore.saveRefreshToken("revoked")
        FilteredWidgetStore.publish([Self.projectSource])
        addTeardownBlock { FilteredWidgetStore.clear() }

        MockURLProtocol.requestHandler = { request in
            (MockURLProtocol.makeResponse(statusCode: 401, url: request.url), Data())
        }

        do {
            _ = try await WidgetDataProvider(session: MockURLProtocol.mockSession())
                .fetchFilteredTasks(source: Self.projectSource)
            XCTFail("A rejected refresh should surface as unauthorized")
        } catch WidgetDataError.unauthorized {}
        XCTAssertEqual(SharedTokenStore.getRefreshToken(), "revoked", "The widget never signs anyone out")
    }

    /// The app may spend the cookie while the widget's refresh is in flight.
    /// The widget loses that race with a 401 but must pick up the pair the
    /// app just stored rather than report the session as over.
    func testWidgetAdoptsThePairTheAppStoredWhenItLosesTheRefreshRace() async throws {
        useMockServer("https://mock.vikunja.io")
        SharedTokenStore.save("expired-jwt")
        SharedTokenStore.saveRefreshToken("refresh-1")

        MockURLProtocol.requestHandler = { request in
            if request.url?.path == Self.refreshPath {
                SharedTokenStore.save("app-jwt")
                SharedTokenStore.saveRefreshToken("refresh-app")
                return (MockURLProtocol.makeResponse(statusCode: 401, url: request.url), Data())
            }
            let auth = request.value(forHTTPHeaderField: "Authorization")
            let status = auth == "Bearer app-jwt" ? 200 : 401
            return (MockURLProtocol.makeResponse(statusCode: status, url: request.url), Data("{}".utf8))
        }

        try await WidgetDataProvider(session: MockURLProtocol.mockSession()).completeTask(id: 7)
        XCTAssertEqual(SharedTokenStore.getRefreshToken(), "refresh-app")
    }

    /// When both sides spend the cookie at the same instant, Vikunja (2.9.1)
    /// answers the loser 500, not 401. The widget still picks up the pair the
    /// app stored.
    func testWidgetAdoptsTheAppsPairAfterASimultaneousRefresh() async throws {
        useMockServer("https://mock.vikunja.io")
        SharedTokenStore.save("expired-jwt")
        SharedTokenStore.saveRefreshToken("refresh-1")

        MockURLProtocol.requestHandler = { request in
            if request.url?.path == Self.refreshPath {
                SharedTokenStore.save("app-jwt")
                SharedTokenStore.saveRefreshToken("refresh-app")
                return (MockURLProtocol.makeResponse(statusCode: 500, url: request.url), Data())
            }
            let auth = request.value(forHTTPHeaderField: "Authorization")
            let status = auth == "Bearer app-jwt" ? 200 : 401
            return (MockURLProtocol.makeResponse(statusCode: status, url: request.url), Data("{}".utf8))
        }

        try await WidgetDataProvider(session: MockURLProtocol.mockSession()).completeTask(id: 7)
    }

    /// The app republishes the catalog on every refresh. A list renamed
    /// meanwhile is still the same list, so the widget keeps loading it.
    func testAListRenamedMidFetchStillLoads() async throws {
        useMockServer("https://mock.vikunja.io")
        FilteredWidgetStore.publish([Self.projectSource])
        addTeardownBlock { FilteredWidgetStore.clear() }

        MockURLProtocol.requestHandler = { request in
            FilteredWidgetStore.publish([WidgetListSource(
                scope: "one", kind: .project, itemID: 4, title: "Renamed", viewID: 12
            )])
            return (MockURLProtocol.makeResponse(statusCode: 200, url: request.url), MockURLProtocol.page("[]"))
        }

        let snapshot = try await WidgetDataProvider(session: MockURLProtocol.mockSession())
            .fetchFilteredTasks(source: Self.projectSource)
        XCTAssertEqual(snapshot.sourceID, Self.projectSource.id)
    }

    /// A list removed mid-fetch is dropped, but it is not a signed-out
    /// session, so the widget must not ask the user to sign in.
    func testAListRemovedMidFetchIsNotReportedAsSignedOut() async throws {
        useMockServer("https://mock.vikunja.io")
        FilteredWidgetStore.publish([Self.projectSource])
        addTeardownBlock { FilteredWidgetStore.clear() }

        MockURLProtocol.requestHandler = { request in
            FilteredWidgetStore.publish([])
            return (MockURLProtocol.makeResponse(statusCode: 200, url: request.url), MockURLProtocol.page("[]"))
        }

        do {
            _ = try await WidgetDataProvider(session: MockURLProtocol.mockSession())
                .fetchFilteredTasks(source: Self.projectSource)
            XCTFail("A removed list should not be written")
        } catch WidgetDataError.sourceChanged {}
    }

    /// Projects read through their list view; one without it has no request.
    func testAProjectWithoutAListViewHasNoRequestPath() {
        XCTAssertNil(WidgetListSource(scope: "one", kind: .project, itemID: 4, title: "Work", viewID: nil).requestPath)
        XCTAssertEqual(Self.projectSource.requestPath, "/projects/4/views/12/tasks")
    }

    private static let projectSource = WidgetListSource(
        scope: "one", kind: .project, itemID: 4, title: "Work", viewID: 12
    )

    /// Completing a repeating task from a widget sends `done` and nothing else,
    /// so the server keeps its repeat, description, priority and colour.
    func testCompleteTaskPatchesOnlyDone() async throws {
        useMockServer("https://mock.vikunja.io/")

        MockURLProtocol.requestHandler = { request in
            (MockURLProtocol.makeResponse(statusCode: 200, url: request.url), Data("{}".utf8))
        }

        let provider = WidgetDataProvider(session: MockURLProtocol.mockSession())
        try await provider.completeTask(id: 66)

        let requests = MockURLProtocol.capturedRequests
        XCTAssertEqual(requests.map(\.httpMethod), ["PATCH"], "One request, no fetch first")
        XCTAssertEqual(
            requests.first?.url?.absoluteString,
            "https://mock.vikunja.io\(VikunjaAPI.path("/tasks/66"))"
        )
        let body = try XCTUnwrap(requests.first?.decodedJSONBody)
        XCTAssertEqual(body.count, 1, "Only done is sent: \(body)")
        XCTAssertEqual(body["done"] as? Bool, true)
    }

    func testCompleteTaskThrowsWhenTheServerRefuses() async throws {
        useMockServer("https://mock.vikunja.io")

        MockURLProtocol.requestHandler = { request in
            (MockURLProtocol.makeResponse(statusCode: 422, url: request.url), Data())
        }

        let provider = WidgetDataProvider(session: MockURLProtocol.mockSession())
        do {
            try await provider.completeTask(id: 66)
            XCTFail("A refused update should throw")
        } catch {}
    }

    // MARK: - WidgetDataProvider task lists (#291)

    /// Keeps `fetchWidgetData`'s write to the shared cache out of other tests.
    private func preserveCachedWidgetData() {
        let defaults = SharedKeys.sharedDefaults
        let saved = defaults.data(forKey: SharedKeys.widgetDataKey)
        addTeardownBlock {
            if let saved {
                defaults.set(saved, forKey: SharedKeys.widgetDataKey)
            } else {
                defaults.removeObject(forKey: SharedKeys.widgetDataKey)
            }
        }
    }

    /// v2 wraps the task list in `{"items": [...]}`. Reading it as the bare
    /// array v1 sent would leave every widget empty.
    func testFetchWidgetDataReadsTheListEnvelope() async throws {
        useMockServer("https://mock.vikunja.io")
        preserveCachedWidgetData()
        MockURLProtocol.requestHandler = { request in
            (
                MockURLProtocol.makeResponse(statusCode: 200, url: request.url),
                MockURLProtocol.page(
                    #"[{"id": 5, "title": "Water plants", "done": false, "due_date": "2026-11-01T09:00:00Z", "priority": 2, "project_id": 1}]"#
                )
            )
        }

        let data = try await WidgetDataProvider(session: MockURLProtocol.mockSession()).fetchWidgetData()

        XCTAssertEqual(data.todayTasks.map(\.id), [5])
        XCTAssertEqual(data.upcomingTasks.map(\.id), [5])
        XCTAssertEqual(data.overdueTasks.map(\.id), [5])
        let requests = MockURLProtocol.capturedRequests
        XCTAssertEqual(requests.count, 3)
        XCTAssertTrue(requests.allSatisfy { $0.url?.path == VikunjaAPI.path("/tasks") && $0.httpMethod == "GET" })
    }

    func testWidgetReadsAndWritesUseTheSavedProxyHeaders() async throws {
        let url = "https://mock.vikunja.io"
        useMockServer(url)
        preserveCachedWidgetData()
        let previousHeaders = SharedProxyHeaderStore.get(for: url)
        addTeardownBlock { try SharedProxyHeaderStore.save(previousHeaders, for: url) }
        let headers = try ProxyHeaders(validating: [.init(name: "X-Proxy-Token", value: "proxy-token")])
        try SharedProxyHeaderStore.save(headers, for: url)

        MockURLProtocol.requestHandler = { request in
            (MockURLProtocol.makeResponse(statusCode: 200, url: request.url), MockURLProtocol.page("[]"))
        }
        let provider = WidgetDataProvider(session: MockURLProtocol.mockSession())
        _ = try await provider.fetchWidgetData()
        try await provider.completeTask(id: 66)

        let requests = MockURLProtocol.capturedRequests
        XCTAssertEqual(requests.map(\.httpMethod), ["GET", "GET", "GET", "PATCH"])
        for request in requests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Proxy-Token"), "proxy-token")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer widget-test-token")
        }
    }

    func testFetchWidgetDataTreatsNullItemsAsNoTasks() async throws {
        useMockServer("https://mock.vikunja.io")
        preserveCachedWidgetData()
        MockURLProtocol.requestHandler = { request in
            (
                MockURLProtocol.makeResponse(statusCode: 200, url: request.url),
                Data(#"{"items": null, "total": 0, "page": 1, "per_page": 10, "total_pages": 0}"#.utf8)
            )
        }

        let data = try await WidgetDataProvider(session: MockURLProtocol.mockSession()).fetchWidgetData()

        XCTAssertTrue(data.todayTasks.isEmpty)
        XCTAssertTrue(data.upcomingTasks.isEmpty)
        XCTAssertTrue(data.overdueTasks.isEmpty)
    }
}
