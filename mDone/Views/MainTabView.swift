import SwiftUI

struct MainTabView: View {
    @Environment(AppState.self) private var appState
    #if os(iOS)
    @Environment(FocusManager.self) private var focusManager
    #endif
    @State private var selectedTab: Tab = .startup
    /// What is open in the Projects tab, so the app can start on a project
    /// (#337) and a Task List widget can open its list (#320).
    @State private var projectsPath: [ProjectsRoute] = []
    @State private var startupProject = StartupProjectOpener(projectId: StartupViewPreference.current().projectId)
    @State private var hasAppeared = false
    @State private var showNotifications = false
    #if os(iOS)
    @State private var showUndoCompletionPrompt = false
    #endif

    enum Tab: Hashable {
        case inbox, projects, calendar, settings

        /// The tab picked in Settings to open on. A project opens inside the
        /// Projects tab.
        static var startup: Tab {
            switch StartupViewPreference.current() {
            case .projects, .project: .projects
            case .calendar: .calendar
            case .inbox, .today, .thisWeek, .upcoming: .inbox
            }
        }
    }

    var body: some View {
        #if os(iOS)
        TabView(selection: $selectedTab) {
            SwiftUI.Tab("Inbox", systemImage: "tray.fill", value: Tab.inbox) {
                NavigationStack {
                    TaskListScreen()
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                notificationBellButton
                            }
                        }
                }
            }

            SwiftUI.Tab("Projects", systemImage: "folder.fill", value: Tab.projects) {
                NavigationStack(path: $projectsPath) {
                    ProjectListScreen()
                        .navigationDestination(for: ProjectsRoute.self) { route in
                            switch route {
                            case let .project(project): TaskListScreen(projectFilter: project)
                            case let .widgetList(source): widgetListDestination(source)
                            }
                        }
                }
            }

            SwiftUI.Tab("Calendar", systemImage: "calendar", value: Tab.calendar) {
                NavigationStack {
                    CalendarScreen()
                }
            }

            SwiftUI.Tab("Settings", systemImage: "gearshape.fill", value: Tab.settings) {
                NavigationStack {
                    SettingsScreen()
                }
            }
        }
        // On iPad this turns the tab bar into a proper sidebar (the user can
        // collapse it back to a tab bar); on iPhone it stays a plain tab bar.
        .tabViewStyle(.sidebarAdaptable)
        .background { keyboardShortcuts }
        .tint(Color.accentColor)
        // Undo stack and toast on iPad; the iPhone uses shake (below).
        .completionUndo()
        .onAppear(perform: openStartupProject)
        .task {
            await appState.refreshAll()
            settleStartupProject()
            await appState.fetchNotifications()
            await appState.loadServerVersionIfNeeded()
        }
        .onChange(of: appState.widgetListToOpen, initial: true) { _, source in
            guard let source else { return }
            appState.widgetListToOpen = nil
            appState.projectIdToOpen = nil
            selectedTab = .projects
            // The tapped list wins over the startup project.
            startupProject.cancel()
            projectsPath = [.widgetList(source)]
        }
        .onChange(of: appState.projectIdToOpen, initial: true) { _, id in
            guard id != nil else { return }
            Task { await openLinkedProject() }
        }
        .onChange(of: appState.quickAddTrigger) { _, newValue in
            if newValue != nil {
                appState.projectIdToOpen = nil
                selectedTab = .inbox
            }
        }
        .sheet(isPresented: $showNotifications) {
            NotificationListView()
        }
        .fullScreenCover(isPresented: Bindable(focusManager).showFocusView) {
            FocusSessionView()
        }
        .errorBanner(Bindable(appState).activeError) {
            Task { await appState.refreshAll() }
        }
        // Changes the sync queue gave up on must not disappear quietly: the
        // user thinks they made that edit (issue #146).
        .alert(
            "Some changes could not be synced",
            isPresented: Binding(
                get: { !appState.failedSyncMessages.isEmpty },
                set: {
                    if !$0 {
                        appState.failedSyncMessages = []
                    }
                }
            )
        ) {
            Button("OK", role: .cancel) { appState.failedSyncMessages = [] }
        } message: {
            Text(appState.failedSyncMessages.joined(separator: "\n\n"))
        }
        // mDone only speaks Vikunja's v2 API, which this server is too old for (#291).
        .alert(
            "Update your Vikunja server",
            isPresented: Binding(
                get: { appState.showServerUpdateNotice },
                set: {
                    if !$0 {
                        appState.acknowledgeServerUpdateNotice()
                    }
                }
            )
        ) {
            Button("OK", role: .cancel) { appState.acknowledgeServerUpdateNotice() }
        } message: {
            Text(appState.serverVersion.map(ServerUpdateNotice.message) ?? "")
        }
        // A rebuilt local store must not be silent: the user's cached tasks
        // are gone until the next refresh (issue #155).
        .alert(
            "Offline database rebuilt",
            isPresented: Binding(
                get: { appState.storeRecoveryMessage != nil },
                set: {
                    if !$0 {
                        appState.storeRecoveryMessage = nil
                    }
                }
            )
        ) {
            Button("OK", role: .cancel) { appState.storeRecoveryMessage = nil }
        } message: {
            Text(appState.storeRecoveryMessage ?? "")
        }
        .onShake {
            if appState.canUndoLastCompletion {
                showUndoCompletionPrompt = true
            }
        }
        .confirmationDialog(
            undoPromptTitle,
            isPresented: $showUndoCompletionPrompt,
            titleVisibility: .visible
        ) {
            Button("Undo Completion") {
                Task { await appState.undoLastCompletion() }
            }
            Button("Cancel", role: .cancel) {}
        }
        #else
        Text("macOS")
        #endif
    }

    #if os(iOS)
    @ViewBuilder
    private func widgetListDestination(_ source: WidgetListSource) -> some View {
        switch source.kind {
        case .project, .savedFilter:
            if let project = appState.projects.first(where: { $0.id == source.itemID }) {
                TaskListScreen(projectFilter: project)
            } else if appState.isLoading || !appState.isAuthenticated {
                ProgressView()
            } else {
                ContentUnavailableView("List unavailable", systemImage: "list.bullet")
            }
        case .label:
            List {
                let tasks = appState.tasks.filter {
                    !$0.done && ($0.labels?.contains(where: { $0.id == source.itemID }) ?? false)
                }
                if tasks.isEmpty {
                    ContentUnavailableView("No tasks", systemImage: "tag")
                } else {
                    ForEach(tasks) { task in
                        TaskRow(task: task)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(appState.labels.first(where: { $0.id == source.itemID })?.title ?? source.title)
            .refreshable { await appState.refreshAll() }
        }
    }

    /// Opens the startup project from the cache, before the first refresh.
    private func openStartupProject() {
        guard !hasAppeared else { return }
        hasAppeared = true
        // A cold launch from "Add Task" set this before the view existed, so
        // `onChange` never sees it. Adding a task wins over the startup view.
        if appState.quickAddTrigger != nil {
            selectedTab = .inbox
            startupProject.cancel()
        }
        guard startupProject.pendingId != nil else { return }
        appState.hydrateFromCache()
        if let project = startupProject.takeProject(from: appState.projects) {
            projectsPath = [.project(project)]
        }
    }

    /// After the first refresh: opens a startup project the cache did not
    /// have, or leaves one that turned out to be deleted or archived.
    private func settleStartupProject() {
        if startupProject.isGone(projectsPath.first?.project, from: appState.projects) {
            projectsPath = []
        }
        if selectedTab == .projects, projectsPath.isEmpty,
           let project = startupProject.takeProject(from: appState.projects)
        {
            projectsPath = [.project(project)]
        }
        startupProject.cancel()
    }

    /// Opens the project from a link or the Open Project action (#336), over
    /// the startup project. Task sheets stay up: they may hold unsaved edits.
    private func openLinkedProject() async {
        guard let project = await appState.takeProjectToOpen() else { return }
        showNotifications = false
        focusManager.showFocusView = false
        startupProject.replace(with: project)
        selectedTab = .projects
        projectsPath = [.project(project)]
    }

    /// Hardware-keyboard shortcuts (iPad with a keyboard, mainly). The buttons
    /// are invisible: they exist only to carry the key equivalents, and their
    /// titles are what the hold-Command discoverability overlay displays.
    private var keyboardShortcuts: some View {
        Group {
            Button("New Task") {
                // Same pipeline as the widget and the Shortcuts action: the
                // onChange above switches to Inbox, QuickAddBar grabs focus.
                appState.quickAddTrigger = UUID()
            }
            .keyboardShortcut("n", modifiers: .command)

            Button("Refresh") {
                Task { await appState.refreshAll() }
            }
            .keyboardShortcut("r", modifiers: .command)

            Button("Inbox") { selectedTab = .inbox }
                .keyboardShortcut("1", modifiers: .command)
            Button("Projects") { selectedTab = .projects }
                .keyboardShortcut("2", modifiers: .command)
            Button("Calendar") { selectedTab = .calendar }
                .keyboardShortcut("3", modifiers: .command)
            Button("Settings") { selectedTab = .settings }
                .keyboardShortcut("4", modifiers: .command)
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var undoPromptTitle: String {
        if let title = appState.undoableCompletionTitle {
            return String(localized: "Undo completing \u{201C}\(title)\u{201D}?")
        }
        return String(localized: "Undo completion?")
    }
    #endif

    private var notificationBellButton: some View {
        Button {
            showNotifications = true
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "bell.fill")
                    .font(.body)

                if appState.unreadNotificationCount > 0 {
                    Text("\(appState.unreadNotificationCount)")
                        .font(.caption2.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.red, in: Capsule())
                        .offset(x: 8, y: -8)
                        .accessibilityHidden(true)
                }
            }
        }
        .accessibilityLabel(appState.unreadNotificationCount > 0
            ? String(localized: "Notifications, \(appState.unreadNotificationCount) unread")
            : String(localized: "Notifications"))
    }
}
