import SwiftUI
import WidgetKit

struct SettingsScreen: View {
    @Environment(AppState.self) private var appState
    @AppStorage("notificationsEnabled") private var notificationsEnabled = false
    @AppStorage("reminderOffset") private var reminderOffset = 30
    @AppStorage(WeekStartPreference.storageKey) private var firstWeekday = WeekStartPreference.system.rawValue
    @AppStorage(DefaultDueTimePreference.storageKey) private var defaultDueTime = DefaultDueTimePreference
        .defaultRawValue
    @AppStorage(NewTaskDueDatePreference.siriStorageKey) private var siriDueDate = NewTaskDueDatePreference
        .defaultValue.rawValue
    @AppStorage(NewTaskDueDatePreference.inboxStorageKey) private var inboxDueDate = NewTaskDueDatePreference
        .defaultValue.rawValue
    @AppStorage(DefaultProjectPreference.storageKey) private var defaultProjectId = DefaultProjectPreference.automatic
    @AppStorage(SmartParsingPreference.storageKey) private var smartParsing = SmartParsingPreference.defaultValue
    @AppStorage(TeamFeaturesPreference.storageKey) private var teamFeatures = TeamFeaturesPreference.defaultValue
    @AppStorage("calmMode") private var calmMode = false
    @AppStorage(AllDayEventPreference.storageKey) private var hideAllDayEvents = false
    @AppStorage("currentStallDays") private var currentStallDays = 7
    @AppStorage(TaskListDensity.storageKey) private var taskListDensity = TaskListDensity.standard.rawValue
    @AppStorage(ProjectViewPreference.defaultStorageKey) private var defaultProjectView = ProjectViewPreference
        .fallback.rawValue
    @AppStorage(StartupViewPreference.storageKey) private var startupView = StartupView.standard.storageValue
    @State private var showLogoutConfirm = false
    @State private var showAbout = false

    private var serverURL: String {
        AuthService.shared.getServerURL() ?? String(localized: "Not configured")
    }

    var body: some View {
        List {
            Section("Server") {
                LabeledContent("URL", value: serverURL)
                LabeledContent("Status") {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(appState.isAuthenticated ? .green : .red)
                            .frame(width: 8, height: 8)
                            .accessibilityHidden(true)
                        Text(appState.isAuthenticated ? "Connected" : "Disconnected")
                            .font(.subheadline)
                    }
                }
                if appState.serverNeedsUpdate {
                    Label {
                        Text(appState.serverVersion.map(ServerUpdateNotice.message) ?? "")
                            .font(.footnote)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
            }

            Section {
                Picker("Open mDone on", selection: startupViewBinding) {
                    ForEach(StartupView.screens, id: \.self) { screen in
                        Text(screen.label).tag(screen)
                    }
                    if !appState.projects.isEmpty {
                        Section("Projects") {
                            ForEach(appState.projects) { project in
                                Text(project.title).tag(StartupView.project(project.id))
                            }
                        }
                    }
                }
            } header: {
                Text("Startup")
            } footer: {
                #if os(iOS)
                Text(
                    "What you see when mDone starts. If you pick a project and it is later deleted or archived, the Projects tab opens instead."
                )
                #else
                Text(
                    "What you see when mDone starts. If you pick a project and it is later deleted or archived, Today opens instead."
                )
                #endif
            }

            Section {
                Picker("Start week on", selection: $firstWeekday) {
                    ForEach(WeekStartPreference.allCases) { preference in
                        Text(preference.label).tag(preference.rawValue)
                    }
                }

                Picker("Task row size", selection: $taskListDensity) {
                    ForEach(TaskListDensity.allCases) { density in
                        Text(density.label).tag(density.rawValue)
                    }
                }
            } header: {
                Text("Appearance")
            } footer: {
                Text(
                    "Task row size changes how much each task takes up in your lists. Compact fits more on screen; Large makes tasks easier to read."
                )
            }

            Section {
                Picker("Projects open in", selection: defaultProjectViewBinding) {
                    ForEach(ProjectViewMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
            } header: {
                Text("Projects")
            } footer: {
                Text(
                    "The view a project opens in. Boards are only offered for projects that have Kanban columns on the server. Switching a project between list and board from its toolbar is remembered for that project and overrides this."
                )
            }

            Section {
                Picker("Default project", selection: defaultProjectBinding) {
                    Text("Automatic").tag(DefaultProjectPreference.automatic)
                    ForEach(DefaultProjectPreference.selectable(from: appState.projects)) { project in
                        Text(project.title).tag(Int(project.id))
                    }
                }
                Picker("Inbox adds tasks due", selection: $inboxDueDate) {
                    ForEach(NewTaskDueDatePreference.allCases) { preference in
                        Text(preference.label).tag(preference.rawValue)
                    }
                }
                Picker("Default due time", selection: $defaultDueTime) {
                    ForEach(DefaultDueTimePreference.allCases) { preference in
                        Text(preference.label).tag(preference.rawValue)
                    }
                }
                Picker("Siri adds tasks due", selection: $siriDueDate) {
                    ForEach(NewTaskDueDatePreference.allCases) { preference in
                        Text(preference.label).tag(preference.rawValue)
                    }
                }
                Toggle("Smart parsing in quick add", isOn: $smartParsing)
            } header: {
                Text("Tasks")
            } footer: {
                Text(
                    "Tasks you add from the Inbox or through Siri go to the default project. Automatic uses your project named Inbox, or your first project if there is none. Default due time applies when those tasks get a due date: pick a time later in the day so a new task does not show as overdue right away. Smart parsing reads dates, +project, !priority and *label from what you type in the quick-add bar and shows each one as a chip you can remove before adding."
                )
            }

            Section {
                Toggle("Team features", isOn: $teamFeatures)
                    .onChange(of: teamFeatures) { _, newValue in
                        Task { await appState.teamFeaturesDidChange(enabled: newValue) }
                    }
            } header: {
                Text("Teams")
            } footer: {
                Text(
                    "For projects you share with other people in Vikunja. Shows who each task is assigned to, lets you assign people when adding or editing a task, and adds an Assigned to me filter. Leave it off if you use mDone on your own."
                )
            }

            Section {
                Toggle("Calm Mode", isOn: $calmMode)
                    .onChange(of: calmMode) { _, newValue in
                        SharedKeys.sharedDefaults.set(newValue, forKey: SharedKeys.calmModeKey)
                        WidgetCenter.shared.reloadAllTimelines()
                    }
            } footer: {
                Text(
                    "Overdue tasks appear like any other: no red, no separate Overdue list or counts. They still show in your lists and widgets."
                )
            }

            Section {
                Stepper(
                    "Idle badge after \(currentStallDays) days",
                    value: $currentStallDays,
                    in: 1 ... 60
                )
            } header: {
                Text("Current Tasks")
            } footer: {
                Text(
                    "Tasks you mark as Current sit at the top of your list with a progress bar. An idle badge appears when one hasn't been touched for this many days."
                )
            }

            Section {
                NavigationLink {
                    CalendarSelectionView()
                } label: {
                    Label("Calendars in mDone", systemImage: "calendar")
                }

                Toggle("Show all-day events", isOn: showAllDayEventsBinding)
            } header: {
                Text("Calendar")
            } footer: {
                Text("Turn off to hide all-day events from mDone's Calendar and Today views.")
            }

            Section("Notifications") {
                Toggle("Enable Reminders", isOn: $notificationsEnabled)
                    .onChange(of: notificationsEnabled) { _, newValue in
                        if newValue {
                            Task {
                                let granted = await NotificationService.shared.requestPermission()
                                if !granted {
                                    notificationsEnabled = false
                                }
                            }
                        }
                    }

                if notificationsEnabled {
                    Picker("Remind before", selection: $reminderOffset) {
                        ForEach(NotificationService.ReminderOffset.allCases, id: \.rawValue) { offset in
                            Text(offset.label).tag(offset.rawValue)
                        }
                    }
                }
            }

            Section("Data") {
                LabeledContent("Tasks", value: "\(appState.tasks.count)")
                LabeledContent("Projects", value: "\(appState.projects.count)")

                Button("Refresh All Data") {
                    Task { await appState.refreshAll() }
                }
            }

            #if os(iOS)
            FocusSyncSettingsSection()
            #endif

            Section {
                Button {
                    showAbout = true
                } label: {
                    Label("About mDone", systemImage: "info.circle")
                }
            }

            Section {
                Button("Disconnect", role: .destructive) {
                    showLogoutConfirm = true
                }
            }

            Section {
                Button {
                    showAbout = true
                } label: {
                    HStack {
                        Spacer()
                        VStack(spacing: 4) {
                            Text("mDone")
                                .font(.caption.bold())
                            Text(Self.versionString)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        Spacer()
                    }
                }
                .buttonStyle(.plain)
            }
            .listRowBackground(Color.clear)
        }
        .taskLinkSheet(isPresented: $showAbout, dismissal: .close) {
            AboutScreen()
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        #endif
        .navigationTitle("Settings")
        .alert("Disconnect?", isPresented: $showLogoutConfirm) {
            Button("Disconnect", role: .destructive) {
                Task { await appState.logout() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will remove your server configuration. You'll need to reconnect.")
        }
    }

    /// The toggle reads positively ("show") while storage keeps the hide flag,
    /// so a missing key defaults to showing all-day events.
    private var showAllDayEventsBinding: Binding<Bool> {
        Binding(
            get: { !hideAllDayEvents },
            set: { shown in
                hideAllDayEvents = !shown
                Task { await appState.calendarSelectionDidChange() }
            }
        )
    }

    private var startupViewBinding: Binding<StartupView> {
        Binding(
            get: { StartupViewPreference.displayed(stored: startupView, projects: appState.projects) },
            set: { startupView = $0.storageValue }
        )
    }

    /// Shows Automatic when the stored project has since been deleted or
    /// archived, matching what `DefaultProjectPreference.resolve` falls back to.
    private var defaultProjectBinding: Binding<Int> {
        Binding(
            get: {
                DefaultProjectPreference.selectable(from: appState.projects)
                    .contains(where: { Int($0.id) == defaultProjectId })
                    ? defaultProjectId
                    : DefaultProjectPreference.automatic
            },
            set: { defaultProjectId = $0 }
        )
    }

    /// Storage keeps the raw string, but the picker selects a `ProjectViewMode`,
    /// so a stored value this build does not know (a downgrade after a future
    /// version adds a mode) still matches one of the tags instead of leaving
    /// the picker with no selection.
    private var defaultProjectViewBinding: Binding<ProjectViewMode> {
        Binding(
            get: { ProjectViewMode(rawValue: defaultProjectView) ?? ProjectViewPreference.fallback },
            set: { defaultProjectView = $0.rawValue }
        )
    }

    private static var versionString: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return String(localized: "Version \(short) (\(build))")
    }
}
