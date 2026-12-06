import Foundation

/// Stored values for the "Default due time" setting. The raw value encodes the
/// time of day as `hour * 100 + minute`, so 900 is 09:00, 1800 is 18:00, and
/// `endOfDay` (2359) is one minute before midnight, which mDone reads as an
/// all-day due date with no time (see `AllDayDueDate`, #321).
///
/// `current()` reads the key via `object(forKey:) as? Int`, so a missing key
/// becomes `nil` (not 0) and falls through to `defaultRawValue` — there is no
/// `.unset` sentinel because we never need to represent "user has not chosen
/// yet" in the type; the unset case is handled at read time.
enum DefaultDueTimePreference: Int, CaseIterable, Identifiable {
    case nineAM = 900
    case noon = 1200
    case fivePM = 1700
    case sixPM = 1800
    case ninePM = 2100
    case endOfDay = 2359

    static let storageKey = "defaultDueTime"

    /// Matches Vikunja's web frontend, which defaults same-day tasks to 18:00.
    static let defaultRawValue: Int = sixPM.rawValue

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .nineAM: String(localized: "9:00 AM")
        case .noon: String(localized: "12:00 PM")
        case .fivePM: String(localized: "5:00 PM")
        case .sixPM: String(localized: "6:00 PM")
        case .ninePM: String(localized: "9:00 PM")
        case .endOfDay: String(localized: "End of day (no time)")
        }
    }

    var hour: Int { rawValue / 100 }
    var minute: Int { rawValue % 100 }

    /// Reads the user's stored preference, falling back to `defaultRawValue`
    /// when nothing has been set or the stored value is unrecognised. The
    /// final `?? .sixPM` is a defensive belt-and-braces in case `defaultRawValue`
    /// itself ever drifts to a value not present in this enum.
    static func current(defaults: UserDefaults = .standard) -> DefaultDueTimePreference {
        let stored = defaults.object(forKey: storageKey) as? Int ?? defaultRawValue
        return DefaultDueTimePreference(rawValue: stored)
            ?? DefaultDueTimePreference(rawValue: defaultRawValue)
            ?? .sixPM
    }

    /// Returns `date` with its time component replaced by the user's chosen
    /// default time. Used when the UI needs to seed a due date that does not
    /// otherwise carry an explicit time-of-day (e.g. the inbox quick add).
    static func apply(
        to date: Date,
        calendar: Calendar = .current,
        defaults: UserDefaults = .standard
    ) -> Date {
        let preference = current(defaults: defaults)
        return calendar.date(
            bySettingHour: preference.hour,
            minute: preference.minute,
            second: 0,
            of: date
        ) ?? date
    }

    /// `date` at a specific time, for when the user turns All day off in the
    /// editor: the default due time, or 6:00 PM when the default is End of
    /// day, since that would put the task straight back to all-day.
    static func applyTimed(
        to date: Date,
        calendar: Calendar = .current,
        defaults: UserDefaults = .standard
    ) -> Date {
        let preference = current(defaults: defaults)
        let timed = preference == .endOfDay
            ? DefaultDueTimePreference(rawValue: defaultRawValue) ?? .sixPM
            : preference
        return calendar.date(
            bySettingHour: timed.hour,
            minute: timed.minute,
            second: 0,
            of: date
        ) ?? date
    }
}
