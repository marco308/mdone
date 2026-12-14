import SwiftUI

struct MacContentView: View {
    @Environment(AppState.self) private var appState
    @State private var selectedSection: SidebarSection? = .today
    @State private var selectedTask: VTask?

    enum SidebarSection: Hashable {
        case inbox, today, tomorrow, thisWeek, upcoming, overdue, noDate
        case project(Project)
        case archived
        case notifications, calendar, settings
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
        .linkedTaskSheet()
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
        .task {
            await appState.refreshAll()
            await appState.fetchNotifications()
            await appState.loadServerVersionIfNeeded()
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
