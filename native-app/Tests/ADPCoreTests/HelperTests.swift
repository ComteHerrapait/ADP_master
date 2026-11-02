// HelperTests — the small pure functions ported from core.js.

import XCTest
@testable import ADPCore

final class HelperTests: XCTestCase {

    // MARK: - formatDuration ("7h 24m")

    func testFormatDurationDefaultsTarget() {
        XCTAssertEqual(DayCore.formatDuration(444), "7h 24m")
    }

    func testFormatDurationPaddingAndClamp() {
        XCTAssertEqual(DayCore.formatDuration(0), "0h 00m")
        XCTAssertEqual(DayCore.formatDuration(5), "0h 05m")
        XCTAssertEqual(DayCore.formatDuration(60), "1h 00m")
        XCTAssertEqual(DayCore.formatDuration(-30), "0h 00m")
        XCTAssertEqual(DayCore.formatDuration(435), "7h 15m")
    }

    func testFormatDurationRounding() {
        // JS Math.round: .5 rounds up.
        XCTAssertEqual(DayCore.formatDuration(65.4), "1h 05m")
        XCTAssertEqual(DayCore.formatDuration(59.5), "1h 00m")
        XCTAssertEqual(DayCore.formatDuration(Double(444)), "7h 24m")
    }

    // MARK: - parseHHMM

    func testParseHHMM() {
        XCTAssertEqual(DayCore.parseHHMM("11:30"), 690)
        XCTAssertEqual(DayCore.parseHHMM("14:15"), 855)
        XCTAssertEqual(DayCore.parseHHMM("00:00"), 0)
        XCTAssertEqual(DayCore.parseHHMM("23:59"), 1439)
    }

    // MARK: - formatTime (with ±24h wrap)

    func testFormatTimeWraps() {
        XCTAssertEqual(DayCore.formatTime(1029), "17:09")
        XCTAssertEqual(DayCore.formatTime(1500), "01:00")
        XCTAssertEqual(DayCore.formatTime(1440), "00:00")
        XCTAssertEqual(DayCore.formatTime(0), "00:00")
        XCTAssertEqual(DayCore.formatTime(-60), "23:00")
        XCTAssertEqual(DayCore.formatTime(540), "09:00")
    }

    // MARK: - toMinutes (offset honoured, read in the target zone)

    func testToMinutesHonoursOffset() {
        XCTAssertEqual(
            DayCore.toMinutes(iso: "2026-11-02T09:01:00+01:00", calendar: Fixtures.calendar, timeZone: Fixtures.paris),
            541
        )
        // Same instant expressed in UTC is read back as Paris local time (+01:00 in November).
        XCTAssertEqual(
            DayCore.toMinutes(iso: "2026-11-02T08:00:00Z", calendar: Fixtures.calendar, timeZone: Fixtures.paris),
            540
        )
    }

    func testToMinutesSummerOffset() {
        // July: Paris is +02:00 → 10 local == 08 UTC.
        XCTAssertEqual(
            DayCore.toMinutes(iso: "2026-07-15T10:20:00+02:00", calendar: Fixtures.calendar, timeZone: Fixtures.paris),
            620
        )
        XCTAssertEqual(
            DayCore.toMinutes(iso: "2026-07-15T08:20:00Z", calendar: Fixtures.calendar, timeZone: Fixtures.paris),
            620
        )
    }

    // MARK: - localDateKey

    func testLocalDateKey() {
        let date = Fixtures.date("2026-11-02T23:30:00+01:00")
        XCTAssertEqual(DayCore.localDateKey(date, calendar: Fixtures.calendar, timeZone: Fixtures.paris), "2026-11-02")
        XCTAssertEqual(
            DayCore.localDateKey(iso: "2026-11-02T23:30:00+01:00", calendar: Fixtures.calendar, timeZone: Fixtures.paris),
            "2026-11-02"
        )
        // 23:30 UTC is already the next day in Paris (+01:00).
        XCTAssertEqual(
            DayCore.localDateKey(iso: "2026-11-02T23:30:00Z", calendar: Fixtures.calendar, timeZone: Fixtures.paris),
            "2026-11-03"
        )
    }

    // MARK: - localISO (local wall clock, seconds forced to 00, explicit offset)

    func testLocalISOTruncatesSecondsWinter() {
        let date = Fixtures.date("2026-11-02T09:00:37+01:00")
        XCTAssertEqual(
            DayCore.localISO(date: date, calendar: Fixtures.calendar, timeZone: Fixtures.paris),
            "2026-11-02T09:00:00+01:00"
        )
    }

    func testLocalISOTruncatesSecondsSummer() {
        let date = Fixtures.date("2026-07-15T10:20:45+02:00")
        XCTAssertEqual(
            DayCore.localISO(date: date, calendar: Fixtures.calendar, timeZone: Fixtures.paris),
            "2026-07-15T10:20:00+02:00"
        )
    }

    func testLocalISOConvertsInstantToLocalDigits() {
        // Bug fixed in adp_front: local digits + local offset, never UTC digits.
        let date = Fixtures.date("2026-11-02T00:30:00Z")
        XCTAssertEqual(
            DayCore.localISO(date: date, calendar: Fixtures.calendar, timeZone: Fixtures.paris),
            "2026-11-02T01:30:00+01:00"
        )
    }

    func testLocalISORoundTripsThroughParser() {
        let iso = DayCore.localISO(
            date: Fixtures.date("2026-11-02T17:09:12+01:00"),
            calendar: Fixtures.calendar,
            timeZone: Fixtures.paris
        )
        XCTAssertEqual(iso, "2026-11-02T17:09:00+01:00")
        XCTAssertEqual(
            DayCore.toMinutes(iso: iso, calendar: Fixtures.calendar, timeZone: Fixtures.paris),
            1029
        )
    }
}
