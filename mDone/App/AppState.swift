import AppIntents
import EventKit
import Foundation
import SwiftUI
import WidgetKit
#if os(iOS)
import UIKit
#endif

@Observable
final class AppState {
    var isAuthenticated: Bool = false {
        didSet {
            listRevision &+= 1
            authRevision = UUID()
            // A marker from another account or server must not vouch for
            // this one's list.
            liveChangeMarker = nil
        }
    }

    @ObservationIgnored private var authRevision = UUID()

    var isLoading: Bool = false
    var errorMessage: String?
    var activeError: NetworkError?

    var tasks: [VTask] = [] {
        didSet {
            listRevision &+= 1
            if !mergingBoardRead {
                boardRevision &+= 1
            }
        }
    }

    /// Bumped by every change to `tasks` except a board's own read (see
    /// `fetchBuckets`). A board keeps its columns in local state, so it
    /// watches this to reload after a refresh, a live-refresh tick that found
    /// something, or an edit made in a detail pane, sheet or another window.
    /// Without the exception every board read would set off the next one.
    private(set) var boardRevision: UInt64 = 0
    @ObservationIgnored private var mergingBoardRead = false

    var projects: [Project] = []
    /// Archived projects, loaded on demand for the Archived view. Kept separate
    /// from `projects`, which only ever holds active (non-archived) projects.
    var archivedProjects: [Project] = []
    var labels: [VLabel] = []
    var notifications: [VNotification] = []
    var selectedProject: Project?
    var widgetListToOpen: WidgetListSource?

    /// `project` as last read from the server. A project opened from the cache
    /// has no `views`, without which it shows no board and a saved filter shows
    /// no tasks, so a screen that stays open has to pick up the full copy.
    func latest(_ project: Project) -> Project {
        guard let current = projects.first(where: { $0.id == project.id }) else { return project }
        return current.views == nil && project.views != nil ? project : current
    }

    /// IDs of parent projects the user has collapsed in the sidebar / project
    /// list. Projects expand by default (absent here = expanded). Persisted to
    /// `UserDefaults` so the tree keeps its shape across launches.
    var collapsedProjectIDs: Set<Int64> = AppState.loadCollapsedProjectIDs() {
        didSet { AppState.saveCollapsedProjectIDs(collapsedProjectIDs) }
    }

    /// Whether a project's sub-projects are currently shown.
    func isProjectExpanded(_ id: Int64) -> Bool {
        !collapsedProjectIDs.contains(id)
    }

    /// Expands or collapses a project's sub-projects, persisting the change.
    func setProjectExpanded(_ expanded: Bool, for id: Int64) {
        if expanded {
            collapsedProjectIDs.remove(id)
        } else {
            collapsedProjectIDs.insert(id)
        }
    }

    private static let collapsedProjectsKey = "collapsedProjectIDs"

    private static func loadCollapsedProjectIDs() -> Set<Int64> {
        let stored = UserDefaults.standard.array(forKey: collapsedProjectsKey) as? [NSNumber] ?? []
        return Set(stored.map(\.int64Value))
    }

    private static func saveCollapsedProjectIDs(_ ids: Set<Int64>) {
        UserDefaults.standard.set(ids.map { NSNumber(value: $0) }, forKey: collapsedProjectsKey)
    }

    var searchQuery: String = ""
    var activeFilter: TaskFilter?
    /// The advanced filter sheet's choices, applied on top of `tasks` by
    /// `applyingFilters(to:)`. Never used to replace `tasks` itself.
    var advancedFilter = AdvancedTaskFilter()
    var pendingOperationsCount: Int = 0
    var isRetrying: Bool = false

    /// Bumped when the user opens the app via the widget's "+ Add Task" shortcut
    /// or the mdone://create URL. Observed by MainTabView (switch to Inbox) and
    /// QuickAddBar (focus the text field).
    var quickAddTrigger: UUID?

    // Calendar integration
    var calendarEvents: [CalendarEvent] = []
    var calendarAccessGranted: Bool = false
    private let calendarService = CalendarService()

    /// Changes whenever the visible-calendar selection changes. Calendar
    /// views key their event fetch on this so toggling a calendar refreshes
    /// the grid and day list immediately, not just the Today view.
    private(set) var calendarFilterToken = UUID()

    /// Called when the user marks a task done, including a repeating task
    /// the server hands back undone with its next date.
    var onTaskCompleted: ((Int64) -> Void)?
    var onTaskDeleted: ((Int64) -> Void)?

    /// The most recently completed task, eligible for shake-to-undo on iPhone.
    /// Holds the task as it was *before* completion so undo can restore it.
    /// Replaced when a newer task is completed, and cleared once undone or if
    /// the same task is un-completed by other means.
    private(set) var undoableCompletion: VTask?

    /// One completion, as an event views can react to. Set on every
    /// completion, even of the same task twice, because `id` is new each
    /// time. The Mac and iPad register it with the window's undo manager
    /// (Edit > Undo, Cmd+Z) and the iPad shows an undo toast (#325).
    struct CompletionEvent: Identifiable {
        let id = UUID()
        /// The task as it was before completion.
        let task: VTask
    }

    private(set) var lastCompletionEvent: CompletionEvent?

    var canUndoLastCompletion: Bool {
        undoableCompletion != nil
    }

    var undoableCompletionTitle: String? {
        undoableCompletion?.title
    }

    /// Per-project ordered task lists fetched from the view endpoint (preserves positions).
    var projectTaskCache: [Int64: [VTask]] = [:] {
        didSet { listRevision &+= 1 }
    }

    /// Bumped by every change to the lists above (and by sign-in/out) so a
    /// quiet background read that raced a local change is thrown away
    /// instead of putting older rows back. See `refreshVisibleList`.
    @ObservationIgnored private var listRevision: UInt64 = 0
    @ObservationIgnored private let liveListRefresh = LiveListRefresh()
    /// The server's task list as of the last full quiet read; `nil` until one
    /// has run. See `refreshVisibleList`.
    @ObservationIgnored private var liveChangeMarker: TaskChangeMarker?
    @ObservationIgnored private var lastFullListRead: Date = .distantPast
    /// How long live refresh may trust the change check alone before reading
    /// the full list anyway, for the changes that do not bump a task's
    /// `updated` time, such as a reorder (see `TaskChangeMarker`).
    static let fullListReadInterval: TimeInterval = 5 * 60
    /// The clock live refresh reads. Tests move it forward.
    @ObservationIgnored var now: () -> Date = Date.init

    /// Sort choices changed this session, keyed by list. Lives here rather
    /// than in view state so it survives navigation and so every screen
    /// showing the same project agrees; `UserDefaults` holds the rest.
    private var sortPreferences: [TaskSortScope: TaskSortPreference] = [:]

    /// Bumped by every reorder so a refetch started by an earlier drag cannot
    /// overwrite the order a later drag produced.
    @ObservationIgnored private var reorderGeneration = 0

    // MARK: Team features (#272)

    /// The signed-in user. Read while Team features is on, for the "Assigned
    /// to me" filter, and when a task's comments open, to know which comments
    /// are the user's own. Nil until loaded, and after sign-out.
    private(set) var currentUser: User?

    /// Each task's comment count, from the list reads that carry one (#2).
    /// Kept apart from `tasks` because a single-task read or an update answer
    /// has no count in it, and replacing the task would otherwise drop the
    /// badge until the next full refresh.
    private(set) var commentCounts: [Int64: Int64] = [:]

    /// Who each project's tasks can be assigned to, read when the assignee
    /// picker opens and kept for the session.
    private(set) var assignableUsers: [Int64: [User]] = [:]

    var unreadNotificationCount: Int {
        notifications.filter(\.isUnread).count
    }

    /// The live instance backing the UI, set on init. App Intents run in the
    /// app process without access to the SwiftUI environment, so this is their
    /// only route to app state. Touch it from the main actor only.
    weak static var shared: AppState?

    /// `taskService` is injectable so tests can drive the network paths
    /// (e.g. `undoLastCompletion`) through a mocked `APIClient`.
    init(
        taskService: TaskService = TaskService(),
        projectService: ProjectService = ProjectService(),
        labelService: LabelService = LabelService(),
        userService: UserService = UserService(),
        serverInfoService: ServerInfoService = ServerInfoService(),
        commentService: CommentService = CommentService(),
        widgetTokenService: WidgetTokenService = .shared
    ) {
        self.taskService = taskService
        self.projectService = projectService
        self.labelService = labelService
        self.userService = userService
        self.serverInfoService = serverInfoService
        self.commentService = commentService
        self.widgetTokenService = widgetTokenService
        AppState.shared = self
    }

    private let taskService: TaskService
    private let projectService: ProjectService
    private let labelService: LabelService
    private let userService: UserService
    private let serverInfoService: ServerInfoService
    private let commentService: CommentService
    private let widgetTokenService: WidgetTokenService

    /// Deletes the widgets' token from the server after a sign-out, which does
    /// not wait for it. Kept so tests can.
    private(set) var widgetTokenRevocation: Task<Void, Never>?

    /// The signed-in server's Vikunja version. Nil until `/info` has answered,
    /// and when its version string has no number in it.
    private(set) var serverVersion: VikunjaVersion?
    /// Drives the "update your server" alert, shown once per launch.
    var showServerUpdateNotice = false

    /// Whether the server is older than `VikunjaVersion.minimumSupported`.
    /// An unknown version is never treated as old.
    var serverNeedsUpdate: Bool {
        serverVersion.map { $0 < .minimumSupported } ?? false
    }

    /// Left behind by the one-time notice of #290. Nothing reads it any more;
    /// logout still removes it so it does not linger.
    private static let serverUpdateNoticeSeenKey = "serverUpdateNoticeSeen"
    private let authService = AuthService.shared
    private let notificationService = NotificationService.shared

    private var syncService: SyncService?
    private var networkMonitor: NetworkMonitor?
    private var wasDisconnected: Bool = false
    private var temporaryIdCounter: Int64 = 0
    @ObservationIgnored private var activeTaskUpdates: Set<Int64> = []
    @ObservationIgnored private var taskUpdateWaiters: [Int64: [CheckedContinuation<Void, Never>]] = [:]

    var isOffline: Bool {
        !(networkMonitor?.isConnected ?? true)
    }

    /// True while the visible lists come from the on-device cache because the
    /// last refresh couldn't reach the server (device offline, or the server
    /// unreachable on an otherwise-working connection). Drives the offline
    /// banner and the "no cached data" empty state.
    private(set) var isShowingCachedData: Bool = false

    /// Cache hydration runs once per session, on the first refresh. Later
    /// refreshes have either replaced the lists from the network or kept the
    /// hydrated ones, so re-reading SwiftData would only cost a main-thread
    /// fetch.
    private var hasHydratedFromCache = false

    /// Polls the APIClient's retry state and updates the published `isRetrying` property.
    @MainActor
    func updateRetryState() async {
        isRetrying = await APIClient.shared.isRetrying
    }

    /// Tracks whether `registerAPIClientHandlers()` has installed the
    /// refreshed-tokens and session-expired callbacks on `APIClient.shared`.
    /// Installation is idempotent but we skip the actor hop after the first
    /// successful pass.
    private var handlersRegistered: Bool = false

    /// Installs the APIClient → AppState callbacks. Must be awaited **before**
    /// any network traffic so refreshed tokens get persisted and unrecoverable
    /// 401s push the user back to the login screen instead of hanging on a
    /// stale session.
    ///
    /// Previously this lived in `init()` inside an unstructured `Task`, which
    /// raced the first network call. Every public entry point that touches the
    /// network (`checkAuth`, `login`, `loginWithCredentials`) now awaits this
    /// up-front instead.
    @MainActor
    func registerAPIClientHandlers() async {
        guard !handlersRegistered else { return }
        await APIClient.shared.setOnTokensUpdated { token, refreshToken in
            AuthService.shared.saveToken(token)
            if let refreshToken {
                AuthService.shared.saveRefreshToken(refreshToken)
            }
        }
        // The widget renews the JWT on its own and rotates the cookie when it
        // does, so the client re-reads the shared pair before refreshing.
        await APIClient.shared.setStoredSessionProvider {
            (SharedTokenStore.get(), SharedTokenStore.getRefreshToken())
        }
        await APIClient.shared.setOnSessionExpired { [weak self] in
            Task { @MainActor [weak self] in
                await self?.expireSession()
            }
        }
        handlersRegistered = true
    }

    func configureSyncService(_ syncService: SyncService, networkMonitor: NetworkMonitor) {
        self.syncService = syncService
        self.networkMonitor = networkMonitor
        wasDisconnected = !networkMonitor.isConnected
    }

    @MainActor
    func handleConnectivityChange(isConnected: Bool) {
        if isConnected, wasDisconnected {
            wasDisconnected = false
            Task { await onNetworkRestored() }
        } else if !isConnected {
            wasDisconnected = true
        }
    }

    @MainActor
    func onNetworkRestored() async {
        await syncService?.processPendingOperations()
        // Read the queue's leftovers before refreshing: a refresh overwrites the
        // local tasks, and the failure messages name tasks by title.
        collectFailedOperations()
        refreshPendingState()
        await refreshAll()
    }

    var overdueTasks: [VTask] {
        tasks.filter { $0.isOverdue && !$0.isDueToday }
            .sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
    }

    var todayTasks: [VTask] {
        tasks.filter(\.isDueToday).sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
    }

    /// Today's list when Calm Mode is on: overdue tasks fold in alongside
    /// today's, so they aren't singled out. `overdueTasks` and `todayTasks`
    /// are disjoint by construction, so this is a simple union (overdue first).
    var calmModeTodayTasks: [VTask] {
        overdueTasks + todayTasks
    }

    var tomorrowTasks: [VTask] {
        tasks.filter(\.isDueTomorrow).sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
    }

    var thisWeekTasks: [VTask] {
        tasks.filter { $0.isDueThisWeek && !$0.isDueToday && !$0.isDueTomorrow }
            .sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
    }

    var upcomingTasks: [VTask] {
        tasks.filter {
            guard let dueDate = $0.effectiveDueDate, !$0.done else { return false }
            let calendar = Calendar.current
            guard let weekEnd = calendar.date(byAdding: .day, value: 7, to: calendar.startOfDay(for: Date()))
            else { return false }
            return dueDate > weekEnd
        }
        .sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
    }

    var noDateTasks: [VTask] {
        tasks.filter { $0.effectiveDueDate == nil && !$0.done }
    }

    var activeTasks: [VTask] {
        tasks.filter { !$0.done }
    }

    /// Whether a search, a filter chip or the advanced filter is narrowing
    /// the list, in which case the task screens show flat results instead of
    /// their usual sections.
    var isFiltering: Bool {
        !searchQuery.isEmpty || activeFilter != nil || advancedFilter.isActive
    }

    var filteredTasks: [VTask] {
        applyingFilters(to: tasks)
    }

    /// Applies the advanced filter, the active chip and the search text to
    /// `tasks`, in that order. Everything here is local: `tasks` already holds
    /// every page, so nothing is fetched and nothing is overwritten, which is
    /// what keeps a refresh from silently dropping a filter.
    func applyingFilters(to tasks: [VTask]) -> [VTask] {
        var result = advancedFilter.apply(to: tasks)

        if let activeFilter {
            result = activeFilter.apply(to: result)
        }

        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            result = result.filter { Self.task($0, matchesSearch: query) }
        }

        return result
    }

    /// Case- and diacritic-insensitive match on the title or description.
    static func task(_ task: VTask, matchesSearch query: String) -> Bool {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        if task.title.range(of: query, options: options) != nil {
            return true
        }
        return task.description?.range(of: query, options: options) != nil
    }

    // MARK: - Current (long-running) tasks

    /// Title of the dedicated Vikunja label that marks a task as "Current".
    static let currentLabelTitle = "Current"

    private static let currentLabelIdKey = "currentLabelId"

    /// The persisted id of the "Current" label, if one has been resolved
    /// before. Stored so renaming the label on the server (or another client)
    /// doesn't orphan the marker.
    private var storedCurrentLabelId: Int64? {
        get { (UserDefaults.standard.object(forKey: Self.currentLabelIdKey) as? NSNumber)?.int64Value }
        set {
            if let newValue {
                UserDefaults.standard.set(NSNumber(value: newValue), forKey: Self.currentLabelIdKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.currentLabelIdKey)
            }
        }
    }

    /// The "Current" label, resolved from the loaded labels by stored id first,
    /// then by title. `nil` until one exists; it's created lazily the first
    /// time a task is marked Current.
    var currentLabel: VLabel? {
        if let id = storedCurrentLabelId, let match = labels.first(where: { $0.id == id }) {
            return match
        }
        return labels.first { $0.title.caseInsensitiveCompare(Self.currentLabelTitle) == .orderedSame }
    }

    /// Whether `task` carries the "Current" label.
    func isCurrent(_ task: VTask) -> Bool {
        guard let currentLabel else { return false }
        return task.labels?.contains { $0.id == currentLabel.id } ?? false
    }

    /// Active (not done) tasks marked "Current", most recently touched first.
    var currentTasks: [VTask] {
        guard let currentLabel else { return [] }
        return tasks
            .filter { !$0.done && ($0.labels?.contains { $0.id == currentLabel.id } ?? false) }
            .sorted { ($0.updated ?? .distantPast) > ($1.updated ?? .distantPast) }
    }

    func checkAuth() async {
        await registerAPIClientHandlers()
        let authenticated = authService.isAuthenticated()
        if authenticated {
            await configureAPIClient()
            // Sync credentials to the widget extension: server URL via the App
            // Group UserDefaults (non-sensitive), token via the shared keychain
            // item — never the defaults, which are cleartext on disk.
            if let serverURL = authService.getServerURL() {
                SharedKeys.sharedDefaults.set(serverURL, forKey: SharedKeys.serverURLKey)
                // Builds before the widget renewed its own JWT kept the
                // refresh cookie private. Fill in only what is missing, never
                // over a pair the widget may have rotated.
                authService.shareCredentialsIfMissing()
            }
        }
        isAuthenticated = authenticated
    }

    /// Read through the configured API client only. The link cannot select a
    /// destination for credentials, even while another request changes auth.
    @MainActor
    func loadLinkedTask(_ link: TaskDeepLink) async throws -> VTask {
        guard isAuthenticated else { throw TaskLinkFailure.signIn }
        guard link.matches(serverURL: authService.getServerURL()) else { throw TaskLinkFailure.wrongServer }
        guard !isOffline else { throw TaskLinkFailure.offline }
        let session = authRevision
        let task: VTask
        do {
            task = try await taskService.fetchTask(id: link.taskID)
        } catch let error as NetworkError {
            switch error {
            case .serverError(statusCode: 404, message: _), .serverError(statusCode: 403, message: _),
                 .missingPermission:
                throw TaskLinkFailure.unavailable
            case .networkUnavailable, .serverUnreachable, .timeout:
                throw TaskLinkFailure.offline
            default: throw error
            }
        }
        try Task.checkCancellation()
        guard isAuthenticated, authRevision == session, link.matches(serverURL: authService.getServerURL()) else {
            throw TaskLinkFailure.changedSession
        }
        guard task.id == link.taskID else { throw TaskLinkFailure.unavailable }
        // Keep the existing store as the single source of truth for editing.
        // Never replace a pending local edit with this navigation read.
        if hasPendingChanges(task.id), let local = tasks.first(where: { $0.id == task.id }) {
            return local
        }
        if let index = tasks.firstIndex(where: { $0.id == task.id }) {
            tasks[index] = task
        } else {
            tasks.append(task)
        }
        return task
    }

    func configureAPIClient() async {
        guard let serverURL = authService.getServerURL(),
              let token = authService.getToken() else { return }
        await APIClient.shared.configure(
            serverURL: serverURL,
            token: token,
            refreshToken: authService.getRefreshToken()
        )
    }

    /// How a session's access token is obtained. The rest of logging in is
    /// identical whichever of these is used, which is what `completeLogin`
    /// exists to stop us copying three times (noted in the PR #103 review).
    private enum LoginMethod {
        case apiToken(String)
        /// `totpPasscode` is nil when the user left the two-factor field
        /// empty, so the request omits it rather than sending "".
        case credentials(username: String, password: String, totpPasscode: String?)
        /// `redirectURI` must be byte-identical to the one sent on the
        /// authorization request, or Vikunja's exchange fails with
        /// `invalid_grant`. Thread the same constant through, never rebuild it.
        case oidc(provider: String, code: String, redirectURI: String)
    }

    @MainActor
    func login(serverURL: String, token: String, proxyHeaders: ProxyHeaders = .empty) async throws {
        try await completeLogin(serverURL: serverURL, proxyHeaders: proxyHeaders, using: .apiToken(token))
    }

    /// Signs in with a username and password, plus the account's two-factor
    /// passcode when it has one (issue #179). Throws `NetworkError.totpRequired`
    /// when the account needs a passcode and none was given, so the setup
    /// screen can reveal the field.
    @MainActor
    func loginWithCredentials(
        serverURL: String,
        username: String,
        password: String,
        totpPasscode: String? = nil,
        proxyHeaders: ProxyHeaders = .empty
    ) async throws {
        try await completeLogin(
            serverURL: serverURL,
            proxyHeaders: proxyHeaders,
            using: .credentials(username: username, password: password, totpPasscode: totpPasscode)
        )
    }

    /// Finishes an OIDC login with the code the auth session brought back.
    ///
    /// The `state` check has already happened in `OIDCLogin.parseCallback`; by
    /// the time a code reaches here it belongs to a session this app started.
    @MainActor
    func loginWithOIDC(
        serverURL: String,
        provider: String,
        code: String,
        redirectURI: String,
        proxyHeaders: ProxyHeaders = .empty
    ) async throws {
        try await completeLogin(
            serverURL: serverURL,
            proxyHeaders: proxyHeaders,
            using: .oidc(provider: provider, code: code, redirectURI: redirectURI)
        )
    }

    /// The shared spine of every login: obtain a token, prove it works, persist
    /// it, flip the flag.
    ///
    /// `isLoading` is set and cleared here rather than in the callers, so a
    /// throw from any of them still clears the spinner.
    @MainActor
    private func completeLogin(serverURL: String, proxyHeaders: ProxyHeaders, using method: LoginMethod) async throws {
        isLoading = true
        // A reset, not a message. The setup screen shows its own error from the
        // thrown value; assigning here too would show the user the same thing
        // twice on two different surfaces.
        errorMessage = nil
        defer { isLoading = false }

        await registerAPIClientHandlers()

        let url = serverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        try await requireSupportedServer(url, proxyHeaders: proxyHeaders)
        let loginClient = APIClient()
        await loginClient.configure(serverURL: url, token: "", proxyHeaders: proxyHeaders)
        let (token, refreshToken) = try await obtainToken(using: method, client: loginClient)

        // Configure with the token plus any refresh cookie, so ordinary
        // requests and the 401 retry path both have what they need.
        await loginClient.configure(
            serverURL: url,
            token: token,
            refreshToken: refreshToken,
            proxyHeaders: proxyHeaders
        )

        // Validate by fetching projects: works with both JWT and API tokens.
        // One page is enough to prove the credentials are good; the full
        // paginated list is loaded by refreshAll().
        let projects: [Project]
        do {
            projects = try await loginClient.fetchList(Endpoint.projects())
        } catch let NetworkError.serverError(statusCode, _) where statusCode == 404 {
            throw NetworkError.serverTooOld(version: nil)
        }
        #if DEBUG
        print("[mDone] Validation OK - got \(projects.count) projects")
        #endif

        let accessToken = await loginClient.currentToken() ?? token
        let currentRefreshToken = await loginClient.currentRefreshToken()
        // One left by an earlier session may belong to another account.
        await widgetTokenService.endSession()
        try SharedProxyHeaderStore.save(proxyHeaders, for: url)
        // Goes through AuthService, never the keychain directly: saveToken also
        // mirrors into SharedTokenStore and saveServerURL into the app group,
        // which is how the widgets stay signed in.
        authService.saveServerURL(url)
        authService.saveToken(accessToken)
        if let currentRefreshToken {
            authService.saveRefreshToken(currentRefreshToken)
        } else {
            // An API-token login has no cookie. Drop one left by an earlier
            // session so neither the app nor the widget tries to spend it.
            authService.deleteRefreshToken()
        }
        await APIClient.shared.configure(serverURL: url, token: accessToken, refreshToken: currentRefreshToken)
        isAuthenticated = true
    }

    /// Refuses a server too old for the v2 API before any credentials are sent
    /// to it, so the user reads "update your server" rather than a 404 (#291).
    ///
    /// Only a version the server states outright counts. If `/info` cannot be
    /// read or reports something unparseable, sign-in carries on, and a server
    /// that turns out to have no v2 routes is caught by the 404 check on the
    /// validation fetch in `completeLogin`. A 404 from `/login` itself proves
    /// nothing: a server with local sign-in disabled answers the same way.
    @MainActor
    private func requireSupportedServer(_ serverURL: String, proxyHeaders: ProxyHeaders) async throws {
        guard let url = URL(string: serverURL),
              let info = try? await serverInfoService.fetch(from: url, proxyHeaders: proxyHeaders),
              let version = info.version.flatMap(VikunjaVersion.init),
              version < .minimumSupported
        else { return }
        throw NetworkError.serverTooOld(version: version)
    }

    /// The only part that differs per login method.
    @MainActor
    private func obtainToken(
        using method: LoginMethod,
        client: APIClient
    ) async throws -> (token: String, refreshToken: String?) {
        switch method {
        case let .apiToken(token):
            // Personal API tokens have no refresh cookie. Returning nil keeps
            // this path identical to before: persisting a stray refresh token
            // would flip the 401 branch from "expire the session" to "try to
            // refresh it", which cannot work for an API token.
            return (token, nil)

        case let .credentials(username, password, totpPasscode):
            do {
                let response: LoginResponse = try await client.send(
                    Endpoint.login,
                    body: LoginRequest(username: username, password: password, totpPasscode: totpPasscode)
                )
                return await (response.token, client.currentRefreshToken())
            } catch let error as NetworkError {
                // Vikunja cannot tell a missing passcode from a wrong one; we can.
                throw error.forCredentialLogin(sentPasscode: totpPasscode != nil)
            }

        case let .oidc(provider, code, redirectURI):
            let response: LoginResponse = try await client.send(
                Endpoint.openIDCallback(provider: provider),
                body: OIDCCallbackRequest(code: code, redirectUrl: redirectURI)
            )
            return await (response.token, client.currentRefreshToken())
        }
    }

    @MainActor
    func logout() async {
        #if DEBUG
        print("[mDone] logout() called")
        #endif
        let endedSession = await widgetTokenService.endSession()
        authService.clearAll()
        UserDefaults.standard.removeObject(forKey: Self.serverUpdateNoticeSeenKey)
        await tearDownSession(clearingCache: true)
        if let endedSession {
            // Last, and without waiting: signing out must work offline too.
            widgetTokenRevocation = Task { await revokeWidgetToken(of: endedSession) }
        }
    }

    @MainActor
    private func revokeWidgetToken(of session: WidgetTokenService.Session) async {
        #if os(iOS)
        // People sign out and leave; give the request time to finish.
        var backgroundTask = UIBackgroundTaskIdentifier.invalid
        let endBackgroundTask = {
            guard backgroundTask != .invalid else { return }
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
        backgroundTask = UIApplication.shared.beginBackgroundTask { endBackgroundTask() }
        defer { endBackgroundTask() }
        #endif
        await widgetTokenService.revoke(session)
    }

    /// Called when the server stops accepting our credentials (refresh failed,
    /// API token revoked, etc.). Drops the session creds but keeps the server
    /// URL so the user only has to re-enter their password on the next launch.
    /// Issue #80: previously a stale JWT triggered a full `clearAll()`, which
    /// wiped the server URL too.
    @MainActor
    func expireSession() async {
        #if DEBUG
        print("[mDone] expireSession() called")
        #endif
        // Nothing can be revoked without a login. The next sign-in clears it up.
        await widgetTokenService.endSession()
        authService.clearSession()
        // Keep the cache: it's the same account, and the user only has to
        // re-enter their password. Their tasks stay readable in the meantime.
        await tearDownSession(clearingCache: false)
    }

    @MainActor
    private func tearDownSession(clearingCache: Bool) async {
        await APIClient.shared.clearCredentials()
        tasks = []
        projects = []
        labels = []
        notifications = []
        currentUser = nil
        commentCounts = [:]
        assignableUsers = [:]
        serverVersion = nil
        showServerUpdateNotice = false
        isAuthenticated = false
        isShowingCachedData = false

        if clearingCache {
            syncService?.clearCache()
            pendingOperationsCount = 0
        }
        // Let the next session hydrate from whatever cache survives.
        hasHydratedFromCache = false

        // Clear cached widget data and refresh widgets
        SharedKeys.sharedDefaults.removeObject(forKey: SharedKeys.widgetDataKey)
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Fills the in-memory lists from the on-device cache so the app has
    /// content before (and without) a network round trip. Only fills lists that
    /// are still empty, so it can never clobber fresher data from the server.
    ///
    /// Issue #144: nothing ever read the cache, so launching offline sat on a
    /// blocking spinner for the whole retry backoff and then showed an empty
    /// list, even though the user had synced moments earlier.
    @MainActor
    func hydrateFromCache() {
        guard let syncService else { return }
        hasHydratedFromCache = true

        if tasks.isEmpty, let cached = try? syncService.loadCachedTasks(), !cached.isEmpty {
            tasks = cached
        }
        if projects.isEmpty, let cached = try? syncService.loadCachedProjects(), !cached.isEmpty {
            projects = cached
        }
        if labels.isEmpty, let cached = try? syncService.loadCachedLabels(), !cached.isEmpty {
            labels = cached
        }
        refreshPendingState()
    }

    /// Persists the freshly-fetched lists so the next launch has something to
    /// show while offline. Cache writes are best-effort: a SwiftData failure
    /// must not turn a successful refresh into a visible error.
    @MainActor
    private func persistToCache() {
        guard let syncService else { return }
        do {
            try syncService.cacheTasks(tasks)
            try syncService.cacheProjects(projects)
            try syncService.cacheLabels(labels)
        } catch {
            #if DEBUG
            print("[mDone] persistToCache failed: \(error)")
            #endif
        }
    }

    @MainActor
    func refreshAll() async {
        #if DEBUG
        print("[mDone] refreshAll() called")
        #endif

        if !hasHydratedFromCache {
            hydrateFromCache()
        }

        // Offline: serve the cache instead of firing requests that can only
        // fail. Skipping the network here is what keeps the loading overlay
        // from sitting over an empty screen for the whole retry backoff.
        if isOffline {
            isShowingCachedData = true
            #if DEBUG
            print("[mDone] refreshAll: offline, serving \(tasks.count) cached tasks")
            #endif
            return
        }

        // Anything queued offline goes out before we read, so the state we
        // fetch already includes it. This is also what drains the queue when the
        // server simply became reachable again without the device's own link
        // ever dropping, which `onNetworkRestored` would never see.
        if pendingOperationsCount > 0, let syncService {
            await syncService.processPendingOperations()
            collectFailedOperations()
            refreshPendingState()
        }

        isLoading = true

        #if os(iOS)
        // Request background execution time so in-flight network requests
        // can finish if the user switches away mid-refresh (issue #49).
        let bgTaskId = UIApplication.shared.beginBackgroundTask {
            // Expiration handler — nothing to clean up, the requests will
            // be cancelled by the system after this returns.
        }
        #endif

        defer {
            isLoading = false
            isRetrying = false
            #if os(iOS)
            if bgTaskId != .invalid {
                UIApplication.shared.endBackgroundTask(bgTaskId)
            }
            #endif
        }

        do {
            // All three at once: each waited for the one before it, which
            // made a refresh a long chain of round trips (#276).
            async let fetchedTasks = taskService.fetchAllTasks(perPage: 200)
            async let fetchedProjects = projectService.fetchProjects()
            async let fetchedLabels = labelService.fetchLabels()

            tasks = try await fetchedTasks
            recordCommentCounts(from: tasks)
            await updateRetryState()
            #if DEBUG
            print("[mDone] refreshAll: got \(tasks.count) tasks")
            #endif
            projects = try await fetchedProjects
            // Siri's vocabulary for "add a task to <project> in mDone".
            MDoneAppShortcuts.updateAppShortcutParameters()
            await updateRetryState()
            #if DEBUG
            print("[mDone] refreshAll: got \(projects.count) projects")
            #endif

            labels = try await fetchedLabels
            #if DEBUG
            print("[mDone] refreshAll: got \(labels.count) labels")
            #endif

            await refreshCachedProjectOrders()
            // A widget can be configured even with Team features turned off.
            await loadSignedInUserIfNeeded()

            errorMessage = nil
            activeError = nil
            isShowingCachedData = false
            #if DEBUG
            print("[mDone] refreshAll: SUCCESS")
            #endif

            persistToCache()
            pushWidgetData()
            WidgetCenter.shared.reloadAllTimelines()

            // The lists are up to date now; reminders and calendar events
            // follow without holding the spinner (#276).
            isLoading = false
            let notificationsEnabled = UserDefaults.standard.bool(forKey: "notificationsEnabled")
            if notificationsEnabled {
                await notificationService.scheduleReminders(for: tasks)
            }
            await refreshCalendarEvents()
            // Here rather than in `completeLogin`: every sign-in is followed
            // by a refresh, and so is every launch of someone already signed
            // in, with a login the server has just accepted.
            await widgetTokenService.ensureToken()
        } catch let error as NetworkError {
            #if DEBUG
            print("[mDone] refreshAll: NetworkError: \(error)")
            #endif
            if case .unauthorized = error {
                #if DEBUG
                print("[mDone] refreshAll: got .unauthorized, expiring session")
                #endif
                await expireSession()
            }
            markCachedIfUnreachable(error)
            handleError(error)
        } catch {
            #if DEBUG
            print("[mDone] refreshAll: other error: \(error)")
            #endif
            markCachedIfUnreachable(error)
            handleError(error)
        }
    }

    /// Re-reads the list view of every project whose order this session has
    /// cached, so a full refresh brings the per-project order along with the
    /// tasks. Without it a task moved into a project by another client, or by
    /// a queued offline edit replayed just before this refresh, would sit at
    /// the bottom of that project's manual order until its screen was
    /// reopened (issue #185). Only projects opened this session are cached,
    /// so this is a handful of requests at most, read together rather than
    /// in turn (#276). Orders for projects that no longer exist are dropped.
    @MainActor
    private func refreshCachedProjectOrders() async {
        let cachedIds = Set(projectTaskCache.keys)
        let stillPresent = projects.filter { cachedIds.contains($0.id) }
        let goneIds = cachedIds.subtracting(stillPresent.map(\.id))
        for id in goneIds {
            projectTaskCache[id] = nil
        }
        await withTaskGroup(of: (Int64, [VTask]?).self) { group in
            for project in stillPresent {
                group.addTask { await (project.id, self.loadProjectTasks(project: project)) }
            }
            for await (projectId, viewTasks) in group {
                if let viewTasks {
                    applyProjectTasks(viewTasks, projectId: projectId)
                }
            }
        }
    }

    /// Flags the UI as showing cached data when a refresh failed for
    /// connectivity reasons. `NetworkMonitor` only reports the device's own
    /// link, so a reachable Wi-Fi with an unreachable Vikunja (VPN down, server
    /// off the LAN) leaves `isOffline` false; without this the user would get a
    /// stale list with no indication it wasn't refreshed.
    @MainActor
    private func markCachedIfUnreachable(_ error: Error) {
        switch NetworkError.friendly(from: error) {
        case .networkUnavailable, .timeout, .serverUnreachable:
            isShowingCachedData = true
        default:
            break
        }
    }

    /// Vikunja's task-update/toggle response returns `labels: null` and
    /// `related_tasks: null` (it doesn't echo either). Replacing the local task
    /// wholesale with that response would drop its labels until the next full
    /// refresh, which made a Current task vanish from its section the moment
    /// you edited it (e.g. changed its progress), and would likewise wipe its
    /// subtask list and count. Carry both forward when the response omits them.
    /// Neither is edited via the task-update endpoint (labels use the label
    /// endpoints, relations the relation endpoints), so this can't mask a user
    /// edit. Reminders *are* sent in the update request, so we let the
    /// response drive them.
    static func preservingRelations(existing: VTask, response: VTask) -> VTask {
        var result = response
        if result.labels == nil {
            result.labels = existing.labels
        }
        if result.relatedTasks == nil {
            result.relatedTasks = existing.relatedTasks
        }
        return result
    }

    private func taskSnapshot(id: Int64) -> VTask? {
        if let task = tasks.first(where: { $0.id == id }) {
            return task
        }
        for task in tasks {
            guard let groups = task.relatedTasks else { continue }
            for relatedTasks in groups.values {
                if let related = relatedTasks.first(where: { $0.id == id }) {
                    return related
                }
            }
        }
        return nil
    }

    /// Serializes full-replace updates for one task while allowing different
    /// tasks to update concurrently. Vikunja has no field-level conflict
    /// resolution, so overlapping requests for the same task can otherwise
    /// apply stale preserved fields after a newer edit.
    @MainActor
    private func acquireTaskUpdateSlot(id: Int64) async -> Bool {
        guard !Task.isCancelled else { return false }
        if activeTaskUpdates.insert(id).inserted {
            return true
        }
        await withCheckedContinuation { continuation in
            taskUpdateWaiters[id, default: []].append(continuation)
        }
        guard !Task.isCancelled else {
            releaseTaskUpdateSlot(id: id)
            return false
        }
        return true
    }

    @MainActor
    private func releaseTaskUpdateSlot(id: Int64) {
        guard var waiters = taskUpdateWaiters[id], !waiters.isEmpty else {
            activeTaskUpdates.remove(id)
            taskUpdateWaiters.removeValue(forKey: id)
            return
        }

        let next = waiters.removeFirst()
        if waiters.isEmpty {
            taskUpdateWaiters.removeValue(forKey: id)
        } else {
            taskUpdateWaiters[id] = waiters
        }
        next.resume()
    }

    /// Merges an update response without losing schedule fields Vikunja may omit.
    /// Explicit clear flags still win over both the response and the old value.
    static func preservingSchedule(
        existing: VTask?,
        response: VTask,
        request: TaskUpdateRequest
    ) -> VTask {
        var result = existing.map {
            preservingRelations(existing: $0, response: response)
        } ?? response
        if request.clearDueDate == true {
            result.dueDate = nil
        } else if result.effectiveDueDate == nil {
            result.dueDate = request.dueDate ?? existing?.effectiveDueDate
        }
        if request.clearStartDate == true {
            result.startDate = nil
        } else if result.effectiveStartDate == nil {
            result.startDate = request.startDate ?? existing?.effectiveStartDate
        }
        if request.clearEndDate == true {
            result.endDate = nil
        } else if result.effectiveEndDate == nil {
            result.endDate = request.endDate ?? existing?.effectiveEndDate
        }
        if result.repeatAfter == nil {
            result.repeatAfter = request.repeatAfter ?? existing?.repeatAfter
        }
        if result.repeatMode == nil {
            result.repeatMode = request.repeatMode ?? existing?.repeatMode
        }
        if result.reminders == nil {
            result.reminders = request.reminders ?? existing?.reminders
        }
        // Vikunja can echo assignees as bare ids with blank names, so the users
        // that were picked are the truth. When the update did not touch them,
        // the same people already on screen keep their names.
        if let assignees = request.assignees {
            result.assignees = assignees
        } else if let shown = existing?.assignees,
                  (result.assignees ?? []).map(\.id) == shown.map(\.id)
        {
            result.assignees = shown
        }
        return result
    }

    // MARK: - Offline edits (issue #146)

    /// Ids of tasks with an edit still waiting to reach the server.
    private(set) var pendingTaskIds: Set<Int64> = []

    /// Changes abandoned after repeated failures, surfaced once and then cleared.
    var failedSyncMessages: [String] = []

    /// Set at launch when the local store had to be rebuilt or fell back to
    /// memory, so the rebuild is announced rather than silent (issue #155).
    var storeRecoveryMessage: String?

    func hasPendingChanges(_ taskId: Int64) -> Bool {
        pendingTaskIds.contains(taskId)
    }

    /// Applies an edit locally and queues it for replay when the device is
    /// offline, returning the updated task. Returns nil when online, so callers
    /// fall through to their normal network path.
    ///
    /// `request` must be the raw intent, i.e. only the fields the user actually
    /// changed. The queue deliberately stores it un-expanded so replay can merge
    /// it onto a freshly-read task instead of overwriting everything with values
    /// that were current when the device went offline (issue #146).
    @MainActor
    private func queueOfflineEdit(_ request: TaskUpdateRequest, for current: VTask) -> VTask? {
        // `isShowingCachedData` covers the other way to be offline: the link is
        // up but the server isn't reachable (VPN down, server off the LAN). The
        // last refresh already proved that, so queue rather than spend the retry
        // budget rediscovering it.
        guard isOffline || isShowingCachedData, let syncService else { return nil }

        let edit = QueuedTaskEdit(from: request)
        let updated = edit.applied(to: current)
        if let index = tasks.firstIndex(where: { $0.id == updated.id }) {
            tasks[index] = updated
        } else {
            tasks.append(updated)
        }
        syncEmbeddedRelations(with: updated)
        syncService.updateCachedTask(updated)
        syncService.queueTaskEdit(taskId: updated.id, edit: edit)
        refreshPendingState()
        WidgetCenter.shared.reloadAllTimelines()
        return updated
    }

    /// Reports an action that genuinely can't be done offline, without the
    /// pointless 7 seconds of connection retries it used to take to find out.
    @MainActor
    private var isEffectivelyOffline: Bool {
        isOffline || isShowingCachedData
    }

    @MainActor
    private func rejectOffline(_ action: String) {
        errorMessage = "\(action) needs a connection."
        activeError = .networkUnavailable
    }

    @MainActor
    func refreshPendingState() {
        pendingTaskIds = syncService?.pendingTaskIds() ?? []
        // Counted separately from the ids: a task created from Siri while
        // offline is queued with no task id, and it must still be drained
        // and shown in the banner.
        pendingOperationsCount = syncService?.pendingOperationCount() ?? 0
    }

    /// Collects changes the queue gave up on so the user finds out rather than
    /// assuming an edit synced.
    @MainActor
    private func collectFailedOperations() {
        guard let syncService else { return }
        let failed = syncService.failedOperations()
        guard !failed.isEmpty else { return }

        failedSyncMessages = failed.map { operation in
            let title = operation.taskId.flatMap { id in
                tasks.first(where: { $0.id == id })?.title
            }
            let reason = operation.failureReason ?? String(localized: "the server rejected it")
            return title.map { String(localized: "\"\($0)\" could not be synced: \(reason)") }
                ?? String(localized: "A queued change could not be synced: \(reason)")
        }
        syncService.discardFailedOperations()
        refreshPendingState()
    }

    @MainActor
    func toggleTaskDone(_ task: VTask) async {
        guard await acquireTaskUpdateSlot(id: task.id) else { return }
        defer { releaseTaskUpdateSlot(id: task.id) }

        // One request drives both the network call and the response merge, so
        // the merge can never disagree with what was actually sent.
        let current = taskSnapshot(id: task.id) ?? task
        let intent = TaskUpdateRequest(done: !current.done)

        if let updated = queueOfflineEdit(intent, for: current) {
            if updated.done {
                recordCompletionForUndo(current)
            } else {
                clearUndoIfMatches(id: updated.id)
            }
            if intent.done == true {
                onTaskCompleted?(updated.id)
            }
            #if os(iOS)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            #endif
            return
        }

        let request = intent
        do {
            let response = try await taskService.updateTask(id: task.id, request: request)
            let existing = taskSnapshot(id: response.id) ?? current
            let updated = Self.preservingSchedule(
                existing: existing,
                response: response,
                request: request
            )
            if let index = tasks.firstIndex(where: { $0.id == updated.id }) {
                tasks[index] = updated
            } else {
                // Subtasks toggled from a parent's detail view may not be in
                // the live list (some server versions omit done tasks),
                // so insert it here to keep later toggles and counts fresh.
                tasks.append(updated)
            }
            syncEmbeddedRelations(with: updated)
            syncService?.updateCachedTask(updated)
            if updated.done {
                recordCompletionForUndo(current)
            } else {
                clearUndoIfMatches(id: updated.id)
            }
            // A repeating task comes back undone with its next date, but the
            // user still finished this occurrence: focus should move on.
            if intent.done == true {
                onTaskCompleted?(updated.id)
            }
            #if os(iOS)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            #endif
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            handleError(error)
        }
    }

    /// Restores the most recently completed task to its incomplete state.
    /// Invoked by the iPhone shake-to-undo prompt. No-op when nothing is
    /// pending undo. On failure the undo target is kept so the user can retry.
    @MainActor
    func undoLastCompletion() async {
        guard let target = undoableCompletion else { return }
        await undoCompletion(of: target)
    }

    /// Restores `target`, a task as it was before it was completed, to its
    /// incomplete state. Used by shake-to-undo, the iPad undo toast and the
    /// window undo stack on Mac and iPad, which can hold several completions,
    /// so it takes the task rather than assuming the latest one. If `target`
    /// is the pending shake-to-undo target it is consumed, and put back on
    /// failure so the user can retry.
    @MainActor
    func undoCompletion(of target: VTask) async {
        let wasPending = undoableCompletion?.id == target.id
        if wasPending {
            undoableCompletion = nil
        }
        // Only restore the old target if no newer completion was recorded
        // meanwhile, otherwise we'd clobber the more recent undo target and
        // break "undo the most recent completion".
        func keepPendingForRetry() {
            if wasPending, undoableCompletion == nil {
                undoableCompletion = target
            }
        }

        guard await acquireTaskUpdateSlot(id: target.id) else {
            keepPendingForRetry()
            return
        }
        defer { releaseTaskUpdateSlot(id: target.id) }
        let current = taskSnapshot(id: target.id) ?? target
        let intent = TaskUpdateRequest(done: false)

        if queueOfflineEdit(intent, for: current) != nil {
            #if os(iOS)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            #endif
            return
        }

        do {
            let request = intent
            _ = try await taskService.updateTask(id: target.id, request: request)
            // Restore from the freshest local snapshot rather than the update
            // response because Vikunja can omit fields such as the due date.
            // When a refresh has dropped the completed task, `current` falls
            // back to the pre-completion snapshot and is re-inserted below.
            var restored = current
            restored.done = false
            if let index = tasks.firstIndex(where: { $0.id == restored.id }) {
                tasks[index] = restored
            } else {
                tasks.append(restored)
            }
            syncEmbeddedRelations(with: restored)
            syncService?.updateCachedTask(restored)
            #if os(iOS)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            #endif
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            keepPendingForRetry()
            handleError(error)
        }
    }

    /// Records `task` (in its pre-completion state) as the pending shake-to-undo
    /// target and announces the completion. Exposed for testing the tracking logic without a network round-trip.
    func recordCompletionForUndo(_ task: VTask) {
        undoableCompletion = task
        lastCompletionEvent = CompletionEvent(task: task)
    }

    func clearUndoIfMatches(id: Int64) {
        if undoableCompletion?.id == id {
            undoableCompletion = nil
        }
    }

    /// Creates a task and returns it on success (or `nil` on failure).
    /// `@discardableResult` so existing call sites that don't need the new id
    /// stay unchanged.
    @MainActor
    @discardableResult
    func createTask(
        title: String,
        projectId: Int64,
        description: String? = nil,
        dueDate: Date? = nil,
        priority: Int64 = 0,
        labelIds: [Int64] = [],
        assignees: [User] = []
    ) async -> VTask? {
        // Creating offline isn't queueable yet: a queued create has no server id,
        // so any later edit or completion of that task would have nothing to
        // address. Say so immediately rather than spending the retry budget
        // discovering it (issue #146).
        if isEffectivelyOffline {
            rejectOffline("Creating a task")
            return nil
        }

        let request = TaskCreateRequest(title: title, description: description, dueDate: dueDate, priority: priority)
        do {
            var newTask = try await taskService.createTask(projectId: projectId, request: request)
            tasks.append(newTask)
            syncService?.updateCachedTask(newTask)
            // Vikunja ignores labels in the create body, so smart quick add's
            // `*label` goes through the label endpoints once the task exists.
            // A failure here leaves the task created without that label.
            for labelId in labelIds {
                guard let label = labels.first(where: { $0.id == labelId }) else { continue }
                do {
                    try await labelService.addLabel(taskId: newTask.id, labelId: labelId)
                    setLabelLocally(taskId: newTask.id, label: label, present: true)
                } catch {
                    handleError(error)
                }
            }
            // Assigned after the create rather than in its body: one user who
            // cannot see the project makes Vikunja refuse the whole create,
            // and the task matters more than the assignment.
            if !assignees.isEmpty {
                do {
                    try await taskService.setAssignees(taskId: newTask.id, userIds: assignees.map(\.id))
                    setAssigneesLocally(taskId: newTask.id, assignees: assignees)
                } catch {
                    handleError(error)
                }
            }
            await refetchProjectOrder(of: newTask)
            if let updated = tasks.first(where: { $0.id == newTask.id }) {
                newTask = updated
            }
            #if os(iOS)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            #endif
            WidgetCenter.shared.reloadAllTimelines()
            return newTask
        } catch {
            handleError(error)
            return nil
        }
    }

    // MARK: - Assignees (#272)

    /// Reads the signed-in user for "Assigned to me". Does nothing while
    /// Team features is off, so personal use costs no request.
    @MainActor
    func loadCurrentUserIfNeeded() async {
        guard TeamFeaturesPreference.isEnabled(), isAuthenticated, currentUser == nil, !isOffline else { return }
        do {
            currentUser = try await userService.fetchCurrentUser()
        } catch {
            // The filter just stays hidden; nothing else depends on this.
            #if DEBUG
            print("[mDone] loadCurrentUserIfNeeded failed: \(error)")
            #endif
        }
    }

    // MARK: - Comments (#2)

    /// Reads the signed-in user if nothing has yet, whatever the Team features
    /// setting. Comments need it to tell the user's own from everyone else's.
    @MainActor
    func loadSignedInUserIfNeeded() async {
        guard isAuthenticated, currentUser == nil, !isOffline else { return }
        currentUser = try? await userService.fetchCurrentUser()
    }

    /// The task's comment count for its row badge, `0` when unknown.
    func commentCount(for taskId: Int64) -> Int64 {
        commentCounts[taskId] ?? 0
    }

    /// Keeps the counts from a list read. Tasks without one (a read that did
    /// not ask for it) leave the stored count alone.
    @MainActor
    private func recordCommentCounts(from list: [VTask]) {
        var counts = commentCounts
        for task in list {
            if let count = task.commentCount {
                counts[task.id] = count
            }
        }
        if counts != commentCounts {
            commentCounts = counts
        }
    }

    /// Every comment on the task, oldest first, or `nil` when they could not
    /// be read. Comments are not kept offline, so this needs a connection;
    /// the caller shows that inline rather than as an error alert.
    @MainActor
    func loadComments(taskId: Int64) async -> [TaskComment]? {
        guard !isEffectivelyOffline else { return nil }
        do {
            let comments = try await commentService.fetchComments(taskId: taskId)
            setCommentCount(Int64(comments.count), for: taskId)
            return comments
        } catch {
            #if DEBUG
            print("[mDone] loadComments failed: \(error)")
            #endif
            return nil
        }
    }

    /// Posts `text`, written in the same light markup as a description, as a
    /// comment. Returns the stored comment, or `nil` after reporting why not.
    @MainActor
    func addComment(taskId: Int64, text: String) async -> TaskComment? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if isEffectivelyOffline {
            rejectOffline("Commenting")
            return nil
        }
        do {
            let comment = try await commentService.createComment(
                taskId: taskId,
                html: DescriptionMarkup.html(fromEditableText: trimmed)
            )
            setCommentCount(commentCount(for: taskId) + 1, for: taskId)
            #if os(iOS)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            #endif
            return comment
        } catch {
            handleError(error)
            return nil
        }
    }

    /// Replaces a comment's text. `text` is the edit form's markup, or raw
    /// HTML when `isHTML` (a comment the light markup cannot represent).
    @MainActor
    func editComment(taskId: Int64, commentId: Int64, text: String, isHTML: Bool = false) async -> TaskComment? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if isEffectivelyOffline {
            rejectOffline("Editing a comment")
            return nil
        }
        do {
            return try await commentService.updateComment(
                taskId: taskId,
                commentId: commentId,
                html: isHTML ? trimmed : DescriptionMarkup.html(fromEditableText: trimmed)
            )
        } catch {
            handleError(error)
            return nil
        }
    }

    /// Deletes a comment. Returns `true` when the server removed it.
    @MainActor
    func deleteComment(taskId: Int64, commentId: Int64) async -> Bool {
        if isEffectivelyOffline {
            rejectOffline("Deleting a comment")
            return false
        }
        do {
            try await commentService.deleteComment(taskId: taskId, commentId: commentId)
            setCommentCount(max(commentCount(for: taskId) - 1, 0), for: taskId)
            return true
        } catch {
            handleError(error)
            return false
        }
    }

    @MainActor
    private func setCommentCount(_ count: Int64, for taskId: Int64) {
        guard commentCounts[taskId] != count else { return }
        commentCounts[taskId] = count
    }

    // MARK: - Server version (#290, #291)

    /// Reads the signed-in server's Vikunja version, once per launch, and
    /// raises the update alert when it is older than the v2 API. Sign-in
    /// refuses such a server outright; this is for someone who was already
    /// signed in when mDone moved to v2, whose every request now fails and who
    /// needs to be told why.
    ///
    /// Fails quietly. `/info` is public, but a proxy in front of the server can
    /// still refuse it, and not knowing the version is not worth an error.
    @MainActor
    func loadServerVersionIfNeeded() async {
        guard isAuthenticated, serverVersion == nil, !isOffline,
              let serverURL = authService.getServerURL().flatMap(URL.init(string:)),
              let info = try? await serverInfoService.fetch(from: serverURL)
        else { return }
        serverVersion = info.version.flatMap(VikunjaVersion.init)
        if serverNeedsUpdate {
            showServerUpdateNotice = true
        }
    }

    /// Dismisses the update alert until the next launch. Settings keeps saying
    /// it for as long as it is true.
    @MainActor
    func acknowledgeServerUpdateNotice() {
        showServerUpdateNotice = false
    }

    /// Called when the Team features setting changes. Turning it off clears
    /// the assignee filter so nothing hidden keeps narrowing the lists.
    @MainActor
    func teamFeaturesDidChange(enabled: Bool) async {
        if enabled {
            await loadCurrentUserIfNeeded()
        } else {
            advancedFilter.assigneeId = nil
        }
    }

    /// The people a task in `projectId` can be assigned to, from the server,
    /// falling back to what this session last read when that fails.
    @MainActor
    func loadAssignableUsers(projectId: Int64) async -> [User] {
        do {
            let users = try await userService.fetchProjectUsers(projectId: projectId)
                .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
            assignableUsers[projectId] = users
            return users
        } catch {
            if assignableUsers[projectId] == nil {
                handleError(error)
            }
            return assignableUsers[projectId] ?? []
        }
    }

    /// Replaces who `task` is assigned to. Applied at once, like labels, so
    /// there is nothing to save. Offline, the change is queued as an edit and
    /// replayed through the task update, which carries assignees too.
    @MainActor
    @discardableResult
    func setAssignees(_ assignees: [User], on task: VTask) async -> Bool {
        guard await acquireTaskUpdateSlot(id: task.id) else { return false }
        defer { releaseTaskUpdateSlot(id: task.id) }

        let current = taskSnapshot(id: task.id) ?? task
        if queueOfflineEdit(TaskUpdateRequest(assignees: assignees), for: current) != nil {
            return true
        }
        do {
            try await taskService.setAssignees(taskId: task.id, userIds: assignees.map(\.id))
            setAssigneesLocally(taskId: task.id, assignees: assignees)
            return true
        } catch {
            handleError(error)
            return false
        }
    }

    @MainActor
    private func setAssigneesLocally(taskId: Int64, assignees: [User]) {
        guard let index = tasks.firstIndex(where: { $0.id == taskId }) else { return }
        tasks[index].assignees = assignees
        syncEmbeddedRelations(with: tasks[index])
        syncService?.updateCachedTask(tasks[index])
    }

    // MARK: - Siri and Shortcuts

    /// Where a task goes when the caller names no project: the one picked in
    /// Settings, else the "Inbox" project, else the first. The quick-add bar
    /// on the Inbox and the Mac new-task sheet use it too (#210).
    var defaultProject: Project? {
        DefaultProjectPreference.resolve(in: projects)
    }

    /// Creates a task on behalf of Siri or Shortcuts, where there is no UI to
    /// fall back on. Unlike `createTask` this works from a cold background
    /// launch: it signs in from the Keychain and reads projects from the cache
    /// when nothing has loaded yet. When offline it queues the create rather
    /// than refusing it. The UI refuses because a queued task has no id for a
    /// later edit to address (issue #146); a driver talking to Siri cannot
    /// edit anything anyway, and losing the thought is the worse outcome.
    /// - Parameters:
    ///   - dueDate: a date the caller named explicitly. Smart parsing never
    ///     overrides it.
    ///   - fallbackDueDate: the "Siri adds tasks due" default, used only when
    ///     neither the caller nor the parsed text gives a date.
    @MainActor
    func createTaskFromIntent(
        title: String,
        projectId: Int64?,
        dueDate: Date?,
        fallbackDueDate: Date? = nil,
        smartParsingEnabled: Bool = SmartParsingPreference.isEnabled()
    ) async throws -> IntentTaskOutcome {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { throw IntentTaskError.emptyTitle }

        if !isAuthenticated {
            await checkAuth()
        }
        guard isAuthenticated else { throw IntentTaskError.notSignedIn }

        if projects.isEmpty {
            hydrateFromCache()
        }
        if projects.isEmpty, !isOffline {
            projects = await (try? projectService.fetchProjects()) ?? []
        }

        // Smart parsing fills only what the caller left out (#215). There is
        // no chip row here, so the spoken confirmation is the safety net.
        // `*label` needs the label list, which a cold background launch has
        // not loaded: the cache first, the server only if it is still empty.
        // Only when the text actually names a label, so the common Siri add
        // does not wait on a request it has no use for.
        if smartParsingEnabled, labels.isEmpty, trimmedTitle.contains("*") {
            if let cached = try? syncService?.loadCachedLabels(), !cached.isEmpty {
                labels = cached
            } else if !isOffline {
                labels = await (try? labelService.fetchLabels()) ?? []
            }
        }
        let parse = smartParsingEnabled
            ? SmartTaskParser(projects: projects, labels: labels).parse(trimmedTitle)
            : nil
        let taskTitle = parse?.title ?? trimmedTitle
        let resolvedDueDate = dueDate ?? parse?.dueDate ?? fallbackDueDate
        let resolvedProjectId = projectId ?? parse?.projectId

        let project: Project? = if let resolvedProjectId {
            projects.first(where: { $0.id == resolvedProjectId }) ?? Project(
                id: resolvedProjectId,
                title: String(localized: "your project")
            )
        } else {
            defaultProject
        }
        guard let project else { throw IntentTaskError.noProject }

        let request = TaskCreateRequest(
            title: taskTitle,
            dueDate: resolvedDueDate,
            priority: parse?.priority.map(Int64.init)
        )
        if isOffline {
            // A queued create has no id yet, so parsed labels cannot be
            // attached; the rest of the parse still applies.
            return try queueIntentCreate(request, in: project)
        }

        do {
            let newTask = try await taskService.createTask(projectId: project.id, request: request)
            tasks.append(newTask)
            syncService?.updateCachedTask(newTask)
            // Same as `createTask`: the task exists by now, so a failed
            // association is surfaced rather than rolled back or thrown.
            for labelId in parse?.labelIds ?? [] {
                guard let label = labels.first(where: { $0.id == labelId }) else { continue }
                do {
                    try await labelService.addLabel(taskId: newTask.id, labelId: labelId)
                    setLabelLocally(taskId: newTask.id, label: label, present: true)
                } catch {
                    handleError(error)
                }
            }
            await refetchProjectOrder(of: newTask)
            WidgetCenter.shared.reloadAllTimelines()
            return .created(taskTitle: taskTitle, projectTitle: project.title, dueDate: resolvedDueDate)
        } catch let error as NetworkError where error.isConnectivityFailure {
            // The monitor said we were online but the server was not there:
            // a tunnel, a car park, a dead mobile link. Same answer as offline.
            return try queueIntentCreate(request, in: project)
        } catch {
            let friendly = NetworkError.friendly(from: error)
            throw IntentTaskError.failed(friendly.errorDescription ?? error.localizedDescription)
        }
    }

    @MainActor
    private func queueIntentCreate(_ request: TaskCreateRequest, in project: Project) throws -> IntentTaskOutcome {
        guard let syncService else {
            throw IntentTaskError.failed(NetworkError.networkUnavailable.errorDescription ?? "No connection.")
        }
        syncService.queueOperation(endpoint: .createTask(projectId: project.id), body: request)
        refreshPendingState()
        return .queued(taskTitle: request.title, projectTitle: project.title, dueDate: request.dueDate)
    }

    @MainActor
    func postponeTask(_ task: VTask, byHours hours: Int) async {
        guard await acquireTaskUpdateSlot(id: task.id) else { return }
        defer { releaseTaskUpdateSlot(id: task.id) }

        let current = taskSnapshot(id: task.id) ?? task
        let baseDate = current.effectiveDueDate ?? Date()
        let newDate = Calendar.current.date(byAdding: .hour, value: hours, to: baseDate) ?? baseDate
        let intent = TaskUpdateRequest(dueDate: newDate)

        if queueOfflineEdit(intent, for: current) != nil {
            return
        }

        let request = intent

        let originalDueDate: Date?
        if let index = tasks.firstIndex(where: { $0.id == task.id }) {
            originalDueDate = tasks[index].dueDate
            tasks[index].dueDate = newDate
        } else {
            originalDueDate = nil
        }

        do {
            let response = try await taskService.updateTask(id: task.id, request: request)
            let updated = Self.preservingSchedule(
                existing: taskSnapshot(id: response.id) ?? current,
                response: response,
                request: request
            )
            if let index = tasks.firstIndex(where: { $0.id == updated.id }) {
                tasks[index] = updated
            }
            syncEmbeddedRelations(with: updated)
            syncService?.updateCachedTask(updated)
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            if let index = tasks.firstIndex(where: { $0.id == task.id }) {
                tasks[index].dueDate = originalDueDate
            }
            handleError(error)
        }
    }

    /// Reschedules a task to an absolute due date, ignoring its current date.
    /// Backs the quick-schedule long-press options (Today, Tomorrow, Next Week, …).
    @MainActor
    func rescheduleTask(_ task: VTask, to newDate: Date) async {
        guard await acquireTaskUpdateSlot(id: task.id) else { return }
        defer { releaseTaskUpdateSlot(id: task.id) }

        let current = taskSnapshot(id: task.id) ?? task
        // On a Sunday "Next Week" and "Tomorrow" both land on Monday, so the
        // task is often already due on the chosen day. Nothing to send then.
        let intent = TaskUpdateRequest(dueDate: newDate).onlyChanges(from: current)
        if intent.isEmpty {
            return
        }

        if queueOfflineEdit(intent, for: current) != nil {
            return
        }

        let request = intent
        let originalDueDate: Date?
        if let index = tasks.firstIndex(where: { $0.id == task.id }) {
            originalDueDate = tasks[index].dueDate
            tasks[index].dueDate = newDate
        } else {
            originalDueDate = nil
        }

        do {
            let response = try await taskService.updateTask(id: task.id, request: request)
            let updated = Self.preservingSchedule(
                existing: taskSnapshot(id: response.id) ?? current,
                response: response,
                request: request
            )
            if let index = tasks.firstIndex(where: { $0.id == updated.id }) {
                tasks[index] = updated
            }
            syncEmbeddedRelations(with: updated)
            syncService?.updateCachedTask(updated)
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            if let index = tasks.firstIndex(where: { $0.id == task.id }) {
                tasks[index].dueDate = originalDueDate
            }
            handleError(error)
        }
    }

    /// Returns `true` when the edit reached the server or was queued for
    /// replay while offline, `false` when nothing was saved: the request
    /// failed, or the calling task was cancelled. An update that finds the
    /// task busy waits for its turn rather than failing. Callers that showed
    /// the change before saving use `false` to put the old state back; every
    /// other caller can ignore the result.
    @MainActor
    @discardableResult
    func updateTask(id: Int64, request: TaskUpdateRequest) async -> Bool {
        guard await acquireTaskUpdateSlot(id: id) else { return false }
        defer { releaseTaskUpdateSlot(id: id) }

        let existing = taskSnapshot(id: id)
        // The editor fills in every field it shows. Send only the ones the
        // user changed, so a field edited elsewhere in the meantime is kept
        // (#292).
        let changes = existing.map { request.onlyChanges(from: $0) } ?? request
        if changes.isEmpty {
            return true
        }

        if let existing, queueOfflineEdit(changes, for: existing) != nil {
            return true
        }

        do {
            let response = try await taskService.updateTask(id: id, request: changes)
            // Preserve relations from the latest local snapshot when Vikunja
            // omits them; schedule intent remains authoritative via the request.
            let updated = Self.preservingSchedule(
                existing: taskSnapshot(id: id) ?? existing,
                response: response,
                request: changes
            )
            if let index = tasks.firstIndex(where: { $0.id == updated.id }) {
                tasks[index] = updated
            }
            syncEmbeddedRelations(with: updated)
            syncService?.updateCachedTask(updated)
            WidgetCenter.shared.reloadAllTimelines()
            if let existing, existing.projectId != updated.projectId {
                await refetchProjectOrder(of: updated)
            }
            return true
        } catch {
            handleError(error)
            return false
        }
    }

    /// A task that is new to a project, because it was just created there or
    /// moved in from another one, has a fresh position in that project's list
    /// view which the cached order knows nothing about: in Manual sort it
    /// would sit at the bottom until that screen was next opened, then jump.
    /// Vikunja puts new tasks at the top, so this looked like the order was
    /// reversed from the web app (issues #185, #232). Reading the view back
    /// puts the task where the server did. A project whose order was never
    /// cached is skipped: its screen reads the order when it opens. When a
    /// task moves, the old project needs nothing: its order is filtered by
    /// project id, so the task simply stops appearing there.
    @MainActor
    private func refetchProjectOrder(of task: VTask) async {
        guard projectTaskCache[task.projectId] != nil,
              let project = projects.first(where: { $0.id == task.projectId })
        else { return }
        await fetchProjectTasks(project: project)
    }

    // MARK: - Subtasks & Relations

    /// Links `childId` as a subtask of `parentId`, then refreshes both tasks
    /// so each side's `related_tasks` reflects the server's view. Returns
    /// `true` on success.
    @MainActor
    @discardableResult
    func addSubtaskRelation(parentId: Int64, childId: Int64) async -> Bool {
        if isEffectivelyOffline {
            rejectOffline("Linking subtasks")
            return false
        }
        do {
            try await taskService.createRelation(taskId: parentId, otherTaskId: childId, kind: .subtask)
            await refreshTasksAfterRelationChange(ids: [parentId, childId])
            #if os(iOS)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            #endif
            return true
        } catch {
            handleError(error)
            return false
        }
    }

    /// Creates a new task in the parent's project and links it as a subtask.
    /// Returns `true` when both steps succeed.
    @MainActor
    @discardableResult
    func createSubtask(title: String, parent: VTask) async -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let newTask = await createTask(title: trimmed, projectId: parent.projectId) else { return false }
        return await addSubtaskRelation(parentId: parent.id, childId: newTask.id)
    }

    /// Removes the `kind` relation between `taskId` and `otherTaskId` (the
    /// server drops the inverse too), then refreshes both tasks. Removing a
    /// `subtask` relation only unlinks the tasks; neither is deleted.
    @MainActor
    func removeRelation(taskId: Int64, otherTaskId: Int64, kind: RelationKind) async {
        if isEffectivelyOffline {
            rejectOffline("Changing task relations")
            return
        }
        do {
            try await taskService.deleteRelation(taskId: taskId, otherTaskId: otherTaskId, kind: kind)
            await refreshTasksAfterRelationChange(ids: [taskId, otherTaskId])
        } catch {
            handleError(error)
        }
    }

    /// Refetches the tasks touched by a relation change and merges them into
    /// the live list. Single-task GETs return authoritative `related_tasks`,
    /// unlike the relation endpoints (which return only the relation).
    @MainActor
    private func refreshTasksAfterRelationChange(ids: [Int64]) async {
        for id in ids {
            guard let fresh = try? await taskService.fetchTask(id: id) else { continue }
            if let index = tasks.firstIndex(where: { $0.id == fresh.id }) {
                tasks[index] = fresh
            } else {
                tasks.append(fresh)
            }
            syncEmbeddedRelations(with: fresh)
            syncService?.updateCachedTask(fresh)
        }
    }

    /// Mirrors an updated task into the embedded related-task snapshots other
    /// tasks hold (`relatedTasks` copies), so subtask counts and nested rows
    /// stay fresh without a refetch: checking a subtask off updates its
    /// parent's "2/5 done" badge immediately.
    @MainActor
    private func syncEmbeddedRelations(with updatedTask: VTask) {
        // Embedded snapshots never carry their own relations (the server
        // doesn't recurse), so strip them before mirroring.
        var snapshot = updatedTask
        snapshot.relatedTasks = nil
        for index in tasks.indices where tasks[index].id != updatedTask.id {
            guard let related = tasks[index].relatedTasks else { continue }
            var updatedMap = related
            var changed = false
            for (kind, list) in related where list.contains(where: { $0.id == updatedTask.id }) {
                updatedMap[kind] = list.map { $0.id == updatedTask.id ? snapshot : $0 }
                changed = true
            }
            if changed {
                tasks[index].relatedTasks = updatedMap
            }
        }
    }

    /// Strips a deleted task out of every other task's embedded relation
    /// snapshots so counts don't keep counting a task that no longer exists.
    @MainActor
    private func removeEmbeddedRelations(taskId: Int64) {
        for index in tasks.indices {
            guard let related = tasks[index].relatedTasks else { continue }
            var updatedMap = related
            var changed = false
            for (kind, list) in related where list.contains(where: { $0.id == taskId }) {
                let filtered = list.filter { $0.id != taskId }
                if filtered.isEmpty {
                    updatedMap.removeValue(forKey: kind)
                } else {
                    updatedMap[kind] = filtered
                }
                changed = true
            }
            if changed {
                tasks[index].relatedTasks = updatedMap.isEmpty ? nil : updatedMap
            }
        }
    }

    // MARK: - Current task mutations

    /// Resolves the "Current" label, creating it on the server if it doesn't
    /// exist yet. Persists the id so it survives a later rename.
    @MainActor
    private func ensureCurrentLabel() async throws -> VLabel {
        if let existing = currentLabel {
            return existing
        }
        let created = try await labelService.createLabel(
            LabelCreateRequest(title: Self.currentLabelTitle, hexColor: "1a8cff")
        )
        if !labels.contains(where: { $0.id == created.id }) {
            labels.append(created)
        }
        storedCurrentLabelId = created.id
        return created
    }

    /// Toggles the "Current" label on `task`, surfacing it in (or removing it
    /// from) the Current section at the top of the task list. Optimistic: the
    /// local copy updates immediately and reverts if the network call fails.
    @MainActor
    func toggleCurrent(_ task: VTask) async {
        let label: VLabel
        do {
            label = try await ensureCurrentLabel()
        } catch {
            handleError(error)
            return
        }
        await toggleLabel(label, on: task)
    }

    // MARK: - Label mutations

    /// Whether `task` carries `label`. Reads the live copy in `tasks` when
    /// there is one, so a stale snapshot held by an open sheet can't flip the
    /// label the wrong way.
    @MainActor
    func hasLabel(_ label: VLabel, on task: VTask) -> Bool {
        let live = tasks.first(where: { $0.id == task.id }) ?? task
        return live.labels?.contains { $0.id == label.id } ?? false
    }

    /// Adds `label` to `task` when it is missing and removes it when present,
    /// through the dedicated label endpoints: Vikunja ignores labels on the
    /// task-update call. Optimistic: the local copy updates immediately and
    /// reverts if the network call fails. Returns whether the change stuck
    /// (issue #4).
    @MainActor
    @discardableResult
    func toggleLabel(_ label: VLabel, on task: VTask) async -> Bool {
        // Label changes are not queued for replay (issue #146 covers task
        // edits only), so fail fast rather than retrying a connection that
        // isn't there and losing the change.
        if isEffectivelyOffline {
            rejectOffline("Changing labels")
            return false
        }

        let wasPresent = hasLabel(label, on: task)
        // `setLabelLocally` bumps `updated`; keep the original so a rejected
        // change does not leave the task looking freshly touched.
        let originalUpdated = tasks.first(where: { $0.id == task.id })?.updated
        setLabelLocally(taskId: task.id, label: label, present: !wasPresent)

        do {
            if wasPresent {
                try await labelService.removeLabel(taskId: task.id, labelId: label.id)
            } else {
                try await labelService.addLabel(taskId: task.id, labelId: label.id)
            }
            #if os(iOS)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            #endif
            WidgetCenter.shared.reloadAllTimelines()
            return true
        } catch {
            setLabelLocally(taskId: task.id, label: label, present: wasPresent)
            if let index = tasks.firstIndex(where: { $0.id == task.id }) {
                tasks[index].updated = originalUpdated
                syncService?.updateCachedTask(tasks[index])
            }
            handleError(error)
            return false
        }
    }

    /// Creates a label on the server and adds it to the loaded list. Returns
    /// nil for a blank title, or after surfacing the error when the call
    /// fails. The colour is sent without a leading `#`, the form Vikunja's
    /// own web client stores.
    @MainActor
    func createLabel(title: String, hexColor: String? = nil) async -> VLabel? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if isEffectivelyOffline {
            rejectOffline("Creating a label")
            return nil
        }
        let color = hexColor?.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        do {
            let created = try await labelService.createLabel(
                LabelCreateRequest(title: trimmed, hexColor: (color?.isEmpty ?? true) ? nil : color)
            )
            if !labels.contains(where: { $0.id == created.id }) {
                labels.append(created)
                try? syncService?.cacheLabels(labels)
            }
            return created
        } catch {
            handleError(error)
            return nil
        }
    }

    /// Adds or removes `label` from the locally cached copy of a task, and
    /// bumps its `updated` timestamp so the stall indicator resets. The
    /// `tasks` array is the source of truth.
    @MainActor
    private func setLabelLocally(taskId: Int64, label: VLabel, present: Bool) {
        guard let index = tasks.firstIndex(where: { $0.id == taskId }) else { return }
        var labelList = tasks[index].labels ?? []
        if present {
            if !labelList.contains(where: { $0.id == label.id }) {
                labelList.append(label)
            }
        } else {
            labelList.removeAll { $0.id == label.id }
        }
        tasks[index].labels = labelList
        tasks[index].updated = Date()
        syncService?.updateCachedTask(tasks[index])
    }

    /// Sets a task's completion progress (clamped to 0...1) and persists it.
    /// Optimistic, and intentionally does not overwrite the local task with the
    /// server response so an update that omits labels can't drop the Current
    /// marker.
    @MainActor
    func setProgress(_ task: VTask, percent: Double) async {
        guard await acquireTaskUpdateSlot(id: task.id) else { return }
        defer { releaseTaskUpdateSlot(id: task.id) }

        let current = taskSnapshot(id: task.id) ?? task
        let clamped = min(max(percent, 0), 1)
        let intent = TaskUpdateRequest(percentDone: clamped)

        if queueOfflineEdit(intent, for: current) != nil {
            return
        }

        let request = intent
        let original = current.percentDone
        if let index = tasks.firstIndex(where: { $0.id == task.id }) {
            tasks[index].percentDone = clamped
            tasks[index].updated = Date()
            syncService?.updateCachedTask(tasks[index])
        }
        do {
            _ = try await taskService.updateTask(id: task.id, request: request)
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            if let index = tasks.firstIndex(where: { $0.id == task.id }) {
                tasks[index].percentDone = original
            }
            handleError(error)
        }
    }

    /// Stars or unstars a task (#16). Favorites are per user on the server, so
    /// this changes nothing for anyone else the project is shared with. Queued
    /// like any other edit when offline.
    @MainActor
    func setFavorite(_ task: VTask, _ favorite: Bool) async {
        guard await acquireTaskUpdateSlot(id: task.id) else { return }
        defer { releaseTaskUpdateSlot(id: task.id) }

        let current = taskSnapshot(id: task.id) ?? task
        guard (current.isFavorite ?? false) != favorite else { return }
        let intent = TaskUpdateRequest(isFavorite: favorite)

        if queueOfflineEdit(intent, for: current) != nil {
            if favorite {
                showFavoritesList()
            }
            return
        }

        let original = current.isFavorite
        if let index = tasks.firstIndex(where: { $0.id == task.id }) {
            tasks[index].isFavorite = favorite
            syncService?.updateCachedTask(tasks[index])
        }
        do {
            _ = try await taskService.updateTask(id: task.id, request: intent)
            if favorite {
                showFavoritesList()
            }
            #if os(iOS)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            #endif
        } catch {
            if let index = tasks.firstIndex(where: { $0.id == task.id }) {
                tasks[index].isFavorite = original
                syncService?.updateCachedTask(tasks[index])
            }
            handleError(error)
        }
    }

    /// The open tasks the user has starred, across every project.
    var favoriteTasks: [VTask] {
        tasks.filter { $0.isFavorite == true && !$0.done }
    }

    /// Vikunja lists its Favorites pseudo-project only once something is
    /// starred, so the first star would not show it until the next refresh.
    /// Add the same entry the server will send rather than waiting for it.
    @MainActor
    private func showFavoritesList() {
        guard !projects.contains(where: { $0.id == Project.favoritesId }) else { return }
        projects.append(Project(id: Project.favoritesId, title: "Favorites", isFavorite: true))
    }

    /// Returns true once the delete succeeds or is queued for offline sync.
    @MainActor
    @discardableResult
    func deleteTask(_ task: VTask) async -> Bool {
        let taskId = task.id

        // Deleting offline is safe to queue: the id is stable, and a queued
        // delete supersedes any edits of the same task still waiting.
        if isEffectivelyOffline, let syncService {
            tasks.removeAll { $0.id == taskId }
            removeEmbeddedRelations(taskId: taskId)
            syncService.deleteCachedTask(id: taskId)
            syncService.queueTaskDelete(taskId: taskId)
            refreshPendingState()
            onTaskDeleted?(taskId)
            #if os(iOS)
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            #endif
            WidgetCenter.shared.reloadAllTimelines()
            return true
        }

        do {
            try await taskService.deleteTask(id: taskId)
            tasks.removeAll { $0.id == taskId }
            removeEmbeddedRelations(taskId: taskId)
            syncService?.deleteCachedTask(id: taskId)
            onTaskDeleted?(taskId)
            #if os(iOS)
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            #endif
            WidgetCenter.shared.reloadAllTimelines()
            return true
        } catch {
            handleError(error)
            return false
        }
    }

    /// Copies a task into its own project (#22) and returns the copy. Both
    /// tasks are read back: the copy for its labels, which the duplicate
    /// answer leaves out, and the original for its new `copiedto` relation. Needs a connection: a copy has no id until the server makes
    /// it, so there is nothing to queue.
    @MainActor
    @discardableResult
    func duplicateTask(_ task: VTask) async -> VTask? {
        if isEffectivelyOffline {
            rejectOffline("Duplicating a task")
            return nil
        }
        do {
            let copy = try await taskService.duplicateTask(id: task.id)
            await refreshTasksAfterRelationChange(ids: [copy.id, task.id])
            await refetchProjectOrder(of: copy)
            #if os(iOS)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            #endif
            WidgetCenter.shared.reloadAllTimelines()
            return tasks.first(where: { $0.id == copy.id }) ?? copy
        } catch {
            handleError(error)
            return nil
        }
    }

    func tasksForProject(_ projectId: Int64) -> [VTask] {
        // Vikunja's Favorites pseudo-project has no views in the v2 API, so
        // there is nothing to fetch for it. Every task is already in `tasks`
        // with its own `is_favorite`, which is the same list (#16).
        if projectId == Project.favoritesId {
            return favoriteTasks
        }

        // Saved filters appear as virtual projects with negative IDs; their tasks keep
        // their real (positive) home project's ID, so a `projectId ==` filter always
        // comes back empty. The cache from the view fetch is the only membership source
        // of truth for those (#209). Drop any cached id no longer in `tasks` (e.g. a
        // delete, which updates `tasks` but not this cache) instead of showing stale data.
        if projectId < 0 {
            guard let cached = projectTaskCache[projectId] else { return [] }
            let latest = Self.uniquedById(cached.compactMap { cachedTask in
                tasks.first(where: { $0.id == cachedTask.id })
            })
            return latest.filter { !$0.done }
        }

        // Always read latest task data from the tasks array (source of truth).
        // Use the cache only for position ordering.
        let projectTasks = tasks.filter { $0.projectId == projectId && !$0.done }
        if let cached = projectTaskCache[projectId] {
            // Keep the earliest index when an id appears twice; Vikunja can return
            // duplicate task rows from the view endpoint if task_positions has
            // duplicate (task_id, project_view_id) rows.
            let orderMap = Dictionary(
                cached.enumerated().map { ($1.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            return projectTasks.sorted { a, b in
                (orderMap[a.id] ?? Int.max) < (orderMap[b.id] ?? Int.max)
            }
        }
        return projectTasks
    }

    /// Fetches tasks for a specific project via the view endpoint, which returns correct positions.
    @MainActor
    func fetchProjectTasks(project: Project) async {
        guard let viewTasks = await loadProjectTasks(project: project) else { return }
        applyProjectTasks(viewTasks, projectId: project.id)
    }

    /// Reads the project's list view. `nil` when the project has no list view
    /// or the request failed; the caller keeps whatever it was showing.
    @MainActor
    private func loadProjectTasks(project: Project) async -> [VTask]? {
        guard let viewId = project.listViewId else { return nil }
        do {
            let viewTasks: [VTask] = try await taskService.fetchProjectTasks(
                projectId: project.id, viewId: viewId
            )
            // Dedupe by id: Vikunja's view-tasks endpoint can return the same task
            // more than once when task_positions has duplicate rows for the view.
            return Self.uniquedById(viewTasks)
        } catch {
            #if DEBUG
            print("[mDone] fetchProjectTasks error: \(error)")
            #endif
            return nil
        }
    }

    /// Stores a view's tasks as the project's order (they carry per-view
    /// positions) and folds them into the global task list.
    @MainActor
    private func applyProjectTasks(_ viewTasks: [VTask], projectId: Int64) {
        projectTaskCache[projectId] = viewTasks
        tasks = Self.merging(viewTasks, into: tasks)
        recordCommentCounts(from: viewTasks)
    }

    /// `tasks` with each view task replacing its row, or appended when new.
    static func merging(_ viewTasks: [VTask], into tasks: [VTask]) -> [VTask] {
        var result = tasks
        let indexById = Dictionary(
            result.enumerated().map { ($1.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for viewTask in viewTasks {
            if let index = indexById[viewTask.id] {
                result[index] = viewTask
            } else {
                result.append(viewTask)
            }
        }
        return result
    }

    // MARK: - Live List Refresh

    /// Whether a quiet read may run now. Anything that could be overwritten
    /// by, or race, a fresh server snapshot holds it off: a full refresh in
    /// flight, a save in flight, or offline edits still waiting to go out.
    @MainActor
    private var canRefreshQuietly: Bool {
        isAuthenticated && !isOffline && !isLoading
            && pendingOperationsCount == 0 && activeTaskUpdates.isEmpty
    }

    /// Re-reads the tasks behind the visible list, so changes made by another
    /// client or by server-side automation show up while it stays on screen
    /// (issue #241). `project` is `nil` for the Inbox. A project's list view
    /// is read too: a saved filter's membership is not its tasks' project id,
    /// so only the view says which tasks belong to it, and an empty view is a
    /// real answer.
    ///
    /// Each tick first reads a one-task change check (`TaskChangeMarker`,
    /// about 1 KB). The full list, roughly 0.7 KB a task over several pages,
    /// is downloaded only when that check has moved, when `force` asks for
    /// it, when this project's membership has never been read, or when the
    /// last full read is older than `fullListReadInterval`.
    ///
    /// Unlike `refreshAll` this is silent: no loading state, no error banner,
    /// and nothing changes when the server has nothing new. A failed read
    /// leaves the list as it was for the next tick to try again. The outcome
    /// tells the caller's schedule whether to speed up or back off.
    @MainActor
    @discardableResult
    func refreshVisibleList(
        project: Project?,
        force: Bool = false,
        isEnabled: () -> Bool = { true }
    ) async -> LiveRefreshOutcome {
        let viewId = project?.listViewId
        let knownMarker = liveChangeMarker
        let membersUnknown = project.map { viewId != nil && projectTaskCache[$0.id] == nil } ?? false
        let fullReadDue = force || knownMarker == nil || membersUnknown
            || now().timeIntervalSince(lastFullListRead) >= Self.fullListReadInterval
        return await liveListRefresh.refresh(
            isEnabled: { isEnabled() && canRefreshQuietly },
            revision: { listRevision },
            fetch: { () async throws -> QuietRefreshSnapshot? in
                let marker = try await taskService.fetchChangeMarker()
                guard fullReadDue || marker != knownMarker else { return nil }
                async let all = taskService.fetchAllTasks(perPage: 200)
                var members: [VTask]?
                if let project, let viewId {
                    members = try await taskService.fetchProjectTasks(projectId: project.id, viewId: viewId)
                }
                return try await QuietRefreshSnapshot(marker: marker, all: all, members: members)
            },
            apply: { snapshot in
                // The marker is stored only once the list it describes is
                // applied, so a dropped read is retried on the next tick.
                liveChangeMarker = snapshot.marker
                lastFullListRead = now()
                let listsChanged = applyQuietRefresh(
                    all: snapshot.all,
                    members: snapshot.members,
                    projectId: project?.id
                )
                // Activity on the server, even our own edits coming back,
                // keeps the pace up for a while.
                let serverMoved = knownMarker != nil && snapshot.marker != knownMarker
                return listsChanged || serverMoved
            }
        )
    }

    private struct QuietRefreshSnapshot {
        let marker: TaskChangeMarker
        let all: [VTask]
        let members: [VTask]?
    }

    /// Returns whether the lists changed.
    @MainActor
    private func applyQuietRefresh(all: [VTask], members: [VTask]?, projectId: Int64?) -> Bool {
        if isShowingCachedData {
            isShowingCachedData = false
        }
        let members = members.map(Self.uniquedById)
        var latest = Self.uniquedById(all)
        if let members {
            latest = Self.merging(members, into: latest)
        }
        let membersChanged = projectId.map { id in members != nil && members != projectTaskCache[id] } ?? false
        // Most ticks find nothing new. Leave the lists alone then, so SwiftUI
        // does not re-render and the cache and widgets are not rewritten.
        guard latest != tasks || membersChanged else { return false }

        tasks = latest
        recordCommentCounts(from: latest)
        if let projectId, let members {
            projectTaskCache[projectId] = members
        }
        persistToCache()
        pushWidgetData()
        WidgetCenter.shared.reloadAllTimelines()
        if UserDefaults.standard.bool(forKey: "notificationsEnabled") {
            let snapshot = tasks
            Task { await notificationService.scheduleReminders(for: snapshot) }
        }
        return true
    }

    /// Returns the input with duplicate `id`s removed, preserving the first occurrence.
    static func uniquedById(_ tasks: [VTask]) -> [VTask] {
        var seen = Set<Int64>()
        return tasks.filter { seen.insert($0.id).inserted }
    }

    // MARK: - Kanban Buckets

    /// Fetches the kanban buckets (columns) for a project's board view. Returns an
    /// empty array if the project has no kanban view or the request fails — the
    /// board UI treats that as "no columns to show".
    @MainActor
    func fetchBuckets(project: Project) async -> [Bucket] {
        guard let viewId = project.kanbanViewId else { return [] }
        do {
            let buckets = try await projectService.fetchBuckets(projectId: project.id, viewId: viewId)
            // Merge any embedded tasks into the global task list so edits made on
            // the board (e.g. completing a task) stay consistent with list views.
            // This is the board's own read, so it must not tell boards to reload.
            mergingBoardRead = true
            defer { mergingBoardRead = false }
            for task in buckets.flatMap({ $0.tasks ?? [] }) {
                if let index = tasks.firstIndex(where: { $0.id == task.id }) {
                    tasks[index] = task
                } else {
                    tasks.append(task)
                }
            }
            return buckets.sorted { ($0.position ?? 0) < ($1.position ?? 0) }
        } catch {
            #if DEBUG
            print("[mDone] fetchBuckets error: \(error)")
            #endif
            return []
        }
    }

    /// Moves a task into another kanban bucket. Updates the task's `bucketId`
    /// locally on success. Returns `true` when the move succeeded.
    @MainActor
    @discardableResult
    func moveTask(_ task: VTask, toBucket bucketId: Int64, in project: Project) async -> Bool {
        guard let viewId = project.kanbanViewId else { return false }
        guard task.bucketId != bucketId else { return true }
        do {
            try await taskService.moveTaskToBucket(
                taskId: task.id, projectId: project.id, viewId: viewId, bucketId: bucketId
            )
            if let index = tasks.firstIndex(where: { $0.id == task.id }) {
                tasks[index].bucketId = bucketId
            } else {
                // The board can be shown before the list has fetched this task,
                // so insert it to keep list views consistent with the board.
                var moved = task
                moved.bucketId = bucketId
                tasks.append(moved)
            }
            return true
        } catch {
            handleError(error)
            return false
        }
    }

    // MARK: - Project Mutations

    /// Creates a project and returns it on success (or `nil` on failure).
    /// Empty description/colour are sent as `nil` so Vikunja stores them empty.
    @MainActor
    @discardableResult
    func createProject(
        title: String,
        description: String? = nil,
        hexColor: String? = nil,
        isFavorite: Bool = false,
        parentProjectId: Int64? = nil
    ) async -> Project? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Project mutations aren't queued yet (issue #146 covers task edits only),
        // so fail fast instead of retrying a connection that isn't there.
        if isEffectivelyOffline {
            rejectOffline("Creating a project")
            return nil
        }
        let request = ProjectCreateRequest(
            title: trimmed,
            description: description.flatMap { $0.isEmpty ? nil : $0 },
            hexColor: hexColor.flatMap { $0.isEmpty ? nil : $0 },
            isFavorite: isFavorite,
            parentProjectId: parentProjectId
        )
        do {
            let newProject = try await projectService.createProject(request)
            projects.append(newProject)
            syncService?.updateCachedProject(newProject)
            #if os(iOS)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            #endif
            WidgetCenter.shared.reloadAllTimelines()
            return newProject
        } catch {
            handleError(error)
            return nil
        }
    }

    /// Applies edits from the edit sheet. Sends the project's full field set so no
    /// column is accidentally cleared server-side.
    @MainActor
    func updateProject(
        _ project: Project,
        title: String,
        description: String,
        hexColor: String,
        isFavorite: Bool,
        parentProjectId: Int64?
    ) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let request = ProjectUpdateRequest(
            from: project,
            title: trimmed,
            description: description,
            hexColor: hexColor,
            isFavorite: isFavorite,
            parentProjectId: parentProjectId ?? 0
        )
        await performProjectUpdate(id: project.id, request: request)
    }

    /// Moves a project under a new parent (or to the top level when `parentId`
    /// is `nil`), preserving all its other fields. The caller is responsible for
    /// not creating a cycle (moving a project under itself or a descendant);
    /// the UI filters those targets out, and Vikunja rejects them regardless.
    @MainActor
    func moveProject(_ project: Project, toParentId parentId: Int64?) async {
        guard project.id > 0 else { return } // ignore pseudo-projects (e.g. Favorites, id -1)
        guard parentId != project.id else { return }
        let request = ProjectUpdateRequest(from: project, parentProjectId: parentId ?? 0)
        await performProjectUpdate(id: project.id, request: request)
    }

    /// Archives a project (reversible). It leaves the active list and joins `archivedProjects`.
    @MainActor
    func archiveProject(_ project: Project) async {
        guard project.id > 0 else { return }
        await performProjectUpdate(id: project.id, request: ProjectUpdateRequest(from: project, isArchived: true))
    }

    /// Unarchives a project, returning it to the active list.
    @MainActor
    func unarchiveProject(_ project: Project) async {
        guard project.id > 0 else { return }
        await performProjectUpdate(id: project.id, request: ProjectUpdateRequest(from: project, isArchived: false))
    }

    /// Permanently deletes a project. Vikunja cascades this server-side to every task
    /// and descendant project — it cannot be undone. Cleans up all local state that
    /// referenced the project so no ghost rows or stale selection remain.
    @MainActor
    func deleteProject(_ project: Project) async {
        guard project.id > 0 else { return } // never delete pseudo-projects (e.g. Favorites, id -1)
        let projectId = project.id
        do {
            try await projectService.deleteProject(id: projectId)
            // Vikunja cascades the delete to descendant sub-projects and all their
            // tasks; mirror that locally so no orphaned rows linger until the next
            // full refresh.
            let removedIds = descendantProjectIds(of: projectId)
            projects.removeAll { removedIds.contains($0.id) }
            archivedProjects.removeAll { removedIds.contains($0.id) }
            tasks.removeAll { removedIds.contains($0.projectId) }
            for id in removedIds {
                projectTaskCache[id] = nil
                syncService?.deleteCachedProject(id: id)
            }
            if let selectedId = selectedProject?.id, removedIds.contains(selectedId) {
                selectedProject = nil
            }
            #if os(iOS)
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            #endif
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            handleError(error)
        }
    }

    /// Returns `root` plus the IDs of every known descendant project (transitive
    /// closure over `parentProjectId`), matching Vikunja's recursive delete cascade.
    private func descendantProjectIds(of root: Int64) -> Set<Int64> {
        var ids: Set<Int64> = [root]
        let all = projects + archivedProjects
        var changed = true
        while changed {
            changed = false
            for project in all
                where project.parentProjectId.map({ ids.contains($0) }) == true && !ids.contains(project.id)
            {
                ids.insert(project.id)
                changed = true
            }
        }
        return ids
    }

    /// Loads archived projects for the Archived view. Vikunja's include-archived fetch
    /// returns active **and** archived projects, so we keep only the archived ones.
    @MainActor
    func fetchArchivedProjects() async {
        do {
            let all = try await projectService.fetchProjects(includeArchived: true)
            archivedProjects = all.filter { $0.isArchived == true }
        } catch {
            handleError(error)
        }
    }

    @MainActor
    private func performProjectUpdate(id: Int64, request: ProjectUpdateRequest) async {
        do {
            var updated = try await projectService.updateProject(id: id, request: request)
            // Trust our intended archived state for list placement, in case the
            // server response omits `is_archived`.
            updated.isArchived = request.isArchived
            // Likewise trust the intended parent so a moved project nests in the
            // right place immediately, even if the response omits parent_project_id.
            updated.parentProjectId = request.parentProjectId == 0 ? nil : request.parentProjectId
            applyUpdatedProject(updated)
            syncService?.updateCachedProject(updated)
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            handleError(error)
        }
    }

    /// Routes an updated project into `projects` or `archivedProjects` based on its
    /// archived state, removing it from the other list. Edits to an active project keep
    /// their position (in-place replace); unarchived projects append until next refresh.
    @MainActor
    private func applyUpdatedProject(_ project: Project) {
        if project.isArchived ?? false {
            projects.removeAll { $0.id == project.id }
            if let idx = archivedProjects.firstIndex(where: { $0.id == project.id }) {
                archivedProjects[idx] = project
            } else {
                archivedProjects.append(project)
            }
            if selectedProject?.id == project.id {
                selectedProject = nil
            }
        } else {
            archivedProjects.removeAll { $0.id == project.id }
            if let idx = projects.firstIndex(where: { $0.id == project.id }) {
                projects[idx] = project
            } else {
                projects.append(project)
            }
            if selectedProject?.id == project.id {
                selectedProject = project
            }
        }
    }

    // MARK: - Calendar Events

    @MainActor
    func requestCalendarAccess() async {
        calendarAccessGranted = await calendarService.requestAccess()
        if calendarAccessGranted {
            await refreshCalendarEvents()
        }
    }

    @MainActor
    func refreshCalendarEvents() async {
        guard calendarAccessGranted else { return }
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: Date())
        guard let end = calendar.date(byAdding: .day, value: 7, to: start) else { return }
        calendarEvents = await calendarService.fetchEvents(from: start, to: end)
    }

    func calendarEventsForDate(_ date: Date) async -> [CalendarEvent] {
        guard calendarAccessGranted else { return [] }
        return await calendarService.eventsForDate(date)
    }

    func calendarEventsForMonth(_ date: Date) async -> [Date: [CalendarEvent]] {
        guard calendarAccessGranted else { return [:] }
        return await calendarService.eventsForMonth(date)
    }

    /// Event calendars available for the "Show in mDone" selection screen.
    func availableCalendars() async -> [CalendarInfo] {
        guard calendarAccessGranted else { return [] }
        return await calendarService.availableCalendars()
    }

    /// Call after the user changes which calendars are visible. Bumps the
    /// token so calendar views re-query, and refreshes the Today window.
    @MainActor
    func calendarSelectionDidChange() async {
        calendarFilterToken = UUID()
        await refreshCalendarEvents()
    }

    var todayCalendarEvents: [CalendarEvent] {
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: Date())
        guard let todayEnd = calendar.date(byAdding: .day, value: 1, to: todayStart) else { return [] }
        return calendarEvents.filter { $0.startDate >= todayStart && $0.startDate < todayEnd }
    }

    /// Every appearance of a task on `date`: the tasks whose own dates put them
    /// there, followed by repeating tasks projected to come back that day.
    func occurrences(on date: Date) -> [TaskOccurrence] {
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: date)
        guard let nextDay = calendar.date(byAdding: .day, value: 1, to: day) else { return [] }

        var real: [TaskOccurrence] = []
        var projected: [TaskOccurrence] = []

        for task in tasks {
            if task.occurs(on: date, calendar: calendar) {
                real.append(TaskOccurrence(task: task, day: day, projectedDueDate: nil))
                continue
            }
            if let projection = Self.projectedOccurrences(
                for: task,
                from: day,
                before: nextDay,
                calendar: calendar
            ).first {
                projected.append(
                    TaskOccurrence(task: task, day: day, projectedDueDate: projection.date)
                )
            }
        }

        // Real work first: the day list is a list of things to do, and a
        // projection is only a note that the task will be back.
        return real + projected
    }

    /// The days inside `[rangeStart, rangeEnd)` on which `task` is projected to
    /// come back, each paired with the projected due date to display.
    ///
    /// Empty for a task that is done, has no due date, does not repeat, or
    /// repeats from its completion time, whose next date cannot be known until
    /// the user actually completes it.
    private static func projectedOccurrences(
        for task: VTask,
        from rangeStart: Date,
        before rangeEnd: Date,
        calendar: Calendar
    ) -> [(day: Date, date: Date)] {
        guard !task.done,
              let recurrence = task.recurrence,
              let dueDate = task.effectiveDueDate
        else { return [] }

        return recurrence
            .occurrences(dueDate: dueDate, in: rangeStart ..< rangeEnd, calendar: calendar)
            .map { (day: calendar.startOfDay(for: $0), date: $0) }
    }

    // MARK: - Notifications

    @MainActor
    func fetchNotifications() async {
        do {
            let result: [VNotification] = try await APIClient.shared.fetchList(Endpoint.notifications())
            notifications = result
        } catch {
            #if DEBUG
            print("[mDone] fetchNotifications error: \(error)")
            #endif
        }
    }

    @MainActor
    func markNotificationRead(_ id: Int64) async {
        do {
            // Vikunja reads the `read` flag off the body and writes read_at from it.
            // An empty body decodes as read = false, which clears read_at instead.
            let _: VNotification = try await APIClient.shared.send(
                Endpoint.markNotificationRead(id: id),
                body: MarkNotificationReadRequest(read: true)
            )
            if let index = notifications.firstIndex(where: { $0.id == id }) {
                notifications[index].read = true
                notifications[index].readAt = Date()
            }
        } catch {
            #if DEBUG
            print("[mDone] markNotificationRead error: \(error)")
            #endif
        }
    }

    @MainActor
    func markAllNotificationsRead() async {
        do {
            try await APIClient.shared.sendExpectingEmpty(
                Endpoint.markAllNotificationsRead,
                body: MarkNotificationReadRequest(read: true)
            )
            for index in notifications.indices {
                notifications[index].read = true
                notifications[index].readAt = Date()
            }
        } catch {
            #if DEBUG
            print("[mDone] markAllNotificationsRead error: \(error)")
            #endif
        }
    }

    // MARK: - Task Reordering

    func listViewId(for task: VTask) -> Int64 {
        let project = projects.first { $0.id == task.projectId }
        return project?.listViewId ?? 0
    }

    /// Moves `task` to `position` in its project's list view.
    ///
    /// `newOrder` is the list as the user just dropped it. It is shown at once
    /// so the row stays where it landed, then the view is refetched so the
    /// server's positions win: Vikunja repairs colliding or too-small
    /// positions and answers with a different number than it was sent. A
    /// failed request puts the old order back. Returns `true` on success.
    ///
    /// Not queued for offline replay: a stale position replayed against a
    /// list that has since moved on would land the task somewhere random, so
    /// this asks for a connection instead.
    @MainActor
    @discardableResult
    func moveTask(_ task: VTask, toPosition position: Double, newOrder: [VTask]? = nil) async -> Bool {
        let viewId = listViewId(for: task)
        guard viewId > 0 else { return false }
        if isEffectivelyOffline {
            rejectOffline("Reordering tasks")
            return false
        }

        reorderGeneration += 1
        let generation = reorderGeneration
        let previousOrder = projectTaskCache[task.projectId]
        if let newOrder {
            projectTaskCache[task.projectId] = newOrder
        }

        do {
            try await taskService.updatePosition(taskId: task.id, position: position, viewId: viewId)
        } catch {
            if generation == reorderGeneration {
                projectTaskCache[task.projectId] = previousOrder
            }
            handleError(error)
            return false
        }

        if let index = tasks.firstIndex(where: { $0.id == task.id }) {
            tasks[index].position = position
        }
        guard let project = projects.first(where: { $0.id == task.projectId }) else { return true }
        if let refreshed = await loadProjectTasks(project: project), generation == reorderGeneration {
            applyProjectTasks(refreshed, projectId: project.id)
        }
        return true
    }

    /// Puts `task` at `position` on the project's board, moving it into
    /// `bucketId` first when it is in another column. The position row is per
    /// view, not per bucket, so a cross-column drop is the bucket move plus
    /// the same position write as a same-column one. Returns `true` when
    /// every call succeeded.
    @MainActor
    @discardableResult
    func placeTask(_ task: VTask, inBucket bucketId: Int64, at position: Double, in project: Project) async -> Bool {
        guard let viewId = project.kanbanViewId else { return false }
        if isEffectivelyOffline {
            rejectOffline("Moving tasks on the board")
            return false
        }
        if task.bucketId != bucketId {
            guard await moveTask(task, toBucket: bucketId, in: project) else { return false }
        }
        do {
            try await taskService.updatePosition(taskId: task.id, position: position, viewId: viewId)
            return true
        } catch {
            handleError(error)
            return false
        }
    }

    // MARK: - Sort Preferences

    /// The sort for a list. Falls through to `UserDefaults` until the list is
    /// changed in this session; no write happens here, since views ask for
    /// it mid-body.
    func sortPreference(for scope: TaskSortScope) -> TaskSortPreference {
        sortPreferences[scope] ?? TaskSortPreference.load(for: scope)
    }

    func setSortPreference(_ preference: TaskSortPreference, for scope: TaskSortScope) {
        sortPreferences[scope] = preference
        preference.save(for: scope)
    }

    /// Every appearance of a task across `month`, keyed by start of day.
    func occurrencesByDay(in month: Date) -> [Date: [TaskOccurrence]] {
        let calendar = Calendar.current
        guard let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: month)),
              let monthEnd = calendar.date(byAdding: .month, value: 1, to: monthStart)
        else { return [:] }

        // Expand each task's own occurrence days rather than testing every
        // task against every day of the month; ranges rarely span many days,
        // so this stays close to one pass over the task list.
        var result: [Date: [TaskOccurrence]] = [:]
        var projections: [Date: [TaskOccurrence]] = [:]

        for task in tasks {
            var realDays: Set<Date> = []
            for day in task.occurrenceDays(from: monthStart, before: monthEnd, calendar: calendar) {
                realDays.insert(day)
                result[day, default: []].append(
                    TaskOccurrence(task: task, day: day, projectedDueDate: nil)
                )
            }

            // A projection never displaces the task's real placement: a
            // repeating task due on the 5th of a month it also spans as a range
            // keeps the real row it already has on that day.
            for projection in Self.projectedOccurrences(
                for: task,
                from: monthStart,
                before: monthEnd,
                calendar: calendar
            ) where !realDays.contains(projection.day) {
                projections[projection.day, default: []].append(
                    TaskOccurrence(task: task, day: projection.day, projectedDueDate: projection.date)
                )
            }
        }

        // Real placements first within each day, so the day cell's three-dot
        // limit spends its dots on real work before projections.
        for (day, occurrences) in projections {
            result[day, default: []].append(contentsOf: occurrences)
        }
        return result
    }

    // MARK: - Error Handling

    @MainActor
    private func handleError(_ error: Error) {
        let friendlyError = NetworkError.friendly(from: error)
        errorMessage = friendlyError.errorDescription
        activeError = friendlyError
    }

    // MARK: - Widget Data

    /// Serializes current task data as WidgetData to the shared App Group UserDefaults
    /// so widgets have instant access without needing to make API calls.
    private func pushWidgetData() {
        let now = Date()
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: now)
        let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay) ?? now

        let projectLookup = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0.title) })

        func toWidgetTask(_ task: VTask) -> WidgetTask {
            WidgetTask(
                id: task.id,
                title: task.title,
                done: task.done,
                dueDate: task.effectiveDueDate,
                priority: Int(task.priority),
                projectId: task.projectId,
                projectTitle: projectLookup[task.projectId],
                isOverdue: task.isOverdue
            )
        }

        let today = tasks
            .filter { $0.isDueToday && !$0.done }
            .sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
            .prefix(10)
            .map(toWidgetTask)

        let upcoming = tasks
            .filter {
                guard let due = $0.effectiveDueDate, !$0.done else { return false }
                return due > endOfDay
            }
            .sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
            .prefix(10)
            .map(toWidgetTask)

        let overdue = tasks
            .filter { $0.isOverdue && !$0.isDueToday }
            .sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
            .prefix(10)
            .map(toWidgetTask)

        let widgetData = WidgetData(
            todayTasks: Array(today),
            upcomingTasks: Array(upcoming),
            overdueTasks: Array(overdue),
            lastUpdated: now
        )

        WidgetDataProvider.shared.cacheWidgetData(widgetData)

        if let server = authService.getServerURL(), let currentUser {
            let scope = WidgetListSource.accountScope(serverURL: server, userID: currentUser.id)
            let projectSources = projects.compactMap { project -> WidgetListSource? in
                // Both read through the list view, so one without it is left out.
                guard project.listViewId != nil, project.id > 0 || project.id < Project.favoritesId
                else { return nil }
                return WidgetListSource(
                    scope: scope, kind: project.id < 0 ? .savedFilter : .project,
                    itemID: project.id, title: project.title, viewID: project.listViewId
                )
            }
            let labelSources = labels.map { label in
                WidgetListSource(
                    scope: scope, kind: .label, itemID: label.id, title: label.title, viewID: nil
                )
            }
            FilteredWidgetStore.publish(projectSources + labelSources)
        }
    }
}
