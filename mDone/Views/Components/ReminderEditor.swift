import SwiftUI

struct ReminderEditor: View {
    @Binding var reminders: [TaskReminder]
    @State private var showAddSheet = false
    @State private var customDate = Date()
    @State private var initialCustomDate = Date()
    @State private var showCustomPicker = false

    private enum PresetReminder: String, CaseIterable {
        case atDue = "At time of due date"
        case fiveMin = "5 minutes before"
        case fifteenMin = "15 minutes before"
        case thirtyMin = "30 minutes before"
        case oneHour = "1 hour before"
        case oneDay = "1 day before"

        var label: String {
            switch self {
            case .atDue: String(localized: "At time of due date")
            case .fiveMin: String(localized: "5 minutes before")
            case .fifteenMin: String(localized: "15 minutes before")
            case .thirtyMin: String(localized: "30 minutes before")
            case .oneHour: String(localized: "1 hour before")
            case .oneDay: String(localized: "1 day before")
            }
        }

        var relativePeriod: Int64 {
            switch self {
            case .atDue: 0
            case .fiveMin: -300
            case .fifteenMin: -900
            case .thirtyMin: -1800
            case .oneHour: -3600
            case .oneDay: -86400
            }
        }

        func toReminder() -> TaskReminder {
            TaskReminder(
                reminder: nil,
                relativePeriod: relativePeriod,
                relativeTo: "due_date"
            )
        }
    }

    var body: some View {
        ForEach(Array(reminders.enumerated()), id: \.offset) { _, reminder in
            HStack {
                Image(systemName: "bell")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(Self.displayText(for: reminder))
                Spacer()
            }
        }
        .onDelete { offsets in
            reminders.remove(atOffsets: offsets)
        }

        Button {
            showAddSheet = true
        } label: {
            Label("Add Reminder", systemImage: "plus.circle")
        }
        .confirmationDialog("Add Reminder", isPresented: $showAddSheet) {
            ForEach(PresetReminder.allCases, id: \.self) { preset in
                Button(preset.label) {
                    reminders.append(preset.toReminder())
                }
            }
            Button("Custom date...") {
                initialCustomDate = customDate
                showCustomPicker = true
            }
            Button("Cancel", role: .cancel) {}
        }
        .taskLinkSheet(isPresented: $showCustomPicker, dismissal: .byEditor) {
            NavigationStack {
                Form {
                    DatePicker(
                        "Reminder Date",
                        selection: $customDate,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                }
                .navigationTitle("Custom Reminder")
                #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                #endif
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { showCustomPicker = false }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Add") {
                                reminders.append(TaskReminder(
                                    reminder: customDate,
                                    relativePeriod: nil,
                                    relativeTo: nil
                                ))
                                showCustomPicker = false
                            }
                        }
                    }
            }
            .prepareForTaskLink(hasDraft: customDate != initialCustomDate)
            #if os(iOS)
            .presentationDetents([.medium])
            #endif
        }
    }

    static func displayText(for reminder: TaskReminder) -> String {
        if reminder.isRelative {
            let period = reminder.relativePeriod ?? 0
            if period == 0 {
                return String(localized: "At time of due date")
            }
            let absPeriod = abs(period)
            // Each of these is one key with a plural variation in the
            // catalog, so a language with more than two plural forms can
            // express them all.
            if absPeriod < 3600 {
                let minutes = absPeriod / 60
                return String(localized: "\(minutes) min before due")
            } else if absPeriod < 86400 {
                let hours = absPeriod / 3600
                return String(localized: "\(hours) hours before due")
            } else {
                let days = absPeriod / 86400
                return String(localized: "\(days) days before due")
            }
        } else if let date = reminder.reminder {
            return date.formatted(date: .abbreviated, time: .shortened)
        }
        return String(localized: "Reminder")
    }
}
