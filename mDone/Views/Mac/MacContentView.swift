import SwiftUI

struct MacContentView: View {
    @Environment(AppState.self) private var appState
    @State private var selectedSection: SidebarSection? = .startup
    @State private var startupProject = StartupProjectOpener(projectId: StartupViewPreference.current().projectId)
    @State private var selectedTask: VTask?

    enum SidebarSection: Hashable {
        case inbox, today, tomorrow, thisWeek, upcoming, overdue, noDate
        case project(Project)
        case archived
        case notifications, calendar, settings

        /// The section picked in Settings to open on (#337). A project is
        /// only known once the projects are loaded, so it starts on Today.
        static var startup: SidebarSection {
            switch StartupViewPreference.current() {
            case .inbox: .inbox
            case .thisWeek: .thisWeek
            case .upcoming: .upcoming
            case .calendar: .calendar
            case .today, .projects, .project: .today
            }
        }
    }

    private var openProject: Project? {
        if case let .project(project) = selectedSection {
            return project
        }
        return nil
    }

    /// Opens the startup project from the cache, before the first refresh.
    private func openStartupProject() {
        guard startupProject.pendingId != nil else { return }
        appState.hydrateFromCache()
        if let project = startupProject.takeProject(from: appState.projects) {
            selectedSection = .project(project)
        }
    }

    /// After the first refresh: opens a startup project the cache did not
    /// have, or leaves one that turned out to be deleted or archived.
    private func settleStartupProject() {
        if startupProject.isGone(openProject, from: appState.projects) {
            selectedSection = .startup
        }
        if selectedSection == .startup, let project = startupProject.takeProject(from: appState.projects) {
            selectedSection = .project(project)
        }
        startupProject.cancel()
    }

    /// Opens the project from a link or the Open Project action (#336), over
    /// the startup project.
    private func openLinkedProject() async {
        guard let project = await appState.takeProjectToOpen() else { return }
        startupProject.replace(with: project)
        selectedSection = .project(project)
    }

    /// Sections that display a task list (and thus support task selection in the detail pane).
    private var sectionShowsTaskList: Bool {
        guard let selectedSection else { return false }
        switch selectedSection {
        case .inbox, .today, .tomorrow, .thisWeek, .upcoming, .overdue, .noDate, .project:
            return true
        case .archived, .notifications, .calendar, .settings:
            return false
        }
    }

    var body: some View {
        NavigationSplitView {
            MacSidebarView(selection: $selectedSection)
        } content: {
            if selectedSection == .archived {
                MacArchivedProjectsView()
            } else {
                MacTaskListView(section: selectedSection, selectedTask: $selectedTask)
            }
        } detail: {
            if sectionShowsTaskList, let task = selectedTask {
                MacTaskDetailView(task: task)
                    .id(task.id)
            } else {
                ContentUnavailableView(
                    "Select a Task",
                    systemImage: "checkmark.circle",
                    description: Text("Choose a task to view its details")
                )
            }
        }
        .navigationSplitViewColumnWidth(min: 200, ideal: 250, max: 300)
        .frame(minWidth: 900, minHeight: 600)
        .macKeyboardShortcuts()
        .completionUndo()
        .onChange(of: selectedSection) { _, newSection in
            // Clear task selection when switching to a non-task-list section
            if let newSection {
                switch newSection {
                case .archived, .notifications, .calendar, .settings:
                    selectedTask = nil
                default:
                    break
                }
            }
        }
        .onAppear(perform: openStartupProject)
        .task {
            await appState.refreshAll()
            settleStartupProject()
            await appState.fetchNotifications()
            await appState.loadServerVersionIfNeeded()
        }
        .onChange(of: appState.projectIdToOpen, initial: true) { _, id in
            guard id != nil else { return }
            Task { await openLinkedProject() }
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
    }
}
