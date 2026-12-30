import SwiftUI

/// How `TaskDetailSheet` is shown.
enum TaskDetailPresentation {
    /// A modal sheet with Cancel and Save in its navigation bar: iPhone, and
    /// any iPad layout too narrow for a pane.
    case sheet
    /// A pane beside the task list on iPad, with its own header row in place
    /// of a navigation bar. `onClose` replaces dismiss: it runs when the user
    /// cancels, saves or deletes (issue #34).
    case inline(onClose: () -> Void)
}

struct TaskDetailSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @Environment(FocusManager.self) private var focusManager
    @Environment(\.focusRunOrder) private var focusRunOrder
    #endif
    let task: VTask
    var presentation: TaskDetailPresentation = .sheet
    var showsCompletionAction = false
    @State private var isCompleting = false

    @State private var title: String
    @State private var description: String
    @State private var savedDescription: String
    @State private var commentDraft = ""
    @State private var pendingChecklistSaves = 0
    @State private var dueDate: Date?
    @State private var startDate: Date?
    @State private var endDate: Date?
    @State private var priority: Int64
    @State private var selectedProjectId: Int64
    @State private var repeatInterval: Int64
    @State private var reminders: [TaskReminder]
    @State private var showDeleteConfirm = false
    /// The description editor's state while it is open; `nil` shows the
    /// preview. `description` stays the stored text (HTML for web-app
    /// descriptions) until the editor closes (#277).
    @State private var descriptionEdit: DescriptionEditSession?
    /// Loaded from the description's estimate marker; `nil` == no estimate.
    @State private var estimateSeconds: TimeInterval?
    @State private var percentDone: Double

    init(task: VTask, presentation: TaskDetailPresentation = .sheet, showsCompletionAction: Bool = false) {
        self.task = task
        self.presentation = presentation
        self.showsCompletionAction = showsCompletionAction
        let initialDescription = task.userVisibleDescription ?? ""
        _title = State(initialValue: task.title)
        _description = State(initialValue: initialDescription)
        _savedDescription = State(initialValue: initialDescription)
        _dueDate = State(initialValue: task.effectiveDueDate)
        _startDate = State(initialValue: task.effectiveStartDate)
        _endDate = State(initialValue: task.effectiveEndDate)
        _priority = State(initialValue: task.priority)
        _selectedProjectId = State(initialValue: task.projectId)
        _repeatInterval = State(initialValue: task.repeatAfter ?? 0)
        _reminders = State(initialValue: task.reminders ?? [])
        _descriptionEdit = State(initialValue: initialDescription.isEmpty ? DescriptionEditSession(stored: "") : nil)
        _estimateSeconds = State(initialValue: task.estimatedSeconds)
        _percentDone = State(initialValue: task.percentDone ?? 0)
    }

    /// The live copy of this task from `AppState`, so the Current toggle label
    /// reflects changes made while the sheet is open (the `task` field is a
    /// snapshot taken at init).
    private var isCurrentNow: Bool {
        appState.isCurrent(appState.tasks.first(where: { $0.id == task.id }) ?? task)
    }

    var body: some View {
        switch presentation {
        case .sheet:
            NavigationStack {
                form
                    .navigationTitle("Edit Task")
                    #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                    #endif
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { close() }
                        }
                        ToolbarItem(placement: .primaryAction) {
                            TaskFavoriteButton(task: task)
                        }
                        ToolbarItem(placement: .primaryAction) {
                            TaskShareMenu(task: task)
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save") { saveTask() }
                                .fontWeight(.semibold)
                                .disabled(!canSave)
                        }
                    }
            }
            .prepareForTaskLink(hasDraft: hasUnsavedChanges || !commentDraft.isEmpty || isCompleting)
            #if os(iOS)
            .presentationDetents([.medium, .large])
            #endif
        case .inline:
            VStack(spacing: 0) {
                inlineHeader
                Divider()
                form
            }
            #if os(iOS)
            // Match the list's grouped background, and carry it up under the
            // floating top bar the way the list does, so the pane does not
            // sit on a white strip.
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            #endif
        }
    }

    /// The header the inline pane shows instead of a navigation bar. Escape
    /// and Cmd-S mirror the sheet's Cancel and Save for an iPad keyboard.
    private var inlineHeader: some View {
        ZStack {
            Text("Edit Task")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            HStack {
                Button("Cancel") { close() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                TaskFavoriteButton(task: task)
                    .labelStyle(.iconOnly)
                TaskShareMenu(task: task)
                    .labelStyle(.iconOnly)
                Button("Save") { saveTask() }
                    .fontWeight(.semibold)
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!canSave)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private var isShowingDescriptionPreview: Bool {
        descriptionEdit == nil
    }

    /// Opens the editor on the stored description, or closes it and keeps
    /// what was typed, converted back to the stored form.
    private func toggleDescriptionEditing() {
        if let descriptionEdit {
            description = descriptionEdit.storedDescription
            self.descriptionEdit = nil
        } else {
            descriptionEdit = DescriptionEditSession(stored: description)
        }
    }

    private var canSave: Bool {
        !title.isEmpty && TaskScheduleEditor.isValid(startDate: startDate, endDate: endDate)
    }

    private var hasUnsavedChanges: Bool {
        title != task
            .title || (descriptionEdit?.storedDescription ?? description) != savedDescription
            || dueDate != task.effectiveDueDate || startDate != task.effectiveStartDate
            || endDate != task.effectiveEndDate || priority != task.priority || selectedProjectId != task.projectId
            || repeatInterval != (task.repeatAfter ?? 0) || reminders != (task.reminders ?? [])
            || estimateSeconds != task.estimatedSeconds || percentDone != (task.percentDone ?? 0)
    }

    /// Leaves the detail view the way it was shown: dismissing the sheet, or
    /// telling the hosting screen to clear the pane.
    private func close() {
        switch presentation {
        case .sheet:
            dismiss()
        case let .inline(onClose):
            onClose()
        }
    }

    private var form: some View {
        Form {
            if showsCompletionAction {
                Section {
                    let current = appState.tasks.first(where: { $0.id == task.id }) ?? task
                    Button {
                        isCompleting = true
                        appState.activeError = nil
                        Task { @MainActor in
                            await appState.toggleTaskDone(current)
                            isCompleting = false
                            if appState.activeError == nil {
                                close()
                            }
                        }
                    } label: {
                        Label(
                            current.done ? "Mark Undone" : "Mark Done",
                            systemImage: current.done ? "arrow.uturn.backward.circle" : "checkmark.circle"
                        )
                    }
                    .disabled(isCompleting || pendingChecklistSaves > 0 || hasUnsavedChanges)
                    if hasUnsavedChanges, pendingChecklistSaves == 0 {
                        Text("Save your edits before changing completion.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                TextField("Task title", text: $title)
                    .font(.headline)

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Description")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            toggleDescriptionEditing()
                        } label: {
                            Image(systemName: isShowingDescriptionPreview ? "pencil" : "eye")
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(isShowingDescriptionPreview ? "Edit description" :
                            "Preview description")
                    }

                    if isShowingDescriptionPreview {
                        if description.isEmpty {
                            Text("No description")
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .italic()
                        } else {
                            if let checklist = DescriptionChecklist.parse(description) {
                                ChecklistSummaryView(checklist: checklist)
                            }
                            RichDescriptionView(html: description, onToggle: toggleChecklistItem)
                        }
                    } else {
                        TextEditor(text: Binding(
                            get: { descriptionEdit?.text ?? "" },
                            set: { descriptionEdit?.text = $0 }
                        ))
                        .font(.body)
                        .frame(minHeight: 80)
                        .scrollContentBackground(.hidden)
                        if let mode = descriptionEdit?.mode {
                            DescriptionEditHint(mode: mode)
                        }
                    }
                }
            }

            #if os(iOS)
            Section("Focus") {
                if focusManager.focusedTaskId == task.id {
                    Button {
                        focusManager.endFocus()
                    } label: {
                        Label("End Focus", systemImage: "scope")
                            .foregroundStyle(.orange)
                    }
                } else {
                    Button {
                        let projectName = appState.projects
                            .first(where: { $0.id == task.projectId })?.title ?? String(localized: "Inbox")
                        focusManager.startFocus(task: task, projectName: projectName)
                    } label: {
                        Label("Focus on This Task", systemImage: "scope")
                    }
                    if !task.done, FocusRun.canStart(at: task.id, in: focusRunOrder) {
                        Button {
                            focusManager.startFocusRun(
                                task: task,
                                projectName: appState.focusProjectName(for: task),
                                order: focusRunOrder
                            )
                        } label: {
                            Label("Focus Run from Here", systemImage: "forward.end.circle")
                        }
                    }
                }
                FocusHistoryRow(taskId: task.id)
            }
            #endif

            Section("Current") {
                Button {
                    Task { await appState.toggleCurrent(task) }
                } label: {
                    Label(
                        isCurrentNow ? "Remove from Current" : "Mark as Current",
                        systemImage: isCurrentNow ? "pin.slash" : "pin"
                    )
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Progress")
                        Spacer()
                        Text("\(Int((percentDone * 100).rounded()))%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $percentDone, in: 0 ... 1, step: 0.05)
                        .accessibilityLabel("Progress")
                        .accessibilityValue("\(Int((percentDone * 100).rounded())) percent")
                }
            }

            TaskRelationsSections(task: task)

            TaskScheduleEditor(
                dueDate: $dueDate,
                startDate: $startDate,
                endDate: $endDate
            )

            Section {
                EstimatePicker(estimateSeconds: $estimateSeconds)
            }

            Section("Repeat") {
                Picker("Repeat", selection: $repeatInterval) {
                    Text("Never").tag(Int64(0))
                    Text("Daily").tag(Int64(86400))
                    Text("Weekly").tag(Int64(604_800))
                    Text("Every 2 Weeks").tag(Int64(1_209_600))
                    Text("Monthly").tag(Int64(2_592_000))
                    Text("Yearly").tag(Int64(31_536_000))
                }
            }

            Section("Reminders") {
                ReminderEditor(reminders: $reminders)
            }

            Section("Priority") {
                Picker("Priority", selection: $priority) {
                    ForEach(PriorityLevel.allCases, id: \.rawValue) { level in
                        HStack {
                            PriorityBadge(priority: level)
                            Text(level.label)
                        }
                        .tag(Int64(level.rawValue))
                    }
                }
                .pickerStyle(.menu)
            }

            if !appState.projects.isEmpty {
                Section("Project") {
                    Picker("Project", selection: $selectedProjectId) {
                        ForEach(appState.projects.projectHierarchy().flattened { _ in true }) { row in
                            Text(String(repeating: "  ", count: row.depth) + row.project.title)
                                .tag(row.project.id)
                        }
                    }
                    .pickerStyle(.menu)
                }
            }

            TaskLabelsSection(task: task)

            TaskAssigneesSection(task: task)

            TaskCommentsSection(task: task, draft: $commentDraft)

            Section {
                Button("Delete Task", role: .destructive) {
                    showDeleteConfirm = true
                }
            }
        }
        .alert("Delete Task?", isPresented: $showDeleteConfirm) {
            Button("Delete", role: .destructive) {
                // Explicitly main-actor: `close()` touches view state
                // (dismiss, or the pane's selection) after the await.
                Task { @MainActor in
                    await appState.deleteTask(task)
                    close()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This action cannot be undone.")
        }
    }

    /// Ticks or unticks one checklist item in the description and saves that
    /// straight away, the way the web app does, so a tick survives Cancel.
    /// The rest of the form stays unsaved until Save: the request carries
    /// only the description, and the server keeps every other field.
    private func toggleChecklistItem(_ index: Int) {
        guard let updated = DescriptionChecklist.toggling(itemAt: index, in: description) else { return }
        description = updated
        // The task's committed estimate, not the form's draft: the estimate
        // picker waits for Save like every other field.
        let committedEstimate = (appState.tasks.first(where: { $0.id == task.id }) ?? task).estimatedSeconds
        let composed = EstimateMarker.apply(committedEstimate, to: updated) ?? ""
        pendingChecklistSaves += 1
        Task { @MainActor in
            defer { pendingChecklistSaves -= 1 }
            let saved = await appState.updateTask(id: task.id, request: TaskUpdateRequest(description: composed))
            let committed = appState.tasks.first(where: { $0.id == task.id })
            if saved {
                // A checklist save commits only the description. Keep the
                // original baseline for the rest of the form.
                savedDescription = committed.map { $0.userVisibleDescription ?? "" } ?? updated
            }
            // Use the committed value after a failed tap or server normalization,
            // unless a newer tap or edit has already changed the draft (#204).
            if description == updated, descriptionEdit == nil {
                description = committed.map { $0.userVisibleDescription ?? "" } ?? savedDescription
            }
        }
    }

    private func saveTask() {
        // Bake the optional estimate into the description as a marker so it
        // round-trips through Vikunja and is visible to any agent that reads
        // the task via the API. `apply` strips any prior marker first.
        let current = descriptionEdit?.storedDescription ?? description
        let body = current.isEmpty ? nil : current
        // Empty string, not nil: a nil description is left out of the update
        // and keeps the old text, so a cleared description is sent explicitly.
        let composedDescription = EstimateMarker.apply(estimateSeconds, to: body) ?? ""
        let request = TaskUpdateRequest(
            title: title,
            description: composedDescription,
            dueDate: dueDate,
            startDate: startDate,
            endDate: endDate,
            priority: priority,
            projectId: selectedProjectId,
            repeatAfter: repeatInterval,
            repeatMode: task.repeatModeForEditedRepeatAfter(repeatInterval),
            reminders: reminders,
            percentDone: percentDone,
            clearDueDate: dueDate == nil,
            clearStartDate: startDate == nil,
            clearEndDate: endDate == nil
        )
        Task { @MainActor in
            await appState.updateTask(id: task.id, request: request)
            close()
        }
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        return layout(sizes: sizes, containerWidth: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let positions = layout(sizes: sizes, containerWidth: bounds.width).positions

        for (index, subview) in subviews.enumerated() {
            subview.place(
                at: CGPoint(x: bounds.minX + positions[index].x, y: bounds.minY + positions[index].y),
                proposal: .unspecified
            )
        }
    }

    private func layout(sizes: [CGSize], containerWidth: CGFloat) -> (positions: [CGPoint], size: CGSize) {
        var positions: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var maxHeight: CGFloat = 0
        var maxWidth: CGFloat = 0

        for size in sizes {
            if x + size.width > containerWidth, x > 0 {
                x = 0
                y += maxHeight + spacing
                maxHeight = 0
            }
            positions.append(CGPoint(x: x, y: y))
            maxHeight = max(maxHeight, size.height)
            x += size.width + spacing
            maxWidth = max(maxWidth, x)
        }

        return (positions, CGSize(width: maxWidth, height: y + maxHeight))
    }
}
