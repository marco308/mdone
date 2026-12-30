import SwiftUI

struct MacTaskDetailView: View {
    @Environment(AppState.self) private var appState
    let task: VTask
    private let onDeleted: (() -> Void)?

    @State private var title: String
    @State private var descriptionText: String
    @State private var commentDraft = ""
    @State private var dueDate: Date?
    @State private var startDate: Date?
    @State private var endDate: Date?
    @State private var priority: Int64
    @State private var selectedProjectId: Int64
    @State private var repeatInterval: Int64
    @State private var reminders: [TaskReminder]
    @State private var showDeleteConfirm = false
    /// The description editor's state while it is open; `nil` shows the
    /// preview. `descriptionText` stays the stored text (HTML for web-app
    /// descriptions) until the editor closes (#277).
    @State private var descriptionEdit: DescriptionEditSession?
    @State private var estimateSeconds: TimeInterval?
    @State private var percentDone: Double
    /// The description a checklist tap just sent, so the resulting task
    /// change is recognised as ours in `onChange(of: task)`.
    @State private var checklistSaveInFlight: String?

    init(task: VTask, onDeleted: (() -> Void)? = nil) {
        self.task = task
        self.onDeleted = onDeleted
        let initialDescription = task.userVisibleDescription ?? ""
        _title = State(initialValue: task.title)
        _descriptionText = State(initialValue: initialDescription)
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

    /// The live "Current" state from `AppState`, so the toggle label reflects
    /// changes made while the detail view is open.
    private var isCurrentNow: Bool {
        appState.isCurrent(appState.tasks.first(where: { $0.id == task.id }) ?? task)
    }

    private var isShowingDescriptionPreview: Bool {
        descriptionEdit == nil
    }

    /// Opens the editor on the stored description, or closes it and keeps
    /// what was typed, converted back to the stored form.
    private func toggleDescriptionEditing() {
        if let descriptionEdit {
            descriptionText = descriptionEdit.storedDescription
            self.descriptionEdit = nil
        } else {
            descriptionEdit = DescriptionEditSession(stored: descriptionText)
        }
    }

    private var hasUnsavedChanges: Bool {
        title != task
            .title || (descriptionEdit?.storedDescription ?? descriptionText) != (task.userVisibleDescription ?? "")
            || dueDate != task.effectiveDueDate || startDate != task.effectiveStartDate
            || endDate != task.effectiveEndDate || priority != task.priority || selectedProjectId != task.projectId
            || repeatInterval != (task.repeatAfter ?? 0) || reminders != (task.reminders ?? [])
            || estimateSeconds != task.estimatedSeconds || percentDone != (task.percentDone ?? 0)
    }

    var body: some View {
        Form {
            Section("Title") {
                TextField("Task title", text: $title)
                    .font(.title3)
                    .textFieldStyle(.plain)
            }

            Section {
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
                        .help(isShowingDescriptionPreview ? "Edit" : "Preview description")
                        .accessibilityLabel(isShowingDescriptionPreview ? "Edit description" : "Preview description")
                    }

                    if isShowingDescriptionPreview {
                        if descriptionText.isEmpty {
                            Text("No description")
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .italic()
                                .frame(minHeight: 100, alignment: .topLeading)
                        } else {
                            if let checklist = DescriptionChecklist.parse(descriptionText) {
                                ChecklistSummaryView(checklist: checklist)
                            }
                            ScrollView {
                                RichDescriptionView(html: descriptionText, onToggle: toggleChecklistItem)
                                    .frame(maxWidth: .infinity, alignment: .topLeading)
                            }
                            .frame(minHeight: 100, maxHeight: 200)
                        }
                    } else {
                        TextEditor(text: Binding(
                            get: { descriptionEdit?.text ?? "" },
                            set: { descriptionEdit?.text = $0 }
                        ))
                        .font(.body)
                        .frame(minHeight: 100, maxHeight: 200)
                        .scrollContentBackground(.hidden)
                        if let mode = descriptionEdit?.mode {
                            DescriptionEditHint(mode: mode)
                        }
                    }
                }
            }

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

            FocusHistoryGate(taskId: task.id) {
                Section("Focus") {
                    FocusHistoryRow(taskId: task.id)
                }
            }

            Section {
                HStack(spacing: 16) {
                    Button {
                        Task { await appState.toggleTaskDone(task) }
                    } label: {
                        Label(
                            task.done ? "Mark Undone" : "Mark Done",
                            systemImage: task.done ? "arrow.uturn.backward.circle" : "checkmark.circle"
                        )
                    }
                    .keyboardShortcut("d", modifiers: .command)

                    Spacer()

                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(task.title)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                TaskFavoriteButton(task: task)
            }
            ToolbarItem(placement: .primaryAction) {
                TaskShareMenu(task: task)
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Save") { saveTask() }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(
                        title.isEmpty || !TaskScheduleEditor.isValid(
                            startDate: startDate,
                            endDate: endDate
                        )
                    )
            }
        }
        .alert("Delete Task?", isPresented: $showDeleteConfirm) {
            Button("Delete", role: .destructive) {
                Task { @MainActor in
                    if await appState.deleteTask(task) {
                        onDeleted?()
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This action cannot be undone.")
        }
        .prepareForTaskLink(hasDraft: hasUnsavedChanges || !commentDraft.isEmpty)
        .onChange(of: task) { _, newTask in
            // The task coming back from a checklist tap is our own save: the
            // draft already holds that description, and the other fields
            // must keep whatever the user has typed. Anything else is an
            // outside refresh and reloads the form as before.
            if let saved = checklistSaveInFlight, newTask.userVisibleDescription == saved {
                checklistSaveInFlight = nil
                return
            }
            checklistSaveInFlight = nil
            title = newTask.title
            let newDescription = newTask.userVisibleDescription ?? ""
            descriptionText = newDescription
            dueDate = newTask.effectiveDueDate
            startDate = newTask.effectiveStartDate
            endDate = newTask.effectiveEndDate
            priority = newTask.priority
            selectedProjectId = newTask.projectId
            repeatInterval = newTask.repeatAfter ?? 0
            reminders = newTask.reminders ?? []
            descriptionEdit = newDescription.isEmpty ? DescriptionEditSession(stored: "") : nil
            estimateSeconds = newTask.estimatedSeconds
            percentDone = newTask.percentDone ?? 0
        }
    }

    /// Ticks or unticks one checklist item and saves the description straight
    /// away, the way the web app does. Only the description is sent; the
    /// rest of the form waits for Save.
    private func toggleChecklistItem(_ index: Int) {
        guard let updated = DescriptionChecklist.toggling(itemAt: index, in: descriptionText) else { return }
        descriptionText = updated
        checklistSaveInFlight = updated
        // The task's committed estimate, not the form's draft: the estimate
        // picker waits for Save like every other field.
        let committedEstimate = (appState.tasks.first(where: { $0.id == task.id }) ?? task).estimatedSeconds
        let composed = EstimateMarker.apply(committedEstimate, to: updated) ?? ""
        Task { @MainActor in
            let saved = await appState.updateTask(id: task.id, request: TaskUpdateRequest(description: composed))
            // The tick was shown before it was saved. If the server refused
            // it, put the boxes back the way Vikunja still has them, unless
            // the description has moved on since, and forget the in-flight
            // marker so the next outside refresh reloads the form. The task
            // in AppState is the authority, not the text this tap started
            // from: after two quick taps that both fail, the first tap's
            // text was never saved either (#204).
            if !saved {
                if checklistSaveInFlight == updated {
                    checklistSaveInFlight = nil
                }
                if descriptionText == updated {
                    descriptionText = (appState.tasks.first(where: { $0.id == task.id }) ?? task)
                        .userVisibleDescription ?? ""
                }
            }
        }
    }

    private func saveTask() {
        let current = descriptionEdit?.storedDescription ?? descriptionText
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
        Task {
            await appState.updateTask(id: task.id, request: request)
        }
    }
}
