import XCTest
@testable import mDone

/// Which due dates count as all-day (#321). Vikunja has no all-day flag, so
/// mDone reads 00:00 and 23:59 as "no time" and every screen asks
/// `AllDayDueDate`, so they cannot disagree again.
final class AllDayDueDateTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        return calendar
    }()

    private func date(_ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
        calendar.date(from: DateComponents(
            year: 2026,
            month: 12,
            day: day,
            hour: hour,
            minute: minute,
            second: second
        ))!
    }

    func testMidnightAndEndOfDayAreAllDay() {
        XCTAssertTrue(AllDayDueDate.isAllDay(date(2, 0, 0), calendar: calendar))
        XCTAssertTrue(AllDayDueDate.isAllDay(date(2, 23, 59), calendar: calendar))
        XCTAssertTrue(AllDayDueDate.isAllDay(date(2, 23, 59, 59), calendar: calendar))
    }

    func testOtherTimesAreNotAllDay() {
        for (hour, minute) in [(0, 1), (9, 0), (12, 0), (18, 0), (23, 0), (23, 58)] {
            XCTAssertFalse(
                AllDayDueDate.isAllDay(date(2, hour, minute), calendar: calendar),
                "\(hour):\(minute) is a real time"
            )
        }
    }

    func testOnSavesTheSameDayAt2359() {
        XCTAssertEqual(AllDayDueDate.on(date(2, 9, 30), calendar: calendar), date(2, 23, 59))
        XCTAssertEqual(AllDayDueDate.on(date(2, 0, 0), calendar: calendar), date(2, 23, 59))
    }

    func testAllDayDeadlineIsTheNextMidnight() {
        XCTAssertEqual(AllDayDueDate.deadline(for: date(2, 23, 59), calendar: calendar), date(3, 0, 0))
        XCTAssertEqual(AllDayDueDate.deadline(for: date(2, 0, 0), calendar: calendar), date(3, 0, 0))
    }

    func testTimedDeadlineIsTheTimeItself() {
        XCTAssertEqual(AllDayDueDate.deadline(for: date(2, 18, 0), calendar: calendar), date(2, 18, 0))
    }

    // MARK: - The editor's All day switch

    private var defaults: UserDefaults {
        let defaults = UserDefaults(suiteName: "AllDayDueDateTests")!
        defaults.removePersistentDomain(forName: "AllDayDueDateTests")
        return defaults
    }

    func testSwitchingOnKeepsTheDayAndSaves2359() {
        let result = DueDatePicker.converted(date(2, 14, 15), toAllDay: true, calendar: calendar, defaults: defaults)
        XCTAssertEqual(result, date(2, 23, 59))
    }

    func testSwitchingOffKeepsTheDayAndUsesTheDefaultTime() {
        let result = DueDatePicker.converted(date(2, 23, 59), toAllDay: false, calendar: calendar, defaults: defaults)
        XCTAssertEqual(result, date(2, 18, 0))
        XCTAssertFalse(AllDayDueDate.isAllDay(result, calendar: calendar))
    }
}
