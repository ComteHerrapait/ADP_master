// AppSettings.swift — user-tunable settings, persisted as one JSON blob in UserDefaults.
//
// Defaults mirror poc-extension/core.js DEFAULTS (7h24 target, 45 min lunch,
// window 11:30–14:15, French UI), which in turn mirror the validated business
// rules in HANDOFF.md §3.
//
// Persistence is funnelled through `SettingsStore` only: views never touch
// UserDefaults directly, so load/save stays in one place.

import ADPCore
import Foundation

struct AppSettings: Codable, Equatable {
    /// Target is stored the way the extension stores it (hours + minutes);
    /// total = `targetHours * 60 + targetMinutes` (background.js buildStatus).
    var targetHours: Int
    var targetMinutes: Int
    var lunchMinutes: Int
    /// "HH:MM" local time.
    var lunchWindowStart: String
    /// "HH:MM" local time.
    var lunchWindowEnd: String
    /// "fr" (default) or "en".
    var lang: String
    var notifyEnabled: Bool
    var lunchReminderEnabled: Bool

    static let `default` = AppSettings(
        targetHours: 7,
        targetMinutes: 24,
        lunchMinutes: 45,
        lunchWindowStart: "11:30",
        lunchWindowEnd: "14:15",
        lang: "fr",
        notifyEnabled: true,
        lunchReminderEnabled: true
    )

    /// Conversion to the ADPCore value type consumed by `DayCore.computeDay`.
    var daySettings: DaySettings {
        DaySettings(
            targetMinutes: targetHours * 60 + targetMinutes,
            lunchMinutes: lunchMinutes,
            lunchWindowStart: lunchWindowStart,
            lunchWindowEnd: lunchWindowEnd
        )
    }

    var targetDisplay: String {
        DayCore.formatDuration(targetHours * 60 + targetMinutes)
    }

    /// Values coming from disk (or a future schema) are clamped instead of
    /// trusted: a corrupt blob must never produce a broken day computation.
    var normalized: AppSettings {
        var copy = self
        copy.targetHours = min(max(targetHours, 0), 23)
        copy.targetMinutes = min(max(targetMinutes, 0), 59)
        copy.lunchMinutes = min(max(lunchMinutes, 0), 600)
        copy.lang = (lang == "en") ? "en" : "fr"

        if let start = AppSettings.parseHHMM(lunchWindowStart),
           let end = AppSettings.parseHHMM(lunchWindowEnd),
           end > start {
            copy.lunchWindowStart = DayCore.formatTime(start)
            copy.lunchWindowEnd = DayCore.formatTime(end)
        } else {
            copy.lunchWindowStart = AppSettings.default.lunchWindowStart
            copy.lunchWindowEnd = AppSettings.default.lunchWindowEnd
        }
        return copy
    }

    // MARK: - "HH:MM" parsing (strict, for settings validation)

    /// Minutes since midnight, or nil when the text is not a valid "H:MM"/"HH:MM".
    /// `DayCore.parseHHMM` is deliberately lenient (it belongs to the arithmetic
    /// core); settings need a strict variant so bad input is rejected, not coerced.
    static func parseHHMM(_ text: String) -> Int? {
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
}

// MARK: - Persistence

enum SettingsStore {
    /// One key, one JSON blob: simplest thing that survives schema drift
    /// (a decode failure falls back to defaults rather than to partial state).
    static let key = "adpMaster.settings.v1"

    static func load(defaults: UserDefaults = .standard) -> AppSettings {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode(AppSettings.self, from: data)
        else { return .default }
        return decoded.normalized
    }

    static func save(_ settings: AppSettings, defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: key)
    }
}
