// Shared fixtures: a pinned time zone so day-key / hour arithmetic is
// deterministic regardless of the machine running `swift test`.

import Foundation
import XCTest
@testable import ADPCore

enum Fixtures {
    /// Europe/Paris (the user's zone). Fixed instead of `.current`.
    static let paris = TimeZone(identifier: "Europe/Paris")!

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = paris
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }

    static func date(_ iso: String) -> Date {
        guard let date = DayCore.parseISO(iso, timeZone: paris) else {
            fatalError("unparseable fixture date: \(iso)")
        }
        return date
    }

    static func entries(_ isos: [String]) -> [ClockEntry] {
        isos.map { ClockEntry(entryDateTime: $0) }
    }

    /// Runs `computeDay` with the validated defaults (444 / 45 / 11:30–14:15).
    static func day(_ isos: [String], now: String, settings: DaySettings = .defaults) -> DayResult {
        DayCore.computeDay(
            entries: entries(isos),
            now: date(now),
            settings: settings,
            calendar: calendar,
            timeZone: paris
        )
    }
}
