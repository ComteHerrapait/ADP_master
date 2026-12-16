// AppSettings.swift — user-tunable settings, persisted as one JSON blob in UserDefaults.
//
// Defaults follow `docs/BUSINESS-RULES.md` §1 (7h24 target, 45 min lunch,
// French UI).
// The lunch window is not a setting: it is fixed at 11:30–14:15 in `DayCore`.
//
// Persistence is funnelled through `SettingsStore` only: views never touch
// UserDefaults directly, so load/save stays in one place.

import ADPCore
import Foundation

struct AppSettings: Codable, Equatable {
    /// Target is stored as hours + minutes; the effective total is
    /// `targetHours * 60 + targetMinutes`.
    var targetHours: Int
    var targetMinutes: Int
    var lunchMinutes: Int
    /// "fr" (default), "en", or "system" (follow the system language).
    var lang: String
    var notifyEnabled: Bool
    /// Auto-fill the real ADP sign-in form with the saved Keychain credential.
    /// Off until the user stores a password (the save offer turns it on).
    var autoLoginEnabled: Bool
    /// Attempt the auto-fill without showing the login window (the attempt is
    /// then completely invisible). Only meaningful when `autoLoginEnabled` is
    /// true.
    var headlessLogin: Bool
    /// Schedule the lunch return reminder automatically after a lunch clock-out.
    var lunchReminderEnabled: Bool
    /// Enable the local MCP control server. Off by default.
    var mcpEnabled: Bool

    static let `default` = AppSettings(
        targetHours: 7,
        targetMinutes: 24,
        lunchMinutes: 45,
        lang: "fr",
        notifyEnabled: true,
        autoLoginEnabled: false,
        headlessLogin: false,
        lunchReminderEnabled: false,
        mcpEnabled: false
    )

    // MARK: - Coding (legacy-compatible)

    /// Blobs written by older versions still carry the two lunch-window keys:
    /// `Codable` ignores unknown keys, so they decode fine and are dropped.
    private enum CodingKeys: String, CodingKey {
        case targetHours, targetMinutes, lunchMinutes
        case lang, notifyEnabled
        case autoLoginEnabled, headlessLogin
        case lunchReminderEnabled, mcpEnabled
    }

    /// Settings blobs written before the credential fields existed decode with
    /// the documented defaults instead of failing (a failed decode would fall
    /// back to `AppSettings.default` and silently reset every other setting).
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = AppSettings.default
        targetHours = try container.decode(Int.self, forKey: .targetHours)
        targetMinutes = try container.decode(Int.self, forKey: .targetMinutes)
        lunchMinutes = try container.decode(Int.self, forKey: .lunchMinutes)
        lang = try container.decode(String.self, forKey: .lang)
        notifyEnabled = try container.decode(Bool.self, forKey: .notifyEnabled)
        autoLoginEnabled = try container.decodeIfPresent(Bool.self, forKey: .autoLoginEnabled)
            ?? fallback.autoLoginEnabled
        headlessLogin = try container.decodeIfPresent(Bool.self, forKey: .headlessLogin)
            ?? fallback.headlessLogin
        lunchReminderEnabled = try container.decodeIfPresent(Bool.self, forKey: .lunchReminderEnabled)
            ?? fallback.lunchReminderEnabled
        mcpEnabled = try container.decodeIfPresent(Bool.self, forKey: .mcpEnabled)
            ?? fallback.mcpEnabled
    }

    /// Memberwise init (the custom `init(from:)` above removes the synthesized one).
    init(
        targetHours: Int,
        targetMinutes: Int,
        lunchMinutes: Int,
        lang: String,
        notifyEnabled: Bool,
        autoLoginEnabled: Bool = false,
        headlessLogin: Bool = false,
        lunchReminderEnabled: Bool = false,
        mcpEnabled: Bool = false
    ) {
        self.targetHours = targetHours
        self.targetMinutes = targetMinutes
        self.lunchMinutes = lunchMinutes
        self.lang = lang
        self.notifyEnabled = notifyEnabled
        self.autoLoginEnabled = autoLoginEnabled
        self.headlessLogin = headlessLogin
        self.lunchReminderEnabled = lunchReminderEnabled
        self.mcpEnabled = mcpEnabled
    }

    /// Conversion to the ADPCore value type consumed by `DayCore.computeDay`.
    var daySettings: DaySettings {
        DaySettings(
            targetMinutes: targetHours * 60 + targetMinutes,
            lunchMinutes: lunchMinutes
        )
    }

    /// Values coming from disk (or a future schema) are clamped instead of
    /// trusted: a corrupt blob must never produce a broken day computation.
    var normalized: AppSettings {
        var copy = self
        copy.targetHours = min(max(targetHours, 0), 23)
        copy.targetMinutes = min(max(targetMinutes, 0), 59)
        copy.lunchMinutes = min(max(lunchMinutes, 0), 600)
        copy.lang = ["system", "fr", "en"].contains(lang) ? lang : "fr"
        return copy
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
