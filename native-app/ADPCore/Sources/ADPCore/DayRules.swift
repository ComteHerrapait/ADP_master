// DayRules.swift — display and notification rules derived from a `DayResult`.
//
// Kept apart from DayCore.swift (verbatim port of core.js): these are the
// app's own rules, moved out of the views so they are unit-tested. Pure
// functions only: views, `AppState` and the widget just call them.

import Foundation

extension DayCore {

    // MARK: - Ring

    /// Worked/target ring: fraction clamped to 0…1 (`target == 0` reads as full),
    /// done once nothing remains, signed centre figure "-3h 12m" / "+0h 10m".
    public static func ringProgress(
        worked: Int,
        target: Int,
        remaining: Int
    ) -> (fraction: Double, done: Bool, label: String) {
        let fraction = target == 0 ? 1 : min(max(Double(worked) / Double(target), 0), 1)
        let done = remaining <= 0
        let label = done
            ? "+" + formatDuration(max(0, worked - target))
            : "-" + formatDuration(remaining)
        return (fraction, done, label)
    }

    // MARK: - Menu bar

    /// Menu-bar glyph state, driven by how far `worked` is from `target`.
    public enum MenuBarStatus {
        /// More than 15 min left to work.
        case grinding
        /// Within ±15 min of the target.
        case okay
        /// At least 15 min past the target.
        case overtime
        /// Unknown or invalid session: nothing meaningful to show.
        case none
    }

    /// `.none` when the session is invalid or the day has not been computed yet.
    public static func menuBarStatus(valid: Bool, day: DayResult?) -> MenuBarStatus {
        guard valid, let day else { return .none }
        let delta = day.target - day.worked
        if delta > 15 { return .grinding }
        if delta <= -15 { return .overtime }
        return .okay
    }

    /// Mirrors the extension badge: "!" invalid, "3h12"/"45m" remaining, "OK" done.
    /// "…" until the very first probe answers (`valid` nil: unknown is not "invalid").
    public static func menuBarLabel(valid: Bool?, day: DayResult?) -> String {
        guard let valid else { return "…" }
        guard valid, let day else { return "!" }
        guard day.remaining > 0 else { return "OK" }
        let hours = day.remaining / 60
        let minutes = day.remaining % 60
        return hours > 0 ? "\(hours)h\(pad(minutes))" : "\(minutes)m"
    }

    // MARK: - End of day

    /// The time advertised as "end of day": the actionable suggestion while the
    /// day is still open and short of its target, otherwise the last punch. nil
    /// when there is nothing to show (no punch, no suggestion).
    public static func endOfDayMinutes(_ day: DayResult) -> Int? {
        if day.open, day.remaining > 0, let suggested = day.suggestedClockOut {
            return suggested
        }
        return day.entries.last.map { toMinutes(iso: $0.iso) }
    }

    // MARK: - Notifications

    /// Which notifications are due (background.js `evaluateNotifications`); the
    /// caller keeps the once-per-day gates and the posting.
    ///   • target: clocked in and the target is reached;
    ///   • lunch: clocked in since before the window, no break detected, and
    ///     now ≥ window end + 30 min (a clocked-out worker is at lunch already).
    public static func dueNotifications(
        day: DayResult,
        nowMinutes: Int,
        notifyEnabled: Bool,
        lunchReminderEnabled: Bool,
        lunchWindowEnd: String
    ) -> (target: Bool, lunch: Bool) {
        guard !day.today.isEmpty else { return (false, false) }
        let target = notifyEnabled && day.open && day.remaining <= 0
        let lunch = lunchReminderEnabled && day.open && day.lunchDetected == nil && day.startedBeforeLunch
            && nowMinutes >= parseHHMM(lunchWindowEnd) + 30
        return (target, lunch)
    }

    // MARK: - Strict "HH:MM" (settings and editors)

    /// Minutes since midnight, or nil when the text is not a valid "H:MM"/"HH:MM".
    /// `parseHHMM` is deliberately lenient (it belongs to the arithmetic core);
    /// user input needs a strict variant so bad input is rejected, not coerced.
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

    /// A valid, strictly increasing lunch window reformatted "HH:MM", else nil.
    public static func lunchWindow(start: String, end: String) -> (start: String, end: String)? {
        guard let s = parseStrictHHMM(start),
              let e = parseStrictHHMM(end),
              e > s
        else { return nil }
        return (formatTime(s), formatTime(e))
    }

    // MARK: - Punch date

    /// Today's local date + `minutes` since midnight, seconds zeroed.
    ///
    /// The date is always *today*: an HH:MM later than the current time is still
    /// applied to today (no "yesterday" guessing) — deliberately simple, and
    /// consistent with what the server stores (`entryDateTime` verbatim,
    /// truncated to the minute). DST gaps can make a wall-clock time
    /// non-existent; `Calendar` then yields nil and the editor keeps rejecting it.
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
