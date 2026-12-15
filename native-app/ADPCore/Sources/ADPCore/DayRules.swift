// DayRules.swift — display and notification rules derived from a `DayResult`.
//
// These rules format values and decide display and notification state. They do
// not do arithmetic. Views and `AppState` only call them. The functions are pure
// and unit-tested.

import Foundation

extension DayCore {

    // MARK: - Ring

    /// Worked/target ring progress.
    ///
    /// `fraction` is clamped to 0…1. A zero target reads as full.
    /// `done` is true once nothing remains.
    public static func ringProgress(
        worked: Int,
        target: Int,
        remaining: Int
    ) -> (fraction: Double, done: Bool) {
        let fraction = target == 0 ? 1 : min(max(Double(worked) / Double(target), 0), 1)
        let done = remaining <= 0
        return (fraction, done)
    }

    // MARK: - Menu bar

    /// Menu-bar glyph state, driven by the distance between `worked` and `target`.
    public enum MenuBarStatus {
        /// More than 15 min left to work.
        case grinding
        /// Within ±15 min of the target.
        case okay
        /// At least 15 min past the target.
        case overtime
        /// ADP is unreachable (outage, timeout): no meaningful day to show.
        case down
        /// Unknown or invalid session: nothing meaningful to show.
        case none
    }

    /// Returns `.down` while ADP is unavailable. Returns `.none` when the session
    /// is invalid or no day is computed.
    public static func menuBarStatus(
        valid: Bool,
        day: DayResult?,
        down: Bool = false
    ) -> MenuBarStatus {
        if down { return .down }
        guard valid, let day else { return .none }
        let delta = day.target - day.worked
        if delta > 15 { return .grinding }
        if delta <= -15 { return .overtime }
        return .okay
    }

    /// Returns the menu-bar label: `ADP` for an outage, `!` for an invalid
    /// session, a duration for time remaining, `+` and the overtime duration
    /// once past target, `OK` at the exact target. Returns `…` until the first
    /// probe answers; unknown is not invalid.
    public static func menuBarLabel(
        valid: Bool?,
        day: DayResult?,
        down: Bool = false
    ) -> String {
        if down { return "ADP" }
        guard let valid else { return "…" }
        guard valid, let day else { return "!" }
        if day.remaining > 0 { return formatDuration(day.remaining) }
        if day.worked > day.target {
            return "+" + formatDuration(day.worked - day.target)
        }
        return "OK"
    }

    /// Returns true when the menu bar shows a completed day.
    /// The day is done when the session is valid, a day exists and nothing
    /// remains. An outage or an invalid session is never done.
    public static func menuBarDone(
        valid: Bool?,
        day: DayResult?,
        down: Bool = false
    ) -> Bool {
        if down { return false }
        guard valid == true, let day else { return false }
        return day.remaining <= 0
    }

    // MARK: - End of day

    /// The advertised "end of day" time. While the day is open and short of
    /// target, it is `suggestedClockOut`. Otherwise it is the last punch. Returns
    /// nil when there is no punch and no suggestion.
    public static func endOfDayMinutes(_ day: DayResult) -> Int? {
        if day.open, day.remaining > 0, let suggested = day.suggestedClockOut {
            return suggested
        }
        return day.entries.last.map { toMinutes(iso: $0.iso) }
    }

    // MARK: - Timeline

    /// Axis end of the day timeline, in minutes since midnight.
    ///
    /// A closed day ends at the last punch. An open day ends at
    /// `max(now, endOfDayMinutes)`. A future end-of-day extends the axis. A
    /// reached target (remaining == 0, no suggestion) ends it at now. Returns
    /// nil when the day has no punch.
    public static func timelineEndMinutes(_ day: DayResult, nowMinutes: Int) -> Int? {
        guard let last = day.entries.last else { return nil }
        guard day.open else { return toMinutes(iso: last.iso) }
        return max(nowMinutes, endOfDayMinutes(day) ?? nowMinutes)
    }

    // MARK: - Lunch return

    /// Return time after a lunch clock-out, in minutes since midnight.
    ///
    /// Returns nil unless the day is closed, has at least two punches, the last
    /// punch is a clock-out inside the fixed lunch window
    /// (`lunchStartMinutes...lunchEndMinutes`), and the day started before the
    /// window ends. Uses wrap math for a return past midnight. Returns nil when
    /// `lunchMinutes` is 0 or less.
    public static func lunchReturnMinutes(_ day: DayResult, lunchMinutes: Int) -> Int? {
        guard lunchMinutes > 0, !day.open, day.entries.count >= 2 else { return nil }
        let times = day.entries.map { toMinutes(iso: $0.iso) }
        guard let last = times.last, let first = times.first else { return nil }
        guard (lunchStartMinutes...lunchEndMinutes).contains(last) else { return nil }
        guard first < lunchEndMinutes else { return nil }
        return wrapMinutes(last + lunchMinutes)
    }

    // MARK: - Notifications

    /// The end-of-day notification is due when notifications are enabled, the
    /// day is open and the target is reached (`remaining <= 0`). The caller owns
    /// the once-per-day gate and the posting.
    public static func dueNotifications(day: DayResult, notifyEnabled: Bool) -> Bool {
        guard !day.today.isEmpty else { return false }
        return notifyEnabled && day.open && day.remaining <= 0
    }

    // MARK: - Strict "HH:MM" (settings and editors)

    /// Returns minutes since midnight, or nil for invalid `H:MM` / `HH:MM` input.
    /// `parseHHMM` stays lenient for arithmetic. User input uses this strict
    /// variant. The app rejects bad input. It does not coerce bad input.
    public static func parseStrictHHMM(_ text: String) -> Int? {
        let parts = text.trimmingCharacters(in: .whitespaces)
            .split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              (1...2).contains(parts[0].count),
              parts[1].count == 2,
              let hours = Int(parts[0]),
              let minutes = Int(parts[1]),
              (0...23).contains(hours),
              (0...59).contains(minutes)
        else { return nil }
        return hours * 60 + minutes
    }

    // MARK: - Punch date

    /// Today's local date at `minutes` since midnight, with seconds zeroed.
    ///
    /// The date is always today. An HH:MM later than the current time still
    /// applies to today; the app does not guess "yesterday". This matches the
    /// server, which stores `entryDateTime` verbatim, truncated to the minute.
    /// A DST gap can make a wall-clock time non-existent. `Calendar` then
    /// returns nil, and the editor keeps rejecting that time.
    public static func composeDate(
        minutes: Int,
        now: Date = Date(),
        calendar: Calendar = .current,
        timeZone: TimeZone = .current
    ) -> Date? {
        guard (0...1439).contains(minutes) else { return nil }
        var cal = calendar
        cal.timeZone = timeZone
        var parts = cal.dateComponents([.year, .month, .day], from: now)
        parts.hour = minutes / 60
        parts.minute = minutes % 60
        parts.second = 0
        parts.nanosecond = 0
        return cal.date(from: parts)
    }
}
