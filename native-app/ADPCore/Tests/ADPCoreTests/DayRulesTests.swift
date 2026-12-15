// DayRulesTests — the app-side rules in DayRules.swift: ring, menu bar, end of
// day, timeline, lunch return, notifications, strict parsing and punch date.
// Fixtures use Europe/Paris, a 444 min target, a 45 min lunch and 11:30–14:15.

import XCTest
@testable import ADPCore

final class DayRulesTests: XCTestCase {

    /// Hand-built day for rules that read only a few fields.
    private func day(
        worked: Int,
        remaining: Int,
        target: Int = 444,
        today: String = "2026-11-02",
        open: Bool = true
    ) -> DayResult {
        DayResult(
            today: today, entries: [], count: 1, worked: worked, remaining: remaining,
            target: target, lunchDetected: nil, lunchGapIndex: nil, lunchAdjust: 0,
            open: open, openStart: nil, nextAction: "out", suggestedClockOut: nil,
            startedBeforeLunch: true
        )
    }

    // MARK: - Ring

    func testRingRemaining() {
        let ring = DayCore.ringProgress(worked: 252, target: 444, remaining: 192)
        XCTAssertEqual(ring.fraction, 252.0 / 444.0, accuracy: 1e-9)
        XCTAssertFalse(ring.done)
    }

    func testRingOvertime() {
        let ring = DayCore.ringProgress(worked: 470, target: 444, remaining: 0)
        XCTAssertEqual(ring.fraction, 1)
        XCTAssertTrue(ring.done)
    }

    func testRingZeroTargetReadsFull() {
        let ring = DayCore.ringProgress(worked: 0, target: 0, remaining: 0)
        XCTAssertEqual(ring.fraction, 1)
        XCTAssertTrue(ring.done)
    }

    func testRingClampsAboveTarget() {
        XCTAssertEqual(DayCore.ringProgress(worked: 900, target: 444, remaining: 0).fraction, 1)
        XCTAssertEqual(DayCore.ringProgress(worked: 0, target: 444, remaining: 444).fraction, 0)
    }

    // MARK: - Menu bar

    func testMenuBarStatusThresholds() {
        XCTAssertEqual(DayCore.menuBarStatus(valid: true, day: day(worked: 428, remaining: 16)), .grinding)
        XCTAssertEqual(DayCore.menuBarStatus(valid: true, day: day(worked: 429, remaining: 15)), .okay)
        XCTAssertEqual(DayCore.menuBarStatus(valid: true, day: day(worked: 458, remaining: 0)), .okay)
        XCTAssertEqual(DayCore.menuBarStatus(valid: true, day: day(worked: 459, remaining: 0)), .overtime)
    }

    func testMenuBarStatusInvalidOrNoDay() {
        XCTAssertEqual(DayCore.menuBarStatus(valid: false, day: day(worked: 0, remaining: 444)), .none)
        XCTAssertEqual(DayCore.menuBarStatus(valid: true, day: nil), .none)
    }

    func testMenuBarStatusOutage() {
        // An outage overrides an invalid session and a stale day.
        XCTAssertEqual(DayCore.menuBarStatus(valid: false, day: nil, down: true), .down)
        XCTAssertEqual(
            DayCore.menuBarStatus(valid: true, day: day(worked: 120, remaining: 324), down: true),
            .down
        )
        XCTAssertEqual(
            DayCore.menuBarLabel(valid: false, day: nil, down: true),
            "ADP"
        )
        XCTAssertEqual(
            DayCore.menuBarLabel(valid: nil, day: nil, down: true),
            "ADP"
        )
        XCTAssertEqual(
            DayCore.menuBarLabel(valid: true, day: day(worked: 120, remaining: 324), down: true),
            "ADP"
        )
    }

    func testMenuBarLabel() {
        XCTAssertEqual(DayCore.menuBarLabel(valid: nil, day: nil), "…")
        XCTAssertEqual(DayCore.menuBarLabel(valid: false, day: day(worked: 0, remaining: 444)), "!")
        XCTAssertEqual(DayCore.menuBarLabel(valid: true, day: nil), "!")
        XCTAssertEqual(DayCore.menuBarLabel(valid: true, day: day(worked: 444, remaining: 0)), "OK")
        XCTAssertEqual(DayCore.menuBarLabel(valid: true, day: day(worked: 259, remaining: 185)), "3h05")
        XCTAssertEqual(DayCore.menuBarLabel(valid: true, day: day(worked: 399, remaining: 45)), "45m")
    }

    func testMenuBarLabelOvertime() {
        XCTAssertEqual(DayCore.menuBarLabel(valid: true, day: day(worked: 450, remaining: 0)), "+6m")
        XCTAssertEqual(DayCore.menuBarLabel(valid: true, day: day(worked: 504, remaining: 0)), "+1h00")
    }

    func testMenuBarLabelInvalidAndOutageUnchanged() {
        XCTAssertEqual(DayCore.menuBarLabel(valid: nil, day: nil, down: true), "ADP")
        XCTAssertEqual(DayCore.menuBarLabel(valid: false, day: nil, down: true), "ADP")
        XCTAssertEqual(
            DayCore.menuBarLabel(valid: true, day: day(worked: 504, remaining: 0), down: true),
            "ADP"
        )
        XCTAssertEqual(
            DayCore.menuBarLabel(valid: false, day: day(worked: 504, remaining: 0)),
            "!"
        )
        XCTAssertEqual(DayCore.menuBarLabel(valid: true, day: nil), "!")
    }

    func testMenuBarDone() {
        let done = day(worked: 444, remaining: 0)
        let overtime = day(worked: 450, remaining: 0)
        let notDone = day(worked: 259, remaining: 185)
        XCTAssertTrue(DayCore.menuBarDone(valid: true, day: done))
        XCTAssertTrue(DayCore.menuBarDone(valid: true, day: overtime))
        XCTAssertFalse(DayCore.menuBarDone(valid: true, day: notDone))
        XCTAssertFalse(DayCore.menuBarDone(valid: false, day: done))
        XCTAssertFalse(DayCore.menuBarDone(valid: nil, day: done))
        XCTAssertFalse(DayCore.menuBarDone(valid: true, day: done, down: true))
        XCTAssertFalse(DayCore.menuBarDone(valid: true, day: nil))
        XCTAssertFalse(DayCore.menuBarDone(valid: nil, day: nil))
    }

    // MARK: - End of day

    func testEndOfDayOpenShortOfTargetIsSuggestion() {
        let day = Fixtures.day(["2026-11-02T09:00:00+01:00"], now: "2026-11-02T09:30:00+01:00")
        XCTAssertEqual(DayCore.endOfDayMinutes(day), 1029) // 17:09
    }

    func testEndOfDayDoneIsLastPunch() {
        let last = "2026-11-02T16:30:00+01:00"
        let day = Fixtures.day(
            ["2026-11-02T08:00:00+01:00", "2026-11-02T12:00:00+01:00",
             "2026-11-02T12:45:00+01:00", last],
            now: "2026-11-02T17:00:00+01:00"
        )
        XCTAssertEqual(day.remaining, 0)
        // Use the same machine-time-zone conversion as the rule.
        XCTAssertEqual(DayCore.endOfDayMinutes(day), DayCore.toMinutes(iso: last))
    }

    func testEndOfDayNoPunchIsNil() {
        let day = Fixtures.day([], now: "2026-11-02T09:30:00+01:00")
        XCTAssertNil(DayCore.endOfDayMinutes(day))
    }

    // MARK: - Timeline

    /// Reads an ISO punch like the default `DayCore` helpers: the embedded
    /// offset, then the hour in the machine time zone. Expectations therefore
    /// hold in any time zone, as in `testEndOfDayDoneIsLastPunch`.
    private func isoMinutes(_ iso: String) -> Int {
        DayCore.toMinutes(iso: iso)
    }

    func testTimelineEndEmptyDayIsNil() {
        let now = "2026-11-02T09:30:00+01:00"
        let day = Fixtures.day([], now: now)
        XCTAssertNil(DayCore.timelineEndMinutes(day, nowMinutes: isoMinutes(now)))
    }

    func testTimelineEndClosedDayIsLastPunch() {
        let last = "2026-11-02T17:30:00+01:00"
        let day = Fixtures.day(
            ["2026-11-02T09:00:00+01:00", last],
            now: "2026-11-02T18:00:00+01:00"
        )
        let now = isoMinutes("2026-11-02T18:00:00+01:00")
        XCTAssertFalse(day.open)
        XCTAssertEqual(day.entries.last?.time, "17:30")
        // 17:30 = 1050 on a Europe/Paris host.
        XCTAssertEqual(DayCore.timelineEndMinutes(day, nowMinutes: now), isoMinutes(last))
        XCTAssertLessThan(DayCore.timelineEndMinutes(day, nowMinutes: now) ?? 0, now)
    }

    func testTimelineEndOpenDayUsesSuggestion() {
        let now = "2026-11-02T09:30:00+01:00"
        let day = Fixtures.day(["2026-11-02T09:00:00+01:00"], now: now)
        let end = DayCore.timelineEndMinutes(day, nowMinutes: isoMinutes(now))
        XCTAssertEqual(end, day.suggestedClockOut)
        XCTAssertGreaterThan(end ?? 0, isoMinutes(now))
    }

    func testTimelineEndOpenTargetReachedEndsAtNow() {
        let now = "2026-11-02T17:45:00+01:00"
        let day = Fixtures.day(
            ["2026-11-02T09:00:00+01:00",
             "2026-11-02T12:00:00+01:00",
             "2026-11-02T12:45:00+01:00"],
            now: now
        )
        XCTAssertTrue(day.open)
        XCTAssertEqual(day.remaining, 0)
        XCTAssertNil(day.suggestedClockOut)
        XCTAssertEqual(DayCore.timelineEndMinutes(day, nowMinutes: isoMinutes(now)), isoMinutes(now))
        XCTAssertGreaterThan(isoMinutes(now), isoMinutes("2026-11-02T12:45:00+01:00"))
    }

    func testTimelineEndOpenSinglePunchIsSuggestionNotPunch() {
        let punch = "2026-11-02T08:30:00+01:00"
        let now = "2026-11-02T09:00:00+01:00"
        let day = Fixtures.day([punch], now: now)
        let end = DayCore.timelineEndMinutes(day, nowMinutes: isoMinutes(now))
        XCTAssertEqual(end, day.suggestedClockOut)
        XCTAssertNotEqual(end, isoMinutes(punch))
        XCTAssertGreaterThan(end ?? 0, isoMinutes(now))
    }

    // MARK: - Lunch return

    func testLunchReturnAfterWindowClockOut() {
        let last = "2026-11-02T12:30:00+01:00"
        let day = Fixtures.day(
            ["2026-11-02T09:00:00+01:00", last],
            now: "2026-11-02T13:00:00+01:00"
        )
        XCTAssertFalse(day.open)
        XCTAssertEqual(day.entries.map(\.time), ["09:00", "12:30"])
        // 12:30 + 45 = 13:15 (795 on a Europe/Paris host).
        XCTAssertEqual(
            DayCore.lunchReturnMinutes(day, lunchMinutes: 45),
            DayCore.wrapMinutes(isoMinutes(last) + 45)
        )
    }

    func testLunchReturnOutsideWindowIsNil() {
        let day = Fixtures.day(
            ["2026-11-02T09:00:00+01:00", "2026-11-02T10:00:00+01:00"],
            now: "2026-11-02T10:30:00+01:00"
        )
        XCTAssertNil(DayCore.lunchReturnMinutes(day, lunchMinutes: 45))
    }

    func testLunchReturnOpenDayIsNil() {
        let day = Fixtures.day(
            ["2026-11-02T09:00:00+01:00"],
            now: "2026-11-02T09:30:00+01:00"
        )
        XCTAssertTrue(day.open)
        XCTAssertNil(DayCore.lunchReturnMinutes(day, lunchMinutes: 45))
    }

    func testLunchReturnSinglePunchIsNil() {
        let day = Fixtures.day(
            ["2026-11-02T12:30:00+01:00"],
            now: "2026-11-02T13:00:00+01:00"
        )
        XCTAssertNil(DayCore.lunchReturnMinutes(day, lunchMinutes: 45))
    }

    func testLunchReturnZeroLunchIsNil() {
        let day = Fixtures.day(
            ["2026-11-02T09:00:00+01:00", "2026-11-02T12:30:00+01:00"],
            now: "2026-11-02T13:00:00+01:00"
        )
        XCTAssertNil(DayCore.lunchReturnMinutes(day, lunchMinutes: 0))
    }

    func testLunchReturnLateWindowClockOut() {
        let last = "2026-11-02T14:00:00+01:00"
        let day = Fixtures.day(
            ["2026-11-02T09:00:00+01:00", last],
            now: "2026-11-02T14:30:00+01:00"
        )
        // 14:00 + 45 = 14:45 (885 on a Europe/Paris host).
        XCTAssertEqual(
            DayCore.lunchReturnMinutes(day, lunchMinutes: 45),
            DayCore.wrapMinutes(isoMinutes(last) + 45)
        )
    }

    func testLunchReturnStartedAfterWindowEndIsNil() {
        let day = Fixtures.day(
            ["2026-11-02T15:00:00+01:00", "2026-11-02T15:30:00+01:00"],
            now: "2026-11-02T16:00:00+01:00"
        )
        XCTAssertFalse(day.startedBeforeLunch)
        XCTAssertNil(DayCore.lunchReturnMinutes(day, lunchMinutes: 45))
    }

    func testLunchReturnWithLargeLunchCrossesMidnight() {
        let last = "2026-11-02T14:15:00+01:00"
        let day = Fixtures.day(
            ["2026-11-02T09:00:00+01:00", last],
            now: "2026-11-02T14:30:00+01:00"
        )
        // 14:15 + 600 = 1455 → 00:15 (15) on a Europe/Paris host, wrapped
        // through the clock on hosts where the parsed local time lands earlier.
        XCTAssertEqual(
            DayCore.lunchReturnMinutes(day, lunchMinutes: 600),
            DayCore.wrapMinutes(isoMinutes(last) + 600)
        )
    }

    // MARK: - Notifications

    private func due(_ day: DayResult, notify: Bool = true) -> Bool {
        DayCore.dueNotifications(day: day, notifyEnabled: notify)
    }

    /// Clocked in since 08:00 with a 45 min lunch. The day passes the target at 17:00.
    private var openDoneDay: DayResult {
        Fixtures.day(
            ["2026-11-02T08:00:00+01:00", "2026-11-02T12:00:00+01:00", "2026-11-02T12:45:00+01:00"],
            now: "2026-11-02T17:00:00+01:00"
        )
    }

    func testTargetNotificationDue() {
        XCTAssertTrue(openDoneDay.open)
        XCTAssertEqual(openDoneDay.remaining, 0)
        XCTAssertTrue(due(openDoneDay))
    }

    func testTargetNotificationDisabled() {
        XCTAssertFalse(due(openDoneDay, notify: false))
    }

    func testTargetNotificationNotOpen() {
        let closed = Fixtures.day(
            ["2026-11-02T08:00:00+01:00", "2026-11-02T12:00:00+01:00",
             "2026-11-02T12:45:00+01:00", "2026-11-02T16:30:00+01:00"],
            now: "2026-11-02T17:00:00+01:00"
        )
        XCTAssertEqual(closed.remaining, 0)
        XCTAssertFalse(due(closed))
    }

    func testTargetNotificationNotBeforeTarget() {
        let early = Fixtures.day(["2026-11-02T09:00:00+01:00"], now: "2026-11-02T10:00:00+01:00")
        XCTAssertGreaterThan(early.remaining, 0)
        XCTAssertFalse(due(early))
    }

    func testNoNotificationWhenTodayEmpty() {
        XCTAssertFalse(due(day(worked: 500, remaining: 0, today: "")))
        // The same day with a key is due. This proves the empty key is the only gate.
        XCTAssertTrue(due(day(worked: 500, remaining: 0)))
    }

    // MARK: - Strict "HH:MM"

    func testParseStrictHHMM() {
        XCTAssertEqual(DayCore.parseStrictHHMM("9:05"), 545)
        XCTAssertEqual(DayCore.parseStrictHHMM("09:05"), 545)
        XCTAssertEqual(DayCore.parseStrictHHMM(" 09:05 "), 545)
        XCTAssertEqual(DayCore.parseStrictHHMM("23:59"), 1439)
        XCTAssertNil(DayCore.parseStrictHHMM("24:00"))
        XCTAssertNil(DayCore.parseStrictHHMM("12:60"))
        XCTAssertNil(DayCore.parseStrictHHMM("9:5"))
        XCTAssertNil(DayCore.parseStrictHHMM("123:00"))
        XCTAssertNil(DayCore.parseStrictHHMM("abc"))
        XCTAssertNil(DayCore.parseStrictHHMM(""))
    }

    // MARK: - Punch date

    func testComposeDateZeroesSeconds() {
        let date = DayCore.composeDate(
            minutes: 545,
            now: Fixtures.date("2026-11-02T15:42:37+01:00"),
            calendar: Fixtures.calendar,
            timeZone: Fixtures.paris
        )
        XCTAssertEqual(date, Fixtures.date("2026-11-02T09:05:00+01:00"))
    }

    func testComposeDateOutOfRange() {
        let now = Fixtures.date("2026-11-02T15:42:37+01:00")
        XCTAssertNil(DayCore.composeDate(minutes: -1, now: now, calendar: Fixtures.calendar, timeZone: Fixtures.paris))
        XCTAssertNil(DayCore.composeDate(minutes: 1440, now: now, calendar: Fixtures.calendar, timeZone: Fixtures.paris))
    }
}
