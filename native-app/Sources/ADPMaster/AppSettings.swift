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
    /// Target is stored the way the extension stores it (hours + minutes), so
    /// `DaySettings.targetMinutes(hours:minutes:)` can be reused verbatim.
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
    /// Mirrors `SMAppService.mainApp` (M4). Only meaningful when the executable
    /// runs from a `.app` bundle; see the popover's inline settings section.
    var launchAtLogin: Bool

    static let `default` = AppSettings(
        targetHours: 7,
        targetMinutes: 24,
        lunchMinutes: 45,
        lunchWindowStart: "11:30",
        lunchWindowEnd: "14:15",
        lang: "fr",
        notifyEnabled: true,
        lunchReminderEnabled: true,
        launchAtLogin: false
    )

    /// Explicit memberwise initializer: declaring `init(from:)` below suppresses
    /// the synthesized one.
    init(
        targetHours: Int,
        targetMinutes: Int,
        lunchMinutes: Int,
        lunchWindowStart: String,
        lunchWindowEnd: String,
        lang: String,
        notifyEnabled: Bool,
        lunchReminderEnabled: Bool,
        launchAtLogin: Bool = false
    ) {
        self.targetHours = targetHours
        self.targetMinutes = targetMinutes
        self.lunchMinutes = lunchMinutes
        self.lunchWindowStart = lunchWindowStart
        self.lunchWindowEnd = lunchWindowEnd
        self.lang = lang
        self.notifyEnabled = notifyEnabled
        self.lunchReminderEnabled = lunchReminderEnabled
        self.launchAtLogin = launchAtLogin
    }

    // MARK: - Codable (backward compatible)

    private enum CodingKeys: String, CodingKey {
        case targetHours, targetMinutes, lunchMinutes
        case lunchWindowStart, lunchWindowEnd
        case lang, notifyEnabled, lunchReminderEnabled
        case launchAtLogin
    }

    /// Hand-written decoder: `launchAtLogin` arrived in M4, so blobs written by
    /// M3 (no such key) must still load instead of falling back to defaults.
    /// Older keys stay required — the `SettingsStore` fallback covers corruption.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        targetHours = try container.decode(Int.self, forKey: .targetHours)
        targetMinutes = try container.decode(Int.self, forKey: .targetMinutes)
        lunchMinutes = try container.decode(Int.self, forKey: .lunchMinutes)
        lunchWindowStart = try container.decode(String.self, forKey: .lunchWindowStart)
        lunchWindowEnd = try container.decode(String.self, forKey: .lunchWindowEnd)
        lang = try container.decode(String.self, forKey: .lang)
        notifyEnabled = try container.decode(Bool.self, forKey: .notifyEnabled)
        lunchReminderEnabled = try container.decode(Bool.self, forKey: .lunchReminderEnabled)
        launchAtLogin = try container.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
    }

    /// Conversion to the ADPCore value type consumed by `DayCore.computeDay`.
    var daySettings: DaySettings {
        DaySettings(
            targetMinutes: DaySettings.targetMinutes(hours: targetHours, minutes: targetMinutes),
            lunchMinutes: lunchMinutes,
            lunchWindowStart: lunchWindowStart,
            lunchWindowEnd: lunchWindowEnd
        )
    }

    var targetDisplay: String {
        DayCore.formatDuration(DaySettings.targetMinutes(hours: targetHours, minutes: targetMinutes))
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
            copy.lunchWindowStart = AppSettings.formatHHMM(start)
            copy.lunchWindowEnd = AppSettings.formatHHMM(end)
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

    /// Minutes since midnight → "HH:MM".
    static func formatHHMM(_ minutes: Int) -> String {
        let clamped = min(max(minutes, 0), 1439)
        return "\(twoDigits(clamped / 60)):\(twoDigits(clamped % 60))"
    }

    private static func twoDigits(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }

    /// True when both window bounds parse and the end is strictly after the start.
    static func isValidWindow(start: String, end: String) -> Bool {
        guard let startMinutes = parseHHMM(start), let endMinutes = parseHHMM(end) else { return false }
        return endMinutes > startMinutes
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

    static func reset(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
    }
}
