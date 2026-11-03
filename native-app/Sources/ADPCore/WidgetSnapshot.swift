// WidgetSnapshot.swift — the app → widget snapshot schema and file location,
// shared by the app (writer, Sources/ADPMaster/WidgetSnapshot.swift) and the
// widget extension (reader).
//
// Contents are deliberately limited to times and integers: no cookie value, no
// token, no password, no ADP identifier ever reaches this file.

import Foundation

/// Plain synthesized Codable. Unknown keys from older files (`updatedAt`,
/// `open`, `entriesCount`) are ignored; a file missing a key fails to decode and
/// the widget falls back to its "not signed in" state.
public struct WidgetSnapshot: Codable, Equatable {
    /// "fr" (default) or "en".
    public var lang: String
    /// ADP session probed and alive.
    public var valid: Bool
    /// Minutes worked today (already lunch-adjusted by `DayCore.computeDay`).
    public var worked: Int
    /// Minutes left before the daily target (0 when reached).
    public var remaining: Int
    /// Daily target in minutes.
    public var target: Int
    /// "in" / "out" — direction of the next punch.
    public var nextAction: String
    /// "HH:MM" of the last punch today, nil when there is none.
    public var lastPunchTime: String?

    public init(
        lang: String,
        valid: Bool,
        worked: Int,
        remaining: Int,
        target: Int,
        nextAction: String,
        lastPunchTime: String?
    ) {
        self.lang = lang
        self.valid = valid
        self.worked = worked
        self.remaining = remaining
        self.target = target
        self.nextAction = nextAction
        self.lastPunchTime = lastPunchTime
    }

    /// Snapshot of an already-computed day. A logged-out snapshot (nil day)
    /// still carries the configured target so the widget can show
    /// "cible 7h 24m" next to a "not signed in" state.
    public init(lang: String, valid: Bool, day: DayResult?, fallbackTarget: Int) {
        self.init(
            lang: lang,
            valid: valid,
            worked: day?.worked ?? 0,
            remaining: day?.remaining ?? 0,
            target: day?.target ?? fallbackTarget,
            nextAction: day?.nextAction ?? "in",
            lastPunchTime: day?.entries.last?.time
        )
    }

    /// What the widget shows when the app has never published anything (or the
    /// file does not decode).
    public static let loggedOut = WidgetSnapshot(
        lang: "fr", valid: false, worked: 0, remaining: 0, target: 0,
        nextAction: "in", lastPunchTime: nil
    )

    /// Team-prefixed App Group shared by the app and the widget. Required on
    /// modern macOS: chronod kills widget extensions whose group containers are
    /// rejected, and macOS 26 rejects groups not prefixed by the signing team ID
    /// (see CodexBar issue #533). Both are signed with it by Xcode automatic signing.
    public static let appGroupID = "Y5M72SD82P.com.legallais.adpmaster"

    /// `<base>/Library/Application Support/ADPMaster/snapshot.json`, where base is
    /// the App Group container, or `fallbackBase` when the group does not resolve
    /// (the widget's sandbox container; each process spells it differently).
    public static func fileURL(fallbackBase: URL) -> URL {
        (FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)
            ?? fallbackBase)
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("ADPMaster", isDirectory: true)
            .appendingPathComponent("snapshot.json")
    }
}
