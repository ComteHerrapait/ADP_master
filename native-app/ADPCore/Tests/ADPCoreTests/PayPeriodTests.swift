// PayPeriodTests — the 28-day pay period in PayPeriod.swift.
// Fixtures use Europe/Paris. Friday 4 December 2026 is a known period end.

import XCTest
@testable import ADPCore

final class PayPeriodTests: XCTestCase {

    /// Fixed Europe/Paris calendar.
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris") ?? .gmt
        return calendar
    }

    /// A date at the given wall time, in the fixed calendar.
    private func date(
        _ year: Int, _ month: Int, _ day: Int,
        hour: Int = 12, minute: Int = 0
    ) throws -> Date {
        try XCTUnwrap(calendar.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute
        )))
    }

    /// A day at start of day, in the fixed calendar.
    private func startOfDay(_ year: Int, _ month: Int, _ day: Int) throws -> Date {
        calendar.startOfDay(for: try date(year, month, day))
    }

    // MARK: - Around the anchor

    /// The anchor day is a period end: 0 days left.
    func testAnchorDayHasNoDaysLeft() throws {
        let now = try date(2026, 12, 4)
        XCTAssertEqual(PayPeriod.daysRemaining(now: now, calendar: calendar), 0)
        XCTAssertEqual(PayPeriod.endDate(now: now, calendar: calendar),
                       try startOfDay(2026, 12, 4))
    }

    /// Thursday 3 December 2026 is the last day of the period.
    func testDayBeforeAnchorHasOneDayLeft() throws {
        let now = try date(2026, 12, 3)
        XCTAssertEqual(PayPeriod.daysRemaining(now: now, calendar: calendar), 1)
        XCTAssertEqual(PayPeriod.endDate(now: now, calendar: calendar),
                       try startOfDay(2026, 12, 4))
    }

    /// Saturday 5 December 2026 opens the next period of 28 days.
    func testDayAfterAnchorStartsNewPeriod() throws {
        let now = try date(2026, 12, 5)
        XCTAssertEqual(PayPeriod.daysRemaining(now: now, calendar: calendar), 27)
        XCTAssertEqual(PayPeriod.endDate(now: now, calendar: calendar),
                       try startOfDay(2027, 1, 1))
    }

    // MARK: - Before the anchor

    /// Friday 6 November 2026 is 28 days before the anchor: another period end.
    func testPreviousAnchorIsAPeriodEnd() throws {
        let now = try date(2026, 11, 6)
        XCTAssertEqual(PayPeriod.daysRemaining(now: now, calendar: calendar), 0)
        XCTAssertEqual(PayPeriod.endDate(now: now, calendar: calendar),
                       try startOfDay(2026, 11, 6))
    }

    /// Thursday 26 November 2026 is 8 days before the anchor.
    /// The previous period ends on Friday 6 November, not on Friday 27 November.
    func testDateBeforeAnchorComputesDaysLeft() throws {
        let now = try date(2026, 11, 26)
        XCTAssertEqual(PayPeriod.daysRemaining(now: now, calendar: calendar), 8)
        XCTAssertEqual(PayPeriod.endDate(now: now, calendar: calendar),
                       try startOfDay(2026, 12, 4))
    }

    // MARK: - Granularity

    /// The count uses calendar days, not hours.
    func testTimeOfDayDoesNotChangeTheAnswer() throws {
        let early = try date(2026, 12, 15, hour: 0, minute: 1)
        let late = try date(2026, 12, 15, hour: 23, minute: 59)

        XCTAssertEqual(PayPeriod.daysRemaining(now: early, calendar: calendar), 17)
        XCTAssertEqual(PayPeriod.daysRemaining(now: early, calendar: calendar),
                       PayPeriod.daysRemaining(now: late, calendar: calendar))
        XCTAssertEqual(PayPeriod.endDate(now: early, calendar: calendar),
                       PayPeriod.endDate(now: late, calendar: calendar))
    }

    // MARK: - Cycle

    /// Every day of two cycles ends on a Friday, 0 to 27 days later.
    func testEveryDayOfTwoCyclesStaysOnFridayWithinOneCycle() throws {
        let start = try startOfDay(2026, 11, 1)

        for offset in 0..<(PayPeriod.cycleDays * 2) {
            let now = try XCTUnwrap(calendar.date(byAdding: .day, value: offset, to: start))
            let end = PayPeriod.endDate(now: now, calendar: calendar)
            let days = PayPeriod.daysRemaining(now: now, calendar: calendar)

            XCTAssertEqual(calendar.component(.weekday, from: end), 6,
                           "day \(offset) must end on a Friday")
            XCTAssertTrue((0...27).contains(days), "day \(offset) has \(days) days left")
            XCTAssertEqual(days, calendar.dateComponents(
                [.day], from: calendar.startOfDay(for: now), to: end
            ).day)
        }
    }

    /// A far future date still lands on a Friday inside one cycle.
    func testFarFutureEndIsAFridayInsideTheCycle() throws {
        let now = try date(2027, 6, 15, hour: 9, minute: 30)
        let end = PayPeriod.endDate(now: now, calendar: calendar)
        let days = PayPeriod.daysRemaining(now: now, calendar: calendar)
        let limit = try XCTUnwrap(calendar.date(
            byAdding: .day, value: PayPeriod.cycleDays, to: calendar.startOfDay(for: now)
        ))

        XCTAssertEqual(calendar.component(.weekday, from: end), 6)
        XCTAssertTrue((0...27).contains(days))
        XCTAssertGreaterThanOrEqual(end, calendar.startOfDay(for: now))
        XCTAssertLessThan(end, limit)
    }
}
