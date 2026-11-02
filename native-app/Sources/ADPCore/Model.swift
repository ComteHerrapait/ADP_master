// Model.swift — value types shared by the day computation and the API client.
//
// Mirrors the shapes used by poc-extension/core.js so the Swift port can stay
// literally equivalent to the unit-tested JavaScript behaviour.

import Foundation

/// User-tunable day settings. Defaults are the validated extension values
/// (`core.js` DEFAULTS: 7h24 target, 45 min lunch, window 11:30–14:15).
public struct DaySettings: Equatable, Sendable {
    public var targetMinutes: Int
    public var lunchMinutes: Int
    /// "HH:MM" local time.
    public var lunchWindowStart: String
    /// "HH:MM" local time.
    public var lunchWindowEnd: String

    public init(
        targetMinutes: Int,
        lunchMinutes: Int,
        lunchWindowStart: String,
        lunchWindowEnd: String
    ) {
        self.targetMinutes = targetMinutes
        self.lunchMinutes = lunchMinutes
        self.lunchWindowStart = lunchWindowStart
        self.lunchWindowEnd = lunchWindowEnd
    }

    /// 444 min (7h24), 45 min lunch, 11:30–14:15.
    public static let defaults = DaySettings(
        targetMinutes: 444,
        lunchMinutes: 45,
        lunchWindowStart: "11:30",
        lunchWindowEnd: "14:15"
    )

    /// `targetHours * 60 + targetMinutes`, kept for parity with the extension
    /// settings (`background.js` buildStatus: `s.targetHours * 60 + s.targetMinutes`).
    public static func targetMinutes(hours: Int, minutes: Int) -> Int {
        hours * 60 + minutes
    }
}

/// One punch as returned by `GET /time/v2/workers/{aoid}/clock-entries`.
/// The raw ISO string is kept verbatim because core.js sorts and filters on it.
public struct ClockEntry: Equatable, Sendable, Codable {
    public let entryDateTime: String

    public init(entryDateTime: String) {
        self.entryDateTime = entryDateTime
    }
}

/// Rendered punch for display: `time` is "HH:MM" local, `iso` the raw string.
public struct DayEntry: Equatable, Sendable {
    public let time: String
    public let iso: String

    public init(time: String, iso: String) {
        self.time = time
        self.iso = iso
    }
}

/// Result of `computeDay` — field-for-field the object returned by core.js.
public struct DayResult: Equatable, Sendable {
    /// Local date key of `now`, "YYYY-MM-DD".
    public let today: String
    public let entries: [DayEntry]
    public let count: Int
    public let worked: Int
    public let remaining: Int
    public let target: Int
    /// Longest out→in gap touching the lunch window, nil when none was seen.
    public let lunchDetected: Int?
    public let lunchAdjust: Int
    public let open: Bool
    /// Minutes since midnight of the last punch when `open` is true.
    public let openStart: Int?
    /// "in" when the next punch would be a clock-in, "out" otherwise.
    public let nextAction: String
    /// Minutes since midnight (may exceed 1440; render with `formatTime`).
    public let suggestedClockOut: Int?
    public let startedBeforeLunch: Bool

    public init(
        today: String,
        entries: [DayEntry],
        count: Int,
        worked: Int,
        remaining: Int,
        target: Int,
        lunchDetected: Int?,
        lunchAdjust: Int,
        open: Bool,
        openStart: Int?,
        nextAction: String,
        suggestedClockOut: Int?,
        startedBeforeLunch: Bool
    ) {
        self.today = today
        self.entries = entries
        self.count = count
        self.worked = worked
        self.remaining = remaining
        self.target = target
        self.lunchDetected = lunchDetected
        self.lunchAdjust = lunchAdjust
        self.open = open
        self.openStart = openStart
        self.nextAction = nextAction
        self.suggestedClockOut = suggestedClockOut
        self.startedBeforeLunch = startedBeforeLunch
    }
}
