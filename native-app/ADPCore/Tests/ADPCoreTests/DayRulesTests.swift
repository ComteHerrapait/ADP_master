// DayRulesTests — the app-side rules in DayRules.swift (ring, menu bar, end of
// day, notifications, strict parsing, punch date) and the widget snapshot
// builder. Fixtures: Europe/Paris, target 444 min, lunch 45 min, 11:30–14:15.

import XCTest
@testable import ADPCore

final class DayRulesTests: XCTestCase {

    /// Hand-built day for rules that only read a few fields.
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
        XCTAssertEqual(ring.label, "-3h 12m")
    }

    func testRingOvertime() {
        let ring = DayCore.ringProgress(worked: 470, target: 444, remaining: 0)
        XCTAssertEqual(ring.fraction, 1)
        XCTAssertTrue(ring.done)
        XCTAssertEqual(ring.label, "+0h 26m")
    }

    func testRingZeroTargetReadsFull() {
        let ring = DayCore.ringProgress(worked: 0, target: 0, remaining: 0)
        XCTAssertEqual(ring.fraction, 1)
        XCTAssertTrue(ring.done)
        XCTAssertEqual(ring.label, "+0h 00m")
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

    func testMenuBarLabel() {
        XCTAssertEqual(DayCore.menuBarLabel(valid: nil, day: nil), "…")
        XCTAssertEqual(DayCore.menuBarLabel(valid: false, day: day(worked: 0, remaining: 444)), "!")
        XCTAssertEqual(DayCore.menuBarLabel(valid: true, day: nil), "!")
        XCTAssertEqual(DayCore.menuBarLabel(valid: true, day: day(worked: 450, remaining: 0)), "OK")
        XCTAssertEqual(DayCore.menuBarLabel(valid: true, day: day(worked: 259, remaining: 185)), "3h05")
        XCTAssertEqual(DayCore.menuBarLabel(valid: true, day: day(worked: 399, remaining: 45)), "45m")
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
        // Same (machine time zone) conversion the rule uses.
        XCTAssertEqual(DayCore.endOfDayMinutes(day), DayCore.toMinutes(iso: last))
    }

    func testEndOfDayNoPunchIsNil() {
        let day = Fixtures.day([], now: "2026-11-02T09:30:00+01:00")
        XCTAssertNil(DayCore.endOfDayMinutes(day))
    }

    // MARK: - Notifications

    private func due(
        _ day: DayResult,
        now: Int = 900,
        notify: Bool = true,
        lunch: Bool = true
    ) -> (target: Bool, lunch: Bool) {
        DayCore.dueNotifications(
            day: day, nowMinutes: now, notifyEnabled: notify,
            lunchReminderEnabled: lunch, lunchWindowEnd: "14:15"
        )
    }

    /// Clocked in since 08:00 with a 45 min lunch, past the target at 17:00.
    private var openDoneDay: DayResult {
        Fixtures.day(
            ["2026-11-02T08:00:00+01:00", "2026-11-02T12:00:00+01:00", "2026-11-02T12:45:00+01:00"],
            now: "2026-11-02T17:00:00+01:00"
        )
    }

    func testTargetNotificationDue() {
        XCTAssertTrue(openDoneDay.open)
        XCTAssertEqual(openDoneDay.remaining, 0)
        XCTAssertTrue(due(openDoneDay).target)
    }

    func testTargetNotificationDisabled() {
        XCTAssertFalse(due(openDoneDay, notify: false).target)
    }

    func testTargetNotificationNotOpen() {
        let closed = Fixtures.day(
            ["2026-11-02T08:00:00+01:00", "2026-11-02T12:00:00+01:00",
             "2026-11-02T12:45:00+01:00", "2026-11-02T16:30:00+01:00"],
            now: "2026-11-02T17:00:00+01:00"
        )
        XCTAssertEqual(closed.remaining, 0)
        XCTAssertFalse(due(closed).target)
    }

    /// Clocked in since 09:00, no break punched.
    private var noBreakDay: DayResult {
        Fixtures.day(["2026-11-02T09:00:00+01:00"], now: "2026-11-02T15:00:00+01:00")
    }

    func testLunchReminderAtWindowEndPlus30() {
        XCTAssertTrue(due(noBreakDay, now: 885).lunch)  // 14:45
        XCTAssertFalse(due(noBreakDay, now: 884).lunch) // 14:44
    }

    func testLunchReminderDisabled() {
        XCTAssertFalse(due(noBreakDay, now: 885, lunch: false).lunch)
    }

    func testLunchReminderNotWhenLunchDetected() {
        XCTAssertNotNil(openDoneDay.lunchDetected)
        XCTAssertFalse(due(openDoneDay, now: 1000).lunch)
    }

    func testLunchReminderNotWhenStartedAfterWindow() {
        let day = Fixtures.day(["2026-11-02T14:00:00+01:00"], now: "2026-11-02T15:00:00+01:00")
        XCTAssertFalse(day.startedBeforeLunch)
        XCTAssertFalse(due(day, now: 1000).lunch)
    }

    func testNoNotificationWhenTodayEmpty() {
        let empty = day(worked: 500, remaining: 0, today: "")
        let result = due(empty, now: 1000)
        XCTAssertFalse(result.target)
        XCTAssertFalse(result.lunch)
        // Same day with a key: both due (proves the empty key is the only gate).
        let keyed = due(day(worked: 500, remaining: 0), now: 1000)
        XCTAssertTrue(keyed.target)
        XCTAssertTrue(keyed.lunch)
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

    func testLunchWindow() {
        let valid = DayCore.lunchWindow(start: "11:30", end: "14:15")
        XCTAssertEqual(valid?.start, "11:30")
        XCTAssertEqual(valid?.end, "14:15")
        let reformatted = DayCore.lunchWindow(start: "9:30", end: "14:15")
        XCTAssertEqual(reformatted?.start, "09:30")
        XCTAssertEqual(reformatted?.end, "14:15")
        XCTAssertNil(DayCore.lunchWindow(start: "12:00", end: "12:00"))
        XCTAssertNil(DayCore.lunchWindow(start: "14:15", end: "11:30"))
        XCTAssertNil(DayCore.lunchWindow(start: "abc", end: "14:15"))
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

    // MARK: - Widget snapshot builder

    func testSnapshotWithoutDayUsesFallbackTarget() {
        let snapshot = WidgetSnapshot(lang: "en", valid: false, day: nil, fallbackTarget: 444)
        XCTAssertEqual(snapshot, WidgetSnapshot(
            lang: "en", valid: false, worked: 0, remaining: 0, target: 444,
            nextAction: "in", lastPunchTime: nil
        ))
    }

    func testSnapshotFromDay() {
        let day = Fixtures.day(
            ["2026-11-02T09:00:00+01:00", "2026-11-02T12:00:00+01:00"],
            now: "2026-11-02T13:00:00+01:00"
        )
        let snapshot = WidgetSnapshot(lang: "fr", valid: true, day: day, fallbackTarget: 1)
        XCTAssertEqual(snapshot, WidgetSnapshot(
            lang: "fr", valid: true, worked: 180, remaining: 264, target: 444,
            nextAction: "in", lastPunchTime: "12:00"
        ))
    }

    func testSnapshotCodableRoundTrip() throws {
        let snapshot = WidgetSnapshot(
            lang: "fr", valid: true, worked: 252, remaining: 192, target: 444,
            nextAction: "out", lastPunchTime: "12:45"
        )
        let decoded = try JSONDecoder().decode(WidgetSnapshot.self, from: JSONEncoder().encode(snapshot))
        XCTAssertEqual(decoded, snapshot)
    }

    func testLoggedOutSnapshot() {
        XCTAssertFalse(WidgetSnapshot.loggedOut.valid)
        XCTAssertEqual(WidgetSnapshot.loggedOut.lang, "fr")
        XCTAssertNil(WidgetSnapshot.loggedOut.lastPunchTime)
    }
}
