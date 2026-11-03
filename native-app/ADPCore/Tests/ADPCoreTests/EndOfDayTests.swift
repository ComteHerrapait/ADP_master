// EndOfDayTests — end-of-day suggestions, one scenario per lunch edge case.
//
// The risky part of `computeDay` is the suggested clock-out: the 45 min lunch
// may be anticipated (still morning), already deducted (past the window end) or
// detected as a short break. Adding it twice would move the suggestion by 45
// minutes, so every branch is pinned here.
//
// Fixtures: Europe/Paris, target 444 min, lunch 45 min, window 11:30–14:15.

import XCTest
@testable import ADPCore

final class EndOfDayTests: XCTestCase {

    // 1. Open morning, no lunch yet → the suggestion anticipates the 45 min.
    func testOpenMorningNoLunchAnticipatesLunch() {
        let day = Fixtures.day(
            ["2026-11-02T09:00:00+01:00"],
            now: "2026-11-02T09:30:00+01:00"
        )
        XCTAssertEqual(day.worked, 30)
        XCTAssertEqual(day.remaining, 414)
        XCTAssertEqual(day.lunchAdjust, 0)
        XCTAssertNil(day.lunchDetected)
        XCTAssertEqual(day.suggestedClockOut, 1029) // 17:09
    }

    // 2. Open, no lunch punched, now past the window end → the 45 min is already
    //    deducted from `worked`, so the suggestion must NOT add it again.
    func testOpenNoLunchPastWindowEndNoDoubleCount() {
        let day = Fixtures.day(
            ["2026-11-02T09:00:00+01:00"],
            now: "2026-11-02T15:00:00+01:00"
        )
        XCTAssertEqual(day.worked, 315) // 360 - 45
        XCTAssertEqual(day.remaining, 129)
        XCTAssertEqual(day.lunchAdjust, 45)
        XCTAssertNil(day.lunchDetected)
        XCTAssertEqual(day.suggestedClockOut, 1029) // 17:09
    }

    // 3. Short lunch (30 min) punched, still inside the window → 15 min top-up
    //    applied to `worked`, nothing anticipated.
    func testOpenShortLunchBeforeWindowEnd() {
        let day = Fixtures.day(
            ["2026-11-02T09:00:00+01:00",
             "2026-11-02T12:00:00+01:00",
             "2026-11-02T12:30:00+01:00"],
            now: "2026-11-02T13:00:00+01:00"
        )
        XCTAssertEqual(day.worked, 195) // 180 + 30 - 15
        XCTAssertEqual(day.remaining, 249)
        XCTAssertEqual(day.lunchDetected, 30)
        XCTAssertEqual(day.lunchAdjust, 15)
        XCTAssertEqual(day.suggestedClockOut, 1029) // 17:09
    }

    // 4. Short lunch (30 min) punched, now past the window end → same 15 min
    //    top-up, no anticipation (the break was already detected).
    func testOpenShortLunchPastWindowEnd() {
        let day = Fixtures.day(
            ["2026-11-02T09:00:00+01:00",
             "2026-11-02T12:00:00+01:00",
             "2026-11-02T12:30:00+01:00"],
            now: "2026-11-02T15:00:00+01:00"
        )
        XCTAssertEqual(day.worked, 315) // 180 + 150 - 15
        XCTAssertEqual(day.remaining, 129)
        XCTAssertEqual(day.lunchDetected, 30)
        XCTAssertEqual(day.lunchAdjust, 15)
        XCTAssertEqual(day.suggestedClockOut, 1029) // 17:09
    }

    // 5. Full 45 min lunch punched → no adjustment, no anticipation.
    func testOpenNormalLunchNoExtra() {
        let day = Fixtures.day(
            ["2026-11-02T09:00:00+01:00",
             "2026-11-02T12:00:00+01:00",
             "2026-11-02T12:45:00+01:00"],
            now: "2026-11-02T15:00:00+01:00"
        )
        XCTAssertEqual(day.worked, 315)
        XCTAssertEqual(day.remaining, 129)
        XCTAssertEqual(day.lunchDetected, 45)
        XCTAssertEqual(day.lunchAdjust, 0)
        XCTAssertEqual(day.suggestedClockOut, 1029) // 17:09
    }

    // 6. Afternoon-only day → lunch never applies, no anticipation.
    func testAfternoonOnlyNoLunchAdded() {
        let day = Fixtures.day(
            ["2026-11-02T14:00:00+01:00"],
            now: "2026-11-02T15:00:00+01:00"
        )
        XCTAssertEqual(day.worked, 60)
        XCTAssertEqual(day.remaining, 384)
        XCTAssertNil(day.lunchDetected)
        XCTAssertEqual(day.lunchAdjust, 0)
        XCTAssertEqual(day.startedBeforeLunch, false)
        XCTAssertEqual(day.suggestedClockOut, 1284) // 21:24
    }
}
