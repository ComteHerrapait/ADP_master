// DayCore.swift — the time arithmetic behind every number the app shows.
//
// The rules it implements are pinned by the unit tests in `ADPCoreTests`;
// `docs/BUSINESS-RULES.md` is the prose spec. Do not "improve" the arithmetic:
// the tests are the contract. Ambiguities that had to be resolved are
// documented inline.
//
// Injectable time zone: nothing reads the machine clock implicitly; every
// function takes an explicit `calendar` + `timeZone` defaulting to the current
// ones. Tests pin Europe/Paris for determinism.

import Foundation

public enum DayCore {

    // MARK: - Lunch window (fixed, no longer user-tunable)

    /// 690 min = 11:30 — start of the lunch window.
    public static let lunchStartMinutes = 690
    /// 855 min = 14:15 — end of the lunch window.
    public static let lunchEndMinutes = 855

    // MARK: - Small helpers

    /// Two digits, no truncation.
    @inline(__always)
    public static func pad(_ n: Int) -> String {
        n < 10 ? "0\(n)" : "\(n)"
    }

    /// ISO-8601 parsing that honours the embedded offset (JS `new Date(iso)`).
    /// Callers read the hour/minute in their own time zone (JS `getHours`).
    public static func parseISO(_ string: String) -> Date? {
        let iso = ISO8601DateFormatter()
        iso.timeZone = TimeZone(secondsFromGMT: 0)
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: string) { return date }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return iso.date(from: string)
    }

    /// `toMinutes` — "2026-11-02T09:01:00+01:00" → 541 (local hour * 60 + minute).
    ///
    /// Unparseable input yields 0 rather than a poison value: a bad string
    /// would otherwise contaminate the whole day's arithmetic, while 0 keeps
    /// the UI usable. No test feeds invalid input.
    public static func toMinutes(
        iso: String,
        calendar: Calendar = .current,
        timeZone: TimeZone = .current
    ) -> Int {
        guard let date = parseISO(iso) else { return 0 }
        return minutesSinceMidnight(date, calendar: calendar, timeZone: timeZone)
    }

    /// Hour*60 + minute of `date` in `timeZone`.
    public static func minutesSinceMidnight(
        _ date: Date,
        calendar: Calendar = .current,
        timeZone: TimeZone = .current
    ) -> Int {
        var cal = calendar
        cal.timeZone = timeZone
        let parts = cal.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    /// `localDateKey` — "YYYY-MM-DD" in the passed time zone.
    public static func localDateKey(
        _ date: Date,
        calendar: Calendar = .current,
        timeZone: TimeZone = .current
    ) -> String {
        var cal = calendar
        cal.timeZone = timeZone
        let parts = cal.dateComponents([.year, .month, .day], from: date)
        let year = parts.year ?? 1970
        return "\(String(format: "%04d", year))-\(pad(parts.month ?? 1))-\(pad(parts.day ?? 1))"
    }

    /// `localDateKey` on an ISO string. Unparseable input yields "" so it never
    /// matches a real date key (JS would produce "NaN-NaN-NaN").
    public static func localDateKey(
        iso: String,
        calendar: Calendar = .current,
        timeZone: TimeZone = .current
    ) -> String {
        guard let date = parseISO(iso) else { return "" }
        return localDateKey(date, calendar: calendar, timeZone: timeZone)
    }

    /// `localISO` — local ISO-8601 with explicit offset, seconds forced to 00.
    /// e.g. "2026-11-02T12:00:00+01:00".
    public static func localISO(
        date: Date = Date(),
        calendar: Calendar = .current,
        timeZone: TimeZone = .current
    ) -> String {
        var cal = calendar
        cal.timeZone = timeZone
        let parts = cal.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let offsetSeconds = timeZone.secondsFromGMT(for: date)
        let sign = offsetSeconds >= 0 ? "+" : "-"
        let absSeconds = abs(offsetSeconds)
        return "\(String(format: "%04d", parts.year ?? 1970))-\(pad(parts.month ?? 1))-\(pad(parts.day ?? 1))"
            + "T\(pad(parts.hour ?? 0)):\(pad(parts.minute ?? 0)):00"
            + "\(sign)\(pad(absSeconds / 3600)):\(pad((absSeconds % 3600) / 60))"
    }

    /// `parseHHMM` — "11:30" → 690. Missing/garbage components count as 0
    /// (JS would yield NaN; settings are validated upstream).
    public static func parseHHMM(_ s: String) -> Int {
        let parts = s.split(separator: ":", omittingEmptySubsequences: false)
        let hours = parts.count > 0 ? Int(parts[0].trimmingCharacters(in: .whitespaces)) ?? 0 : 0
        let minutes = parts.count > 1 ? Int(parts[1].trimmingCharacters(in: .whitespaces)) ?? 0 : 0
        return hours * 60 + minutes
    }

    /// `formatDuration` — the single duration formatter. Under an hour: 45 → "45m"
    /// (0 → "0m"). An hour or more, no space and two-digit minutes: 444 → "7h24",
    /// 60 → "1h00", 605 → "10h05". Negative input clamps to "0m". Inputs are whole
    /// minutes, so no rounding is needed.
    public static func formatDuration(_ minutes: Int) -> String {
        let m = max(0, minutes)
        if m < 60 { return "\(m)m" }
        return "\(m / 60)h\(pad(m % 60))"
    }

    /// `formatTime` — minutes since midnight → "HH:MM", wrapping ±24h.
    public static func formatTime(_ minutes: Int) -> String {
        let m = ((minutes % 1440) + 1440) % 1440
        return "\(pad(m / 60)):\(pad(m % 60))"
    }

    /// `delta mod 1440` — the clock wrap used for pairs, gaps, the open period
    /// and lunch return times. Exposed so the wrap arithmetic is testable on
    /// its own.
    public static func wrapMinutes(_ delta: Int) -> Int {
        let m = delta % 1440
        return m < 0 ? m + 1440 : m
    }

    // MARK: - computeDay

    /// `computeDay(entries, now, targetMinutes, lunchMinutes, lunchStart, lunchEnd)`.
    public static func computeDay(
        entries: [ClockEntry],
        now: Date,
        settings: DaySettings,
        calendar: Calendar = .current,
        timeZone: TimeZone = .current
    ) -> DayResult {
        let today = localDateKey(now, calendar: calendar, timeZone: timeZone)

        // Filter on the local date key, then sort on the raw ISO strings
        // (they are reliably sortable because they always carry the same offset).
        let todays = entries
            .filter { localDateKey(iso: $0.entryDateTime, calendar: calendar, timeZone: timeZone) == today }
            .sorted { $0.entryDateTime < $1.entryDateTime }

        let times = todays.map { toMinutes(iso: $0.entryDateTime, calendar: calendar, timeZone: timeZone) }
        let nowMinutes = minutesSinceMidnight(now, calendar: calendar, timeZone: timeZone)

        // Completed (or partially completed) pairs: i = 0, 2, 4, …
        var worked = 0
        var i = 0
        while i + 1 < times.count {
            worked += wrapMinutes(times[i + 1] - times[i])
            i += 2
        }

        // Open period: odd count → last punch → now.
        var open = false
        var openStart: Int?
        if times.count % 2 == 1 {
            open = true
            let start = times[times.count - 1]
            openStart = start
            worked += wrapMinutes(nowMinutes - start)
        }

        let ls = lunchStartMinutes
        let le = lunchEndMinutes
        func inWindow(_ t: Int) -> Bool { t >= ls && t <= le }

        // Lunch = longest out→in gap touching the window. Scans out indices
        // 1, 3, 5, … which also covers the open-afternoon shape [in, out, in].
        var lunchDetected: Int?
        var lunchGapIndex: Int?
        var lunchAdjust = 0
        if times.count >= 3 {
            // (index in `times`, duration); strict `>` keeps the first of equal gaps.
            var longestGap: (index: Int, dur: Int)?
            var g = 1
            while g < times.count - 1 {
                let gapStart = times[g]
                let gapEnd = times[g + 1]
                let dur = wrapMinutes(gapEnd - gapStart)
                if inWindow(gapStart) || inWindow(gapEnd), dur > (longestGap?.dur ?? -1) {
                    longestGap = (g, dur)
                }
                g += 2
            }
            if let (index, longest) = longestGap {
                lunchDetected = longest
                lunchGapIndex = index
                if longest < settings.lunchMinutes {
                    lunchAdjust = settings.lunchMinutes - longest
                }
            }
        }

        // Day started before the lunch window?
        let startedBeforeLunch = !times.isEmpty && times[0] < ls

        if lunchDetected == nil && startedBeforeLunch {
            if !open {
                // Closed day covering the end of the window without a punched
                // break (e.g. 09:00 → 17:00): deduct the minimum lunch.
                if times.count >= 2 && times[times.count - 1] >= le {
                    lunchAdjust += settings.lunchMinutes
                }
            } else if nowMinutes >= le {
                // Past 14:15, still clocked in without a break: deduct.
                lunchAdjust += settings.lunchMinutes
            }
        }
        worked = max(0, worked - lunchAdjust)

        let remaining = max(0, settings.targetMinutes - worked)
        let nextAction = times.count % 2 == 0 ? "in" : "out"

        // Still clocked in in the morning → the suggestion anticipates lunch.
        let anticipatedLunch =
            (open && lunchDetected == nil && startedBeforeLunch && nowMinutes < le)
            ? settings.lunchMinutes : 0
        let suggestedClockOut =
            (open && remaining > 0) ? nowMinutes + remaining + anticipatedLunch : nil

        let rendered = todays.map { entry in
            DayEntry(
                time: formatTime(toMinutes(iso: entry.entryDateTime, calendar: calendar, timeZone: timeZone)),
                iso: entry.entryDateTime
            )
        }

        return DayResult(
            today: today,
            entries: rendered,
            count: times.count,
            worked: worked,
            remaining: remaining,
            target: settings.targetMinutes,
            lunchDetected: lunchDetected,
            lunchGapIndex: lunchGapIndex,
            lunchAdjust: lunchAdjust,
            open: open,
            openStart: openStart,
            nextAction: nextAction,
            suggestedClockOut: suggestedClockOut,
            startedBeforeLunch: startedBeforeLunch
        )
    }
}
