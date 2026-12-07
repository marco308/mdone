import SwiftUI

struct TaskRow: View {
    @Environment(AppState.self) private var appState
    #if os(iOS)
    @Environment(FocusManager.self) private var focusManager
    /// Present only while the hosting screen shows an inline detail pane
    /// (iPad, regular width). Absent, a tap opens the sheet as on iPhone.
    @Environment(InlineTaskSelection.self) private var inlineSelection: InlineTaskSelection?
    @Environment(\.focusRunOrder) private var focusRunOrder
    #endif
    let task: VTask
    /// When true, the row is display-only: no completion toggle, swipe actions,
    /// context menu, or tap-to-edit. Used for archived (read-only) projects.
    var readOnly: Bool = false
    /// Set when this row is a projected future occurrence of a repeating task.
    /// The row shows this date in place of the task's stored due date, and is
    /// always display-only: Vikunja holds one instance of a repeating task, so
    /// there is nothing on that future day to complete, edit or delete, and
    /// acting on the row would silently rewrite the real task instead.
    /// Setting it implies `readOnly` through `isDisplayOnly`, so the two
    /// cannot disagree (issue #35).
    var projectedDueDate: Date?
    /// When true, the row shows a progress bar and (when stalled) an idle badge.
    /// Used by the "Current" section.
    var showsProgress: Bool = false
    /// Nesting depth when the row renders as a subtask beneath its parent
    /// (0 = top level). Indentation is capped so deep trees stay readable.
    var indentLevel: Int = 0
    @State private var showDetail = false
    @AppStorage("calmMode") private var calmMode = false
    @AppStorage("currentStallDays") private var stallDays = 7
    @AppStorage(TaskListDensity.storageKey) private var densityRaw = TaskListDensity.standard.rawValue
    @AppStorage(TeamFeaturesPreference.storageKey) private var teamFeatures = TeamFeaturesPreference.defaultValue

    /// Assignees to badge on the row: none while Team features is off.
    private var visibleAssignees: [User] {
        teamFeatures ? task.assignees ?? [] : []
    }

    /// The user's chosen row size. Falls back to `.standard` if the stored
    /// value is ever unrecognised.
    private var density: TaskListDensity {
        TaskListDensity(rawValue: densityRaw) ?? .standard
    }

    /// The single gate every interactive affordance checks. Archived projects
    /// set `readOnly`; projected occurrences set `projectedDueDate`. Both mean
    /// the same thing to the row, and routing them through one property is what
    /// stops a future affordance from being added with only one of the two
    /// guards on it.
    private var isDisplayOnly: Bool {
        readOnly || projectedDueDate != nil
    }

    /// Quick-set progress percentages offered in the context menu.
    private static let progressSteps = [0, 25, 50, 75, 100]

    #if os(iOS)
    private var isFocused: Bool {
        focusManager.focusedTaskId == task.id
    }

    /// True while this task is the one open in the inline detail pane.
    private var isSelectedInline: Bool {
        inlineSelection?.task?.id == task.id
    }

    private var rowBackground: Color? {
        if isFocused {
            return Color.orange.opacity(0.08)
        }
        if isSelectedInline {
            return Color.accentColor.opacity(0.12)
        }
        return nil
    }
    #endif

    var body: some View {
        rowContent
        #if os(iOS)
        .contentShape(Rectangle())
        .onTapGesture {
            guard !isDisplayOnly else { return }
            if let inlineSelection {
                inlineSelection.task = task
            } else {
                showDetail = true
            }
        }
        .listRowBackground(rowBackground)
        #endif
        .swipeActions(edge: .leading) {
            if !isDisplayOnly {
                #if os(iOS)
                if !task.done {
                    Button {
                        Task { await appState.postponeTask(task, byHours: 24) }
                    } label: {
                        Label("+24h", systemImage: "clock.arrow.circlepath")
                    }
                    .tint(.blue)
                }

                Button {
                    if isFocused {
                        focusManager.endFocus()
                    } else {
                        let projectName = appState.projects
                            .first(where: { $0.id == task.projectId })?.title ?? String(localized: "Inbox")
                        focusManager.switchFocus(task: task, projectName: projectName)
                    }
                } label: {
                    Label(isFocused ? "End Focus" : "Focus", systemImage: "scope")
                }
                .tint(.orange)
                #endif

                Button {
                    Task { await appState.toggleTaskDone(task) }
                } label: {
                    Label(task.done ? "Undo" : "Done", systemImage: task.done ? "arrow.uturn.backward" : "checkmark")
                }
                .tint(.green)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !isDisplayOnly {
                Button(role: .destructive) {
                    Task { await appState.deleteTask(task) }
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        }
        .contextMenu {
            if !isDisplayOnly {
                if !task.done {
                    Menu {
                        ForEach(QuickSchedule.options()) { option in
                            Button {
                                guard let date = option.resolvedDate() else { return }
                                Task { await appState.rescheduleTask(task, to: date) }
                            } label: {
                                Label(option.label, systemImage: option.systemImage)
                            }
                        }
                    } label: {
                        Label("Schedule", systemImage: "calendar")
                    }
                }

                #if os(iOS)
                if isFocused {
                    Button {
                        focusManager.endFocus()
                    } label: {
                        Label("End Focus", systemImage: "scope")
                    }
                } else {
                    Button {
                        let projectName = appState.projects
                            .first(where: { $0.id == task.projectId })?.title ?? String(localized: "Inbox")
                        focusManager.switchFocus(task: task, projectName: projectName)
                    } label: {
                        Label("Start Focus", systemImage: "scope")
                    }
                }
                if !task.done, FocusRun.canStart(at: task.id, in: focusRunOrder) {
                    Button {
                        focusManager.startFocusRun(
                            task: task,
                            projectName: appState.focusProjectName(for: task),
                            order: focusRunOrder
                        )
                    } label: {
                        Label("Start Focus Run", systemImage: "forward.end.circle")
                    }
                }
                #endif

                Button {
                    Task { await appState.toggleCurrent(task) }
                } label: {
                    Label(
                        appState.isCurrent(task) ? "Remove from Current" : "Mark as Current",
                        systemImage: appState.isCurrent(task) ? "pin.slash" : "pin"
                    )
                }

                Button {
                    Task { await appState.duplicateTask(task) }
                } label: {
                    Label("Duplicate", systemImage: "plus.square.on.square")
                }

                Button {
                    Task { await appState.setFavorite(task, task.isFavorite != true) }
                } label: {
                    Label(
                        task.isFavorite == true ? "Remove from Favorites" : "Add to Favorites",
                        systemImage: task.isFavorite == true ? "star.slash" : "star"
                    )
                }

                if appState.isCurrent(task) {
                    Menu {
                        ForEach(Self.progressSteps, id: \.self) { pct in
                            Button("\(pct)%") {
                                Task { await appState.setProgress(task, percent: Double(pct) / 100) }
                            }
                        }
                    } label: {
                        Label("Set Progress", systemImage: "chart.bar")
                    }
                }
            }

            // Sharing only reads, so read-only rows get it too.
            Divider()
            TaskShareButtons(task: task)
        }
        #if os(iOS)
        .taskLinkSheet(isPresented: $showDetail, dismissal: .byEditor) {
            TaskDetailSheet(task: task)
        }
        #endif
    }

    private var rowContent: some View {
        HStack(spacing: 12) {
            if indentLevel > 0 {
                Image(systemName: "arrow.turn.down.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }

            RoundedRectangle(cornerRadius: 2)
                .fill(accentColor)
                .frame(width: 4, height: density.accentBarHeight)
                .accessibilityHidden(true)

            if projectedDueDate == nil {
                Button {
                    Task {
                        await appState.toggleTaskDone(task)
                    }
                } label: {
                    Image(systemName: task.done ? "checkmark.circle.fill" : "circle")
                        .font(density.checkboxFont)
                        .foregroundStyle(task.done ? .green : checkboxColor)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .disabled(isDisplayOnly)
                .accessibilityLabel(
                    task.done ? "Mark \(task.title) as incomplete" : "Mark \(task.title) as complete"
                )
                .accessibilityAddTraits(.isToggle)
            } else {
                // Not a disabled checkbox: a control that looks tappable and
                // then does nothing explains nothing. A dashed circle reads as
                // "this one has not come round yet".
                Image(systemName: "circle.dashed")
                    .font(density.checkboxFont)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: density.contentSpacing) {
                Text(task.title)
                    .font(density.titleFont)
                    .strikethrough(task.done)
                    .foregroundStyle(task.done ? .secondary : .primary)
                    .lineLimit(density.titleLineLimit)

                if let dateRangeMetadata {
                    HStack(spacing: 4) {
                        Image(systemName: "calendar.badge.clock")
                            .accessibilityHidden(true)
                        Text(dateRangeMetadata.compactText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .font(density.metadataFont)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                }

                HStack(spacing: 8) {
                    // Changes made offline live only on this device until they
                    // replay, so say which rows are in that state rather than
                    // letting the user assume everything reached the server.
                    if appState.hasPendingChanges(task.id) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                            Text("Not synced")
                        }
                        .font(density.metadataFont)
                        .foregroundStyle(.orange)
                        .accessibilityLabel("Change not yet synced")
                    }

                    if let dueDate = projectedDueDate ?? task.effectiveDueDate {
                        HStack(spacing: 4) {
                            Image(systemName: projectedDueDate == nil ? "calendar" : "repeat")
                            if task.hasSpecificTime {
                                Text(dueDate, format: .dateTime.month().day().year().hour().minute())
                            } else {
                                Text(dueDate, style: .date)
                            }
                        }
                        .font(density.metadataFont)
                        // A projection is always in the future, so it is never
                        // overdue however late the real task is running.
                        .foregroundStyle(
                            projectedDueDate == nil && task.isOverdue && !calmMode ? .red : .secondary
                        )
                    }

                    // On a projection the date chip already carries the repeat
                    // glyph, so the badge would say it twice.
                    if task.isRepeating, projectedDueDate == nil {
                        HStack(spacing: 4) {
                            Image(systemName: "repeat")
                            if let desc = task.repeatDescription {
                                Text(desc)
                            }
                        }
                        .font(density.metadataFont)
                        .foregroundStyle(.secondary)
                    }

                    if let counts = task.subtaskCounts {
                        HStack(spacing: 4) {
                            Image(systemName: "checklist")
                            Text("\(counts.done)/\(counts.total)")
                                .monospacedDigit()
                        }
                        .font(density.metadataFont)
                        .foregroundStyle(counts.done == counts.total ? Color.green : Color.secondary)
                    }

                    if let counts = task.checklistCounts {
                        ChecklistCountBadge(done: counts.done, total: counts.total)
                            .font(density.metadataFont)
                    }

                    if commentCount > 0 {
                        HStack(spacing: 4) {
                            Image(systemName: "bubble.left")
                            Text("\(commentCount)")
                                .monospacedDigit()
                        }
                        .font(density.metadataFont)
                        .foregroundStyle(.secondary)
                    }

                    if let labels = task.labels, !labels.isEmpty {
                        HStack(spacing: 4) {
                            ForEach(labels.prefix(3)) { label in
                                LabelChip(label: label)
                            }
                        }
                    }
                }

                if showsProgress {
                    CurrentProgressIndicator(percent: task.percentDone ?? 0, stalledDays: stalledDays)
                }
            }

            Spacer()

            if !visibleAssignees.isEmpty {
                AssigneeStack(users: visibleAssignees)
            }

            if task.isFavorite == true {
                Image(systemName: "star.fill")
                    .font(.caption)
                    .foregroundStyle(.yellow)
                    .accessibilityHidden(true)
            }

            if task.priority > 0 {
                PriorityBadge(priority: task.priorityLevel)
            }

            #if os(iOS)
            if isFocused {
                Image(systemName: "scope")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .symbolEffect(.pulse)
                    .accessibilityLabel("Focused")
            }
            #endif
        }
        .padding(.leading, CGFloat(min(indentLevel, 4)) * 16)
        .padding(.vertical, density.rowVerticalPadding)
        // A projection reads at the same weight as a completed task: present,
        // and not something to act on now.
        .opacity(task.done || projectedDueDate != nil ? 0.6 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(taskAccessibilityLabel)
    }

    private var commentCount: Int64 {
        appState.commentCount(for: task.id)
    }

    private var taskAccessibilityLabel: String {
        var parts: [String] = []
        parts.append(task.title)
        if indentLevel > 0 {
            parts.append("subtask")
        }
        if task.done {
            parts.append("completed")
        }
        if let counts = task.subtaskCounts {
            parts.append("\(counts.done) of \(counts.total) subtasks done")
        }
        if let counts = task.checklistCounts {
            parts.append("\(counts.done) of \(counts.total) checklist items done")
        }
        if task.isFavorite == true {
            parts.append(String(localized: "favorite"))
        }
        if commentCount > 0 {
            parts.append(String(localized: "\(commentCount) comments"))
        }
        if task.priority > 0 {
            parts.append("priority \(task.priorityLevel.label)")
        }
        if !visibleAssignees.isEmpty {
            parts.append("assigned to \(visibleAssignees.map(\.displayName).joined(separator: ", "))")
        }
        if let dateRangeMetadata {
            parts.append(dateRangeMetadata.accessibilityText)
        }
        if projectedDueDate == nil, let dueDate = task.effectiveDueDate {
            if task.isOverdue {
                parts.append("overdue")
            }
            parts.append("due \(dueDate.formatted(date: .abbreviated, time: .omitted))")
        }
        if task.isRepeating, let desc = task.repeatDescription {
            parts.append("repeats \(desc)")
        }
        if let projectedDueDate {
            parts.append(
                "upcoming occurrence on \(projectedDueDate.formatted(date: .abbreviated, time: .omitted))"
            )
        }
        if let labels = task.labels, !labels.isEmpty {
            let labelNames = labels.prefix(3).map(\.title).joined(separator: ", ")
            parts.append("labels: \(labelNames)")
        }
        return parts.joined(separator: ", ")
    }

    private var dateRangeMetadata: TaskDateRangeMetadata? {
        TaskDateRangeMetadata.make(
            startDate: task.effectiveStartDate,
            endDate: task.effectiveEndDate
        )
    }

    /// Days since the task was last touched, but only once it exceeds the
    /// configured stall threshold, so the idle badge appears only for tasks
    /// that have genuinely gone quiet. `nil` otherwise.
    private var stalledDays: Int? {
        guard let updated = task.updated else { return nil }
        let days = Calendar.current.dateComponents([.day], from: updated, to: Date()).day ?? 0
        return days >= stallDays ? days : nil
    }

    /// The task's own Vikunja color, when set. `nil` for uncolored tasks.
    private var taskColor: Color? {
        task.normalizedHexColor.map { Color(hex: $0) }
    }

    /// The leading accent bar prefers the user-assigned task color, falling
    /// back to the priority color (which is also shown as a badge) so the bar
    /// keeps signalling priority for uncolored tasks.
    private var accentColor: Color {
        taskColor ?? priorityColor
    }

    private var priorityColor: Color {
        switch task.priorityLevel {
        case .critical, .urgent: .red
        case .high: .orange
        case .medium: .yellow
        case .low: .blue
        case .none: .clear
        }
    }

    private var checkboxColor: Color {
        if let taskColor {
            return taskColor
        }
        return task.priorityLevel == .none ? .gray : priorityColor
    }
}

/// A thin progress bar with a percentage and, when the task has gone idle past
/// the stall threshold, an "Idle Nd" badge. Shown on rows in the Current section.
struct CurrentProgressIndicator: View {
    let percent: Double
    let stalledDays: Int?

    private var percentText: String {
        "\(Int((percent * 100).rounded()))%"
    }

    var body: some View {
        HStack(spacing: 8) {
            ProgressView(value: min(max(percent, 0), 1))
                .progressViewStyle(.linear)
                .tint(.accentColor)

            Text(percentText)
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(.secondary)

            if let stalledDays {
                Label("Idle \(stalledDays)d", systemImage: "zzz")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .labelStyle(.titleAndIcon)
            }
        }
        .padding(.top, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        var parts = ["\(Int((percent * 100).rounded())) percent complete"]
        if let stalledDays {
            parts.append("idle \(stalledDays) days")
        }
        return parts.joined(separator: ", ")
    }
}
