// PayPeriod.swift — the 28-day pay period, computed locally.
//
// Periods end on Friday evening. Friday 4 December 2026 is a known period end,
// so every end date is that day plus or minus a multiple of 28 days. The ADP
// payload carries no period dates, and the app must not guess from it.
//
// The popover shows the days left next to the debit/credit balance.
// `PayPeriodTests` pins the rule and the boundaries.

import Foundation

public enum PayPeriod {

    /// Length of one pay period, in days.
    public static let cycleDays = 28

    /// Day of a known period end (Friday 4 December 2026), at start of day.
    public static func anchor(in calendar: Calendar) -> Date {
        var components = DateComponents()
        components.year = 2026
        components.month = 12
        components.day = 4
        // Midday keeps the day away from a midnight DST edge.
        components.hour = 12

        // The fallback keeps the function total. A valid calendar never uses it.
        let known = calendar.date(from: components)
            ?? Date(timeIntervalSince1970: 1_796_342_400)
        return calendar.startOfDay(for: known)
    }

    /// Next period end on or after `now`, at start of day.
    public static func endDate(now: Date, calendar: Calendar = .current) -> Date {
        let today = calendar.startOfDay(for: now)
        let delta = calendar.dateComponents(
            [.day], from: anchor(in: calendar), to: today
        ).day ?? 0

        // Floor the modulo so dates before the anchor stay on the cycle.
        let remainder = ((delta % cycleDays) + cycleDays) % cycleDays
        let offset = (cycleDays - remainder) % cycleDays
        let shifted = calendar.date(byAdding: .day, value: offset, to: today) ?? today
        return calendar.startOfDay(for: shifted)
    }

    /// Calendar days from today to `endDate` (0 = the period ends today).
    public static func daysRemaining(now: Date, calendar: Calendar = .current) -> Int {
        let today = calendar.startOfDay(for: now)
        let end = endDate(now: now, calendar: calendar)
        return calendar.dateComponents([.day], from: today, to: end).day ?? 0
    }
}
