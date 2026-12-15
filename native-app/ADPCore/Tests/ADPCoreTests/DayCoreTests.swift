// DayCoreTests — the business rules and their edge cases, one scenario per
// test. Defaults: target 444 min, lunch 45 min, window 11:30–14:15, time zone
// Europe/Paris.

import XCTest
@testable import ADPCore

final class DayCoreTests: XCTestCase {

    // 1. Normal day: full lunch inside the window.
    func testNormalDay() {
        let day = Fixtures.day(
            ["2026-11-02T09:00:00+01:00",
             "2026-11-02T12:00:00+01:00",
             "2026-11-02T12:45:00+01:00",
             "2026-11-02T17:00:00+01:00"],
            now: "2026-11-02T17:30:00+01:00"
        )
        XCTAssertEqual(day.today, "2026-11-02")
        XCTAssertEqual(day.count, 4)
        XCTAssertEqual(day.worked, 435)
        XCTAssertEqual(day.remaining, 9)
        XCTAssertEqual(day.lunchDetected, 45)
        XCTAssertEqual(day.lunchGapIndex, 1)
        XCTAssertEqual(day.lunchAdjust, 0)
        XCTAssertEqual(day.open, false)
        XCTAssertEqual(day.nextAction, "in")
        XCTAssertNil(day.suggestedClockOut)
        XCTAssertEqual(day.startedBeforeLunch, true)
        XCTAssertEqual(day.entries.map(\.time), ["09:00", "12:00", "12:45", "17:00"])
    }

    // 2. Short lunch: 30 min detected → 15 min adjustment.
    func testShortLunch() {
        let day = Fixtures.day(
            ["2026-11-02T09:00:00+01:00",
             "2026-11-02T12:00:00+01:00",
             "2026-11-02T12:30:00+01:00",
             "2026-11-02T17:00:00+01:00"],
            now: "2026-11-02T17:30:00+01:00"
        )
        XCTAssertEqual(day.worked, 435)
        XCTAssertEqual(day.lunchDetected, 30)
        XCTAssertEqual(day.lunchAdjust, 15)
        XCTAssertEqual(day.remaining, 9)
    }

    // 3. No lunch punched, full day → minimum lunch deducted.
    func testNoLunchFullDay() {
        let day = Fixtures.day(
            ["2026-11-02T09:00:00+01:00", "2026-11-02T17:00:00+01:00"],
            now: "2026-11-02T17:30:00+01:00"
        )
        XCTAssertEqual(day.worked, 435)
        XCTAssertNil(day.lunchDetected)
        XCTAssertEqual(day.lunchAdjust, 45)
        XCTAssertEqual(day.count, 2)
        XCTAssertEqual(day.open, false)
    }

    // 4. Open morning: still clocked in at 09:30 → suggestion anticipates lunch.
    func testOpenMorningAnticipatesLunch() {
        let day = Fixtures.day(
            ["2026-11-02T09:00:00+01:00"],
            now: "2026-11-02T09:30:00+01:00"
        )
        XCTAssertEqual(day.worked, 30)
        XCTAssertEqual(day.remaining, 414)
        XCTAssertEqual(day.open, true)
        XCTAssertEqual(day.openStart, 540)
        XCTAssertEqual(day.nextAction, "out")
        XCTAssertEqual(day.suggestedClockOut, 1029) // 17:09
        XCTAssertEqual(day.lunchAdjust, 0)
        XCTAssertNil(day.lunchDetected)
        XCTAssertEqual(day.startedBeforeLunch, true)
    }

    // 5. Open afternoon with the lunch already punched.
    func testOpenAfternoonWithLunchDone() {
        let day = Fixtures.day(
            ["2026-11-02T09:00:00+01:00",
             "2026-11-02T12:00:00+01:00",
             "2026-11-02T12:45:00+01:00"],
            now: "2026-11-02T15:00:00+01:00"
        )
        XCTAssertEqual(day.count, 3)
        XCTAssertEqual(day.worked, 315)
        XCTAssertEqual(day.remaining, 129)
        XCTAssertEqual(day.lunchDetected, 45)
        XCTAssertEqual(day.lunchAdjust, 0)
        XCTAssertEqual(day.open, true)
        XCTAssertEqual(day.suggestedClockOut, 1029)
        XCTAssertEqual(day.nextAction, "out")
    }

    // 6. Half-day (morning only): no lunch deduction before the window end.
    func testHalfDayMorningOnly() {
        let day = Fixtures.day(
            ["2026-11-02T09:00:00+01:00", "2026-11-02T12:00:00+01:00"],
            now: "2026-11-02T14:00:00+01:00"
        )
        XCTAssertEqual(day.worked, 180)
        XCTAssertEqual(day.remaining, 264)
        XCTAssertNil(day.lunchDetected)
        XCTAssertEqual(day.lunchAdjust, 0)
        XCTAssertEqual(day.nextAction, "in")
        XCTAssertEqual(day.open, false)
        XCTAssertNil(day.suggestedClockOut)
    }

    // 7. Afternoon-only: started after the window → never deducts lunch.
    func testAfternoonOnly() {
        let day = Fixtures.day(
            ["2026-11-02T14:00:00+01:00"],
            now: "2026-11-02T15:00:00+01:00"
        )
        XCTAssertEqual(day.worked, 60)
        XCTAssertEqual(day.remaining, 384)
        XCTAssertEqual(day.startedBeforeLunch, false)
        XCTAssertNil(day.lunchDetected)
        XCTAssertEqual(day.lunchAdjust, 0)
        XCTAssertEqual(day.suggestedClockOut, 1284) // 21:24
    }

    // 8. Target reached: remaining clamps to 0, no suggestion.
    func testTargetReached() {
        let day = Fixtures.day(
            ["2026-11-02T09:00:00+01:00",
             "2026-11-02T12:00:00+01:00",
             "2026-11-02T12:45:00+01:00",
             "2026-11-02T17:30:00+01:00"],
            now: "2026-11-02T17:45:00+01:00"
        )
        XCTAssertEqual(day.worked, 465)
        XCTAssertEqual(day.remaining, 0)
        XCTAssertNil(day.suggestedClockOut)
        XCTAssertEqual(day.nextAction, "in")
    }

    // 9. Multi-day filter: yesterday's entries must not leak into today.
    func testMultiDayFilter() {
        let day = Fixtures.day(
            ["2026-11-01T09:00:00+01:00",
             "2026-11-01T17:00:00+01:00",
             "2026-11-02T09:00:00+01:00",
             "2026-11-02T12:00:00+01:00",
             "2026-11-02T12:45:00+01:00",
             "2026-11-02T17:00:00+01:00"],
            now: "2026-11-02T17:30:00+01:00"
        )
        XCTAssertEqual(day.today, "2026-11-02")
        XCTAssertEqual(day.count, 4)
        XCTAssertEqual(day.worked, 435)
        XCTAssertEqual(day.remaining, 9)
        XCTAssertEqual(day.entries.count, 4)
        XCTAssertEqual(day.entries.first?.iso, "2026-11-02T09:00:00+01:00")
    }

    // 10. Open, no lunch, started before the window, now past the window end.
    func testOpenNoLunchPastWindowEnd() {
        let day = Fixtures.day(
            ["2026-11-02T09:00:00+01:00"],
            now: "2026-11-02T15:00:00+01:00"
        )
        XCTAssertEqual(day.worked, 315) // 360 - 45
        XCTAssertEqual(day.remaining, 129)
        XCTAssertEqual(day.lunchAdjust, 45)
        XCTAssertNil(day.lunchDetected)
        XCTAssertEqual(day.open, true)
    }

    // 11a. Overnight pair — documented limitation, NOT a bug.
    //
    // Entries are filtered on the LOCAL DATE KEY before pairing, so a pair
    // spanning midnight (23:00 on D, 01:00 on D+1) can never survive the filter:
    // at now = D+1 02:00 only the 01:00 entry remains (the 23:00 one belongs to
    // D). The spec's "23:00 in / 01:00 out → worked 120, count 2" is therefore
    // unreachable through computeDay: overnight is unsupported
    // (`docs/BUSINESS-RULES.md` §3). The wrap arithmetic itself is proven in
    // 11b / 11c.
    func testOvernightEntriesAreSplitByTheDayFilter() {
        let day = Fixtures.day(
            ["2026-11-02T23:00:00+01:00", "2026-11-03T01:00:00+01:00"],
            now: "2026-11-03T02:00:00+01:00"
        )
        XCTAssertEqual(day.today, "2026-11-03")
        XCTAssertEqual(day.count, 1)      // 23:00 entry filtered out (date key 11-02)
        XCTAssertEqual(day.open, true)
        XCTAssertEqual(day.worked, 60)    // 01:00 → 02:00
        XCTAssertEqual(day.nextAction, "out")
    }

    // 11b. The +24h wrap used by pairs / gaps / open periods.
    func testWrapMinutesArithmetic() {
        XCTAssertEqual(DayCore.wrapMinutes(60 - 1380), 120)  // 23:00 → 01:00
        XCTAssertEqual(DayCore.wrapMinutes(600 - 540), 60)
        XCTAssertEqual(DayCore.wrapMinutes(540 - 600), 1380) // -60 → +1440
    }

    func testWrapMinutesModuloBeyondOneDay() {
        XCTAssertEqual(DayCore.wrapMinutes(1440), 0)
        XCTAssertEqual(DayCore.wrapMinutes(1500), 60)
        XCTAssertEqual(DayCore.wrapMinutes(-1500), 1380)
    }

    // 11c. Reachable wrap through computeDay: clocked in at 22:00 and "now" is
    // 01:00 on the same local date (replayed clock), open period wraps to 180.
    func testOpenPeriodWrapsPastMidnight() {
        let day = Fixtures.day(
            ["2026-11-02T22:00:00+01:00"],
            now: "2026-11-02T01:00:00+01:00"
        )
        XCTAssertEqual(day.count, 1)
        XCTAssertEqual(day.worked, 180)   // 60 - 1320 = -1260 → +1440
        XCTAssertEqual(day.remaining, 264)
        XCTAssertEqual(day.nextAction, "out")
        XCTAssertEqual(day.openStart, 1320)
    }

    // Extra: custom settings (target 0 / lunch 0) must not produce negatives.
    func testZeroTargetAndZeroLunch() {
        let settings = DaySettings(
            targetMinutes: 0,
            lunchMinutes: 0
        )
        let day = Fixtures.day(
            ["2026-11-02T09:00:00+01:00", "2026-11-02T10:00:00+01:00"],
            now: "2026-11-02T11:00:00+01:00",
            settings: settings
        )
        XCTAssertEqual(day.worked, 60)
        XCTAssertEqual(day.remaining, 0)
        XCTAssertEqual(day.lunchAdjust, 0)
    }

    // Extra: entries are sorted chronologically even when given out of order.
    func testEntriesAreSortedChronologically() {
        let day = Fixtures.day(
            ["2026-11-02T12:45:00+01:00",
             "2026-11-02T09:00:00+01:00",
             "2026-11-02T17:00:00+01:00",
             "2026-11-02T12:00:00+01:00"],
            now: "2026-11-02T17:30:00+01:00"
        )
        XCTAssertEqual(day.entries.map(\.time), ["09:00", "12:00", "12:45", "17:00"])
        XCTAssertEqual(day.worked, 435)
    }
}
