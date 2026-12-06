import SwiftUI

/// A due date picker with an All day switch (#321). With the switch on the
/// picker shows the day only and saves it at 23:59, which the rest of the app
/// shows as a date with no time (see `AllDayDueDate`). Turning it off puts the
/// default due time back so there is a time to edit.
struct DueDatePicker: View {
    let title: String
    @Binding var date: Date

    /// Held as state rather than read from `date` on every render, so that
    /// scrolling the time wheel past 00:00 does not flip the picker into
    /// all-day mode and take the wheel away mid-scroll.
    @State private var isAllDay: Bool
    /// The last value this view wrote, to tell its own writes apart from a
    /// new date arriving from outside (a smart-parse result, a task loading).
    @State private var lastWritten: Date?

    init(title: String, date: Binding<Date>) {
        self.title = title
        _date = date
        _isAllDay = State(initialValue: AllDayDueDate.isAllDay(date.wrappedValue))
    }

    var body: some View {
        Toggle("All Day", isOn: Binding(
            get: { isAllDay },
            set: { allDay in
                withAnimation {
                    isAllDay = allDay
                    write(Self.converted(date, toAllDay: allDay))
                }
            }
        ))

        DatePicker(
            title,
            selection: Binding(
                get: { date },
                set: { write(isAllDay ? AllDayDueDate.on($0) : $0) }
            ),
            displayedComponents: isAllDay ? [.date] : [.date, .hourAndMinute]
        )
        .onChange(of: date) { _, newValue in
            guard newValue != lastWritten else { return }
            isAllDay = AllDayDueDate.isAllDay(newValue)
        }
    }

    private func write(_ newValue: Date) {
        lastWritten = newValue
        date = newValue
    }

    /// `date` moved to the time the switch implies, keeping its day.
    static func converted(
        _ date: Date,
        toAllDay allDay: Bool,
        calendar: Calendar = .current,
        defaults: UserDefaults = .standard
    ) -> Date {
        allDay
            ? AllDayDueDate.on(date, calendar: calendar)
            : DefaultDueTimePreference.applyTimed(to: date, calendar: calendar, defaults: defaults)
    }
}
