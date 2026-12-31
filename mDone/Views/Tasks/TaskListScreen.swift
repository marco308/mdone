import SwiftUI
#if os(iOS)
import UIKit
#endif

struct TaskListScreen: View {
    @Environment(AppState.self) private var appState
    @Environment(NetworkMonitor.self) private var networkMonitor
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
    @Environment(FocusManager.self) private var focusManager
    #endif
    /// The project as it was when the screen was opened.
    private let openedProject: Project?
    /// When true, hides the quick-add bar. Used for archived (read-only) projects.
    let readOnly: Bool
    @State private var showAdvancedFilter = false
    @AppStorage("calmMode") private var calmMode = false
    #if os(iOS)
    /// `nil` until the board toggle is tapped: until then the screen shows
    /// whatever `ProjectViewPreference` remembers for this project (#184).
    @State private var boardOverride: Bool?
    /// On iPad, a task opens in a pane beside the list when there is room;
    /// see `InlineTaskSelection`. Held here so Inbox and each project screen
    /// keep their own selection.
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var inlineSelection = InlineTaskSelection()
    /// Live refresh pauses while the keyboard is up, so rows do not move
    /// under someone typing.
    @State private var keyboardPresented = false
    #endif

    init(projectFilter: Project? = nil, readOnly: Bool = false) {
        openedProject = projectFilter
        self.readOnly = readOnly
    }

    /// The project on screen, as last read from the server.
    private var projectFilter: Project? {
        openedProject.map(appState.latest)
    }

    /// A board (Kanban) view is offered only for real, editable projects that
    /// have a kanban view configured on the server.
    private var boardAvailable: Bool {
        ProjectViewPreference.boardAvailable(for: projectFilter, readOnly: readOnly)
    }

    /// True while the board is displayed instead of the list. The filter and
    /// sort controls only affect the list, so they're hidden in board mode.
    private var boardActive: Bool {
        #if os(iOS)
        return boardVisible
        #else
        return false
        #endif
    }

    #if os(iOS)
    /// Whether the board is on screen: this visit's choice once the toggle has
    /// been tapped, else the view remembered for this project, else the
    /// default from Settings. A project with no Kanban view always shows the
    /// list, whatever is stored.
    private var boardVisible: Bool {
        let override = boardOverride.map { $0 ? ProjectViewMode.board : .list }
        return ProjectViewPreference.displayedMode(for: projectFilter, readOnly: readOnly, override: override) == .board
    }

    /// Switches view and remembers the choice for this project, so the next
    /// visit opens the same way (#184).
    private func setBoardVisible(_ visible: Bool) {
        boardOverride = visible
        if let projectFilter {
            ProjectViewPreference.save(visible ? .board : .list, for: projectFilter.id)
        }
    }
    #endif

    private var sortScope: TaskSortScope {
        projectFilter.map { .project($0.id) } ?? .inbox
    }

    private var sortPreference: TaskSortPreference {
        appState.sortPreference(for: sortScope)
    }

    /// Rows can only be dragged when the list shows the server's order;
    /// under any other sort the drop would be sorted straight back. A virtual
    /// project (saved filter, negative id) is excluded: `moveTask` positions
    /// by the task's real home project, so dragging here would write the
    /// position into that project's list view instead of the filter's (#209).
    private var manualOrderActive: Bool {
        guard let projectFilter else { return false }
        return projectFilter.id >= 0 && sortPreference.order == .manual
    }

    /// Whether this list should keep itself up to date with changes made
    /// elsewhere (#241). Only an on-screen, editable list in the foreground
    /// polls, and never while the user is busy with a task on this screen.
    /// Changing this restarts or stops the polling task below.
    private var liveRefreshActive: Bool {
        guard scenePhase == .active, appState.isAuthenticated, networkMonitor.isConnected,
              !readOnly, !boardActive, !showAdvancedFilter else { return false }
        #if os(iOS)
        guard !keyboardPresented, inlineSelection.task == nil else { return false }
        #endif
        return true
    }

    /// Checked on every tick, for the one case SwiftUI does not tell this
    /// screen about: a row's task detail sheet belongs to the row, so only
    /// UIKit knows it is up. Refreshing under it could drop the row being
    /// edited and the sheet with it. Alerts and the focus screen pause it too.
    private static var nothingPresented: Bool {
        #if os(iOS)
        let keyWindow = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        return keyWindow?.rootViewController?.presentedViewController == nil
        #else
        return true
        #endif
    }

    var body: some View {
        @Bindable var bindableAppState = appState
        adaptiveContent
            .task(id: ProjectLoadKey(projectFilter)) {
                if let projectFilter {
                    await appState.fetchProjectTasks(project: projectFilter)
                }
            }
            .task(id: LiveRefreshKey(projectId: projectFilter?.id, isActive: liveRefreshActive)) {
                guard liveRefreshActive else { return }
                // The list only polls while the app is in front, so the
                // pace depends on power and network alone.
                await LiveListRefresh.poll(pace: {
                    .current(inFront: true, constrained: LivePollPace.isConstrained(network: networkMonitor))
                }, refresh: {
                    await appState.refreshVisibleList(project: projectFilter) { Self.nothingPresented }
                })
            }
            .task {
                await appState.requestCalendarAccess()
            }
            .searchable(text: $bindableAppState.searchQuery, prompt: "Search tasks")
            .navigationTitle(projectFilter?.title ?? String(localized: "Inbox"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                keyboardPresented = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                keyboardPresented = false
            }
            .onChange(of: projectFilter?.id) { _, _ in
                boardOverride = nil
            }
            #endif
            .toolbar { toolbarContent }
            .taskLinkSheet(isPresented: $showAdvancedFilter, dismissal: .confirm) {
                TaskFilterSheet(filter: appState.advancedFilter) { filter in
                    appState.advancedFilter = filter
                }
            }
            .overlay {
                if appState.isLoading, appState.tasks.isEmpty {
                    LoadingOverlay()
                }
            }
    }

    private struct LiveRefreshKey: Equatable {
        let projectId: Int64?
        let isActive: Bool
    }

    /// The list (or board) alone on iPhone; on iPad with room, the same beside
    /// the selected task's detail pane. The size is read here, not at the
    /// row, because Split View and Stage Manager can resize the window with
    /// the list on screen: the pane then gives way and taps go back to
    /// opening a sheet (issue #34).
    @ViewBuilder
    private var adaptiveContent: some View {
        #if os(iOS)
        GeometryReader { geometry in
            let showsPane = InlineTaskDetailLayout.showsPane(
                isRegularWidth: horizontalSizeClass == .regular,
                containerWidth: geometry.size.width
            )
            HStack(spacing: 0) {
                content
                    .environment(showsPane ? inlineSelection : nil)

                if showsPane, let task = inlineTask {
                    Divider()
                    TaskDetailSheet(task: task, presentation: .inline { inlineSelection.task = nil })
                        // Fresh editing state per task; without this the
                        // pane would keep the previous task's edits.
                        .id(task.id)
                        .frame(width: InlineTaskDetailLayout.paneWidth(for: geometry.size.width))
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.snappy, value: showsPane && inlineTask != nil)
        }
        .environment(\.focusRunOrder, readOnly ? [] : focusRunOrder)
        #else
        content
        #endif
    }

    #if os(iOS)
    /// The task to show in the pane: the live copy from `AppState` when it
    /// has one, so edits made from the row are reflected, else the snapshot
    /// the row was tapped with (board cards can carry tasks the main list
    /// does not hold).
    private var inlineTask: VTask? {
        guard let selected = inlineSelection.task else { return nil }
        return appState.tasks.first(where: { $0.id == selected.id }) ?? selected
    }
    #endif

    @ViewBuilder
    private var content: some View {
        #if os(iOS)
        if boardVisible, let projectFilter {
            ProjectBoardView(project: projectFilter)
        } else {
            listBody
        }
        #else
        listBody
        #endif
    }

    private var listBody: some View {
        @Bindable var bindableAppState = appState
        return ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                FilterBar(activeFilter: $bindableAppState.activeFilter)

                List {
                    #if os(iOS)
                    if let session = focusManager.currentSession {
                        FocusBanner(
                            session: session,
                            runRemaining: focusManager.isRunActive ? focusManager.runRemainingCount : nil
                        ) {
                            focusManager.showFocusView = true
                        }
                    } else if let summary = focusManager.finishedRun, !focusManager.showFocusView {
                        FocusRunFinishedBanner(summary: summary) {
                            focusManager.dismissRunSummary()
                        }
                    }
                    #endif

                    if isOffline {
                        offlineBanner
                    }

                    if isFiltering {
                        filteredTaskSection
                    } else if let projectFilter {
                        let projectTasks = sorted(appState.tasksForProject(projectFilter.id))
                        if projectTasks.isEmpty {
                            Section {
                                EmptyStateView(
                                    icon: "checkmark.circle",
                                    title: String(localized: "No tasks"),
                                    subtitle: String(localized: "Add a task to get started")
                                )
                            }
                        } else {
                            let rows = TaskNesting.rows(for: projectTasks)
                            let hasNesting = rows.contains { $0.depth > 0 }
                            Section {
                                // Single ForEach for flat and nested display so
                                // row identity survives the list gaining/losing
                                // nesting (else a presented detail sheet gets
                                // dismissed when the first subtask is linked).
                                // Reorder is flat-only and manual-sort-only;
                                // when flat, `rows` preserves `projectTasks`'
                                // order so the move indices line up.
                                ForEach(rows) { row in
                                    TaskRow(task: row.task, readOnly: readOnly, indentLevel: row.depth)
                                        .moveDisabled(readOnly || hasNesting || !manualOrderActive)
                                }
                                .onMove { source, destination in
                                    handleMove(tasks: projectTasks, from: source, to: destination)
                                }
                            }
                        }
                    } else {
                        smartListSections
                    }
                }
                #if os(iOS)
                .listStyle(.insetGrouped)
                #endif
                .contentMargins(.bottom, 72, for: .scrollContent)
                .refreshable {
                    await appState.refreshAll()
                    // `refreshAll` already re-reads every project opened this
                    // session, this one included; reading it again made the
                    // pull wait for a second round trip (#276).
                    if let projectFilter, appState.projectTaskCache[projectFilter.id] == nil {
                        await appState.fetchProjectTasks(project: projectFilter)
                    }
                }
            }

            if !readOnly {
                QuickAddBar(
                    projectId: projectFilter?.id ?? defaultProjectId,
                    defaultDueDate: projectFilter == nil
                        ? NewTaskDueDatePreference.dueDate(forKey: NewTaskDueDatePreference.inboxStorageKey)
                        : nil,
                    focusesOnQuickAdd: projectFilter == nil
                )
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        #if os(iOS)
        if boardAvailable {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    setBoardVisible(!boardVisible)
                } label: {
                    Image(systemName: boardVisible ? "list.bullet" : "rectangle.split.3x1")
                }
                .accessibilityLabel(boardVisible ? "Show list" : "Show board")
            }
        }
        #endif

        if !boardActive {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showAdvancedFilter = true
                } label: {
                    Image(systemName: appState.advancedFilter.isActive
                        ? "line.3.horizontal.decrease.circle.fill"
                        : "line.3.horizontal.decrease.circle")
                }
                .accessibilityLabel(appState.advancedFilter.isActive ? "Advanced filter active" : "Advanced filter")
            }

            ToolbarItem(placement: .primaryAction) {
                TaskSortMenu(scope: sortScope)
            }
        }
    }

    private var isFiltering: Bool {
        appState.isFiltering
    }

    /// Search or filter results in display order.
    private var filteredTasks: [VTask] {
        let allFiltered = appState.filteredTasks
        let filtered = if let projectFilter {
            allFiltered.filter { $0.projectId == projectFilter.id }
        } else {
            allFiltered
        }
        return sorted(filtered)
    }

    #if os(iOS)
    /// The ids of the tasks on screen, top to bottom, which a Focus Run works
    /// through. Mirrors the list body's branches; the board has no single
    /// order, so it offers no run.
    private var focusRunOrder: [Int64] {
        if boardVisible { return [] }
        if isFiltering { return filteredTasks.map(\.id) }
        if let projectFilter {
            return TaskNesting.rows(for: sorted(appState.tasksForProject(projectFilter.id))).map(\.task.id)
        }
        let sections = inboxSections
        return (sections.beforeEvents + sections.afterEvents)
            .flatMap { TaskNesting.rows(for: $0.tasks).map(\.task.id) }
    }
    #endif

    @ViewBuilder
    private var filteredTaskSection: some View {
        let tasks = filteredTasks
        if tasks.isEmpty {
            Section {
                EmptyStateView(
                    icon: "magnifyingglass",
                    title: String(localized: "No results"),
                    subtitle: String(localized: "Try a different search or filter")
                )
            }
        } else {
            Section("Results (\(tasks.count))") {
                ForEach(tasks) { task in
                    TaskRow(task: task)
                }
            }
        }
    }

    private var defaultProjectId: Int64 {
        appState.defaultProject?.id ?? 1
    }

    /// One dated block of the Inbox. Built once as data so the rendered
    /// sections and a Focus Run's order cannot drift apart.
    private struct InboxSection: Identifiable {
        let id: String
        let title: String
        let tasks: [VTask]
        let accentColor: Color
        var showsProgress: Bool = false
    }

    /// The Inbox's sections, split where Today's calendar events sit between
    /// them. Empty sections are left out.
    private var inboxSections: (beforeEvents: [InboxSection], afterEvents: [InboxSection]) {
        let currentTasks = appState.currentTasks
        let currentIds = Set(currentTasks.map(\.id))
        var before: [InboxSection] = [
            InboxSection(
                id: "current",
                title: String(localized: "Current"),
                tasks: currentTasks,
                accentColor: Color.accentColor,
                showsProgress: true
            ),
        ]

        if calmMode {
            // Calm Mode: overdue tasks aren't singled out, they fold into Today.
            before.append(InboxSection(
                id: "today",
                title: String(localized: "Today"),
                tasks: sorted(excludingCurrent(appState.calmModeTodayTasks, currentIds: currentIds)),
                accentColor: Color.accentColor
            ))
        } else {
            before.append(InboxSection(
                id: "overdue",
                title: String(localized: "Overdue"),
                tasks: sorted(excludingCurrent(appState.overdueTasks, currentIds: currentIds)),
                accentColor: .red
            ))
            before.append(InboxSection(
                id: "today",
                title: String(localized: "Today"),
                tasks: sorted(excludingCurrent(appState.todayTasks, currentIds: currentIds)),
                accentColor: Color.accentColor
            ))
        }

        let after: [InboxSection] = [
            InboxSection(
                id: "tomorrow",
                title: String(localized: "Tomorrow"),
                tasks: sorted(excludingCurrent(appState.tomorrowTasks, currentIds: currentIds)),
                accentColor: .orange
            ),
            InboxSection(
                id: "thisWeek",
                title: String(localized: "This Week"),
                tasks: sorted(excludingCurrent(appState.thisWeekTasks, currentIds: currentIds)),
                accentColor: .blue
            ),
            InboxSection(
                id: "upcoming",
                title: String(localized: "Upcoming"),
                tasks: sorted(excludingCurrent(appState.upcomingTasks, currentIds: currentIds)),
                accentColor: .purple
            ),
            InboxSection(
                id: "noDate",
                title: String(localized: "No Date"),
                tasks: sorted(excludingCurrent(appState.noDateTasks, currentIds: currentIds)),
                accentColor: .secondary
            ),
        ]

        return (before.filter { !$0.tasks.isEmpty }, after.filter { !$0.tasks.isEmpty })
    }

    @ViewBuilder
    private var smartListSections: some View {
        let sections = inboxSections

        ForEach(sections.beforeEvents) { section in
            SmartListSection(
                title: section.title,
                tasks: section.tasks,
                accentColor: section.accentColor,
                showsProgress: section.showsProgress
            )
        }

        if appState.calendarAccessGranted, !appState.todayCalendarEvents.isEmpty {
            Section {
                ForEach(appState.todayCalendarEvents) { event in
                    CalendarEventRow(event: event)
                }
            } header: {
                HStack {
                    Image(systemName: "calendar")
                    Text("Today's Events")
                    Spacer()
                    Text("\(appState.todayCalendarEvents.count)")
                        .font(.caption2)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.green, in: Capsule())
                }
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundStyle(.green)
            }
        }

        ForEach(sections.afterEvents) { section in
            SmartListSection(
                title: section.title,
                tasks: section.tasks,
                accentColor: section.accentColor,
                showsProgress: section.showsProgress
            )
        }

        if appState.activeTasks.isEmpty, !appState.isLoading {
            Section {
                // An empty list while offline usually means "nothing cached
                // yet", not "nothing to do". Claiming "All done!" there is
                // actively misleading (issue #144).
                if isOffline {
                    EmptyStateView(
                        icon: "wifi.slash",
                        title: String(localized: "No cached tasks"),
                        subtitle: String(localized: "Connect to your server to load your tasks")
                    )
                } else {
                    EmptyStateView(
                        icon: "checkmark.circle",
                        title: String(localized: "All done!"),
                        subtitle: String(localized: "No pending tasks")
                    )
                }
            }
        }
    }

    /// Removes tasks already shown in the Current section so they don't appear
    /// twice in the date-based sections below it.
    private func excludingCurrent(_ tasks: [VTask], currentIds: Set<Int64>) -> [VTask] {
        currentIds.isEmpty ? tasks : tasks.filter { !currentIds.contains($0.id) }
    }

    private func sorted(_ tasks: [VTask]) -> [VTask] {
        sortPreference.apply(to: tasks)
    }

    private func handleMove(tasks: [VTask], from source: IndexSet, to destination: Int) {
        guard let move = TaskPositioning.move(tasks, fromOffsets: source, toOffset: destination) else { return }
        Task {
            await appState.moveTask(move.task, toPosition: move.position, newOrder: move.reordered)
        }
    }

    /// True when the device has no link, or when the last refresh couldn't
    /// reach the server on an otherwise-working connection (a self-hosted
    /// Vikunja behind a VPN that's down, say). The second case looks identical
    /// to the user, so it gets the same banner.
    private var isOffline: Bool {
        !networkMonitor.isConnected || appState.isShowingCachedData
    }

    private var offlineBanner: some View {
        HStack {
            Image(systemName: "wifi.slash")
                .accessibilityHidden(true)
            Text(offlineBannerText)
                .font(.caption)
        }
        .foregroundStyle(.orange)
        .listRowBackground(Color.orange.opacity(0.1))
        .accessibilityElement(children: .combine)
    }

    /// Says what's actually happening: whether the user is just reading cached
    /// data, or has edits sitting in the queue waiting to go out.
    private var offlineBannerText: String {
        let pending = appState.pendingOperationsCount
        guard pending > 0 else {
            return String(localized: "You're offline. Showing your last synced tasks.")
        }
        // One key with a plural variation in the catalog rather than a
        // hand-rolled singular/plural ternary: languages vary in how many
        // plural forms they have, and only the catalog can express that.
        return String(localized: "You're offline. \(pending) changes will sync when you reconnect.")
    }
}
