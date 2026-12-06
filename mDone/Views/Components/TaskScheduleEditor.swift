import SwiftUI

struct TaskScheduleEditor: View {
    @Binding var dueDate: Date?
    @Binding var startDate: Date?
    @Binding var endDate: Date?

    static func isValid(startDate: Date?, endDate: Date?) -> Bool {
        guard let startDate, let endDate else { return true }
        return startDate <= endDate
    }

    private var isValid: Bool {
        Self.isValid(startDate: startDate, endDate: endDate)
    }

    var body: some View {
        Section("Schedule") {
            // A new due date starts at the default due time, like every other
            // way of adding one, rather than at whatever minute it is now.
            optionalDateRow(
                title: String(localized: "Due Date"),
                date: $dueDate,
                allDaySwitch: true,
                defaultValue: { DefaultDueTimePreference.apply(to: Date()) }
            )
            optionalDateRow(
                title: String(localized: "Start Date"),
                date: $startDate,
                defaultValue: { endDate ?? Date() }
            )
            optionalDateRow(
                title: String(localized: "End Date"),
                date: $endDate,
                defaultValue: { startDate ?? Date() }
            )

            if !isValid {
                Label("Start date must not be after end date.", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .accessibilityLabel("Invalid date range. Start date must not be after end date.")
            }
        }
    }

    @ViewBuilder
    private func optionalDateRow(
        title: String,
        date: Binding<Date?>,
        allDaySwitch: Bool = false,
        defaultValue: @escaping () -> Date
    ) -> some View {
        Toggle(
            title,
            isOn: Binding(
                get: { date.wrappedValue != nil },
                set: { enabled in
                    withAnimation {
                        date.wrappedValue = enabled ? (date.wrappedValue ?? defaultValue()) : nil
                    }
                }
            )
        )

        if date.wrappedValue != nil {
            let selection = Binding(
                get: { date.wrappedValue ?? defaultValue() },
                set: { date.wrappedValue = $0 }
            )
            if allDaySwitch {
                DueDatePicker(title: title, date: selection)
            } else {
                DatePicker(title, selection: selection, displayedComponents: [.date, .hourAndMinute])
            }
        }
    }
}
