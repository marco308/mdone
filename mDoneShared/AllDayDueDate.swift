import Foundation

/// Vikunja has no all-day flag: a due date is always a full timestamp. mDone
/// reads two times of day as "no time set" and shows those tasks with a date
/// only (#321):
///
/// - 00:00, what a task gets when it is given a day and nothing else, on the
///   web and in older mDone builds.
/// - 23:59, what the "End of day" default due time and the All day switch in
///   the task editor save. This is the one mDone writes, because the server
///   and other clients see a deadline at the end of the day rather than one
///   that has already passed by breakfast (#81).
///
/// Every check of whether a due date carries a time goes through here, so the
/// task list, the overdue rules, the filters and the widgets cannot disagree.
enum AllDayDueDate {
    /// Whether `date` is one of the two all-day times of day.
    static func isAllDay(_ date: Date, calendar: Calendar = .current) -> Bool {
        let components = calendar.dateComponents([.hour, .minute], from: date)
        let hour = components.hour ?? 0
        let minute = components.minute ?? 0
        return (hour == 0 && minute == 0) || (hour == 23 && minute == 59)
    }

    /// The all-day due date mDone saves for the day `date` falls on: 23:59.
    static func on(_ date: Date, calendar: Calendar = .current) -> Date {
        calendar.date(bySettingHour: 23, minute: 59, second: 0, of: date) ?? date
    }

    /// When a task due at `date` stops being on time. An all-day task is on
    /// time for the whole of its day, so its deadline is the next midnight;
    /// a timed task's deadline is the time itself.
    static func deadline(for date: Date, calendar: Calendar = .current) -> Date {
        guard isAllDay(date, calendar: calendar) else { return date }
        let start = calendar.startOfDay(for: date)
        return calendar.date(byAdding: .day, value: 1, to: start) ?? date
    }
}
