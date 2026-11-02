// WidgetSnapshot.swift — the app → widget data channel.
//
// The widget extension is a separate process: it cannot read `AppState`, and it
// must never touch ADP (no cookies, no network, no auth). The app therefore
// writes a tiny JSON snapshot after every refresh and asks WidgetKit to reload:
//
//   AppState.apply(result) → WidgetSnapshotStore.write(...) → reloadAllTimelines()
//   WidgetKit timeline provider → WidgetSnapshotStore.load() (read-only)
//
// Channel: a plain file in Application Support. The widget extension is
// SANDBOXED (macOS refuses to register an unsandboxed .appex), so its own
// `.applicationSupportDirectory` resolves INSIDE its container:
//
//   ~/Library/Containers/com.legallais.adpmaster.widget/Data/Library/Application Support/ADPMaster/
//
// The app is not sandboxed and therefore writes there explicitly (see
// `WidgetSnapshotStore.directoryURL`). No App Group is needed, and none is
// available on a free Apple Development account: both processes run as the
// same user, so ordinary user-owned directories are enough (nothing here is
// secret anyway).
//
// Contents are deliberately limited to times and integers: no cookie value, no
// token, no password, no ADP identifier ever reaches this file.

import ADPCore
import Foundation
import WidgetKit

/// Snapshot schema, versioned implicitly by the widget's decoder: every field is
/// optional-tolerant on the reader side, so an older snapshot never breaks the
/// widget (it just shows the "not signed in" state).
struct WidgetSnapshot: Codable, Equatable {
    /// Local ISO-8601 with offset, e.g. "2026-11-02T12:34:00+01:00".
    var updatedAt: String?
    /// "fr" (default) or "en".
    var lang: String
    /// ADP session probed and alive.
    var valid: Bool
    /// Minutes worked today (already lunch-adjusted by `DayCore.computeDay`).
    var worked: Int
    /// Minutes left before the daily target (0 when reached).
    var remaining: Int
    /// Daily target in minutes.
    var target: Int
    /// Currently clocked in.
    var open: Bool
    /// "in" / "out" — direction of the next punch.
    var nextAction: String
    /// "HH:MM" of the last punch today, nil when there is none.
    var lastPunchTime: String?
    /// Number of punches today (parity drives `nextAction`).
    var entriesCount: Int

    /// The "no session yet" state: what a missing/unreadable snapshot means.
    static let loggedOut = WidgetSnapshot(
        updatedAt: nil,
        lang: "fr",
        valid: false,
        worked: 0,
        remaining: 0,
        target: 0,
        open: false,
        nextAction: "in",
        lastPunchTime: nil,
        entriesCount: 0
    )
}

/// Read/write access to the widget's snapshot file, inside the shared App Group
/// container (fallback: the widget extension's sandbox container):
/// `~/Library/Group Containers/Y5M72SD82P.com.legallais.adpmaster/Library/Application Support/ADPMaster/snapshot.json`.
enum WidgetSnapshotStore {

    /// Bundle identifier of the embedded widget extension. The app hardcodes it
    /// (rather than reading CFBundleIdentifier of the .appex) because the app
    /// itself must agree with the path the sandboxed widget resolves on its own.
    static let widgetBundleID = "com.legallais.adpmaster.widget"

    /// Team-prefixed App Group shared by the app and the widget. Required on
    /// modern macOS: chronod kills widget extensions whose group containers are
    /// rejected, and macOS 26 rejects groups not prefixed by the signing team ID
    /// (see CodexBar issue #533). The app and the widget are both signed with
    /// this entitlement by make-app.sh.
    static let appGroupID = "Y5M72SD82P.com.legallais.adpmaster"

    /// The widget extension's container data directory:
    /// `~/Library/Containers/<widget bundle id>/Data` — the fallback channel when
    /// the App Group is not resolvable (stripped signature, old bundle).
    private static var widgetContainerURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers", isDirectory: true)
            .appendingPathComponent(widgetBundleID, isDirectory: true)
            .appendingPathComponent("Data", isDirectory: true)
    }

    /// Base directory for the snapshot: the shared App Group container when the
    /// entitlement resolves (both processes, same path), else the widget's own
    /// sandbox container.
    private static var baseURL: URL {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)
            ?? widgetContainerURL
    }

    /// `…/Application Support/ADPMaster` under the group container (or the
    /// widget container as a fallback), created on first write.
    static var directoryURL: URL {
        baseURL
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("ADPMaster", isDirectory: true)
    }

    static var fileURL: URL {
        directoryURL.appendingPathComponent("snapshot.json")
    }

    /// Atomic write: the widget polls this file from another process, so a
    /// half-written JSON must never be observable. Failures are logged, never
    /// fatal — a missing snapshot only degrades the widget.
    @discardableResult
    static func write(_ snapshot: WidgetSnapshot) -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            // Stable, human-readable output: the file is a debugging aid too.
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(snapshot)
            try data.write(to: fileURL, options: .atomic)
            return true
        } catch {
            logLine("[widget] snapshot write failed: \(error.localizedDescription)")
            return false
        }
    }

    /// Read side (used by the widget target's own mirrored decoder in practice;
    /// kept here so the app can self-check what it published).
    static func load() -> WidgetSnapshot? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }
}

// MARK: - Publication

extension AppState {

    /// Builds the snapshot from the already-computed state and asks WidgetKit to
    /// refresh. Called after every `apply(_:)` and on a settings change, i.e.
    /// exactly when the displayed numbers can move.
    ///
    /// Nothing here reads the client, cookies or credentials.
    func publishWidgetSnapshot() {
        #if DEBUG_MODE
        // Debug mode never publishes: the installed widget must not display
        // fake punches or a fake valid session.
        return
        #else
        let day = self.day
        let snapshot = WidgetSnapshot(
            updatedAt: DayCore.localISO(),
            lang: settings.lang,
            valid: isSessionValid,
            worked: day?.worked ?? 0,
            remaining: day?.remaining ?? 0,
            // A logged-out snapshot still carries the configured target so the
            // widget can show "cible 7h 24m" next to a "not signed in" state.
            target: day?.target ?? settings.daySettings.targetMinutes,
            open: day?.open ?? false,
            nextAction: day?.nextAction ?? "in",
            lastPunchTime: day?.entries.last.map {
                DayCore.formatTime(DayCore.toMinutes(iso: $0.iso))
            },
            entriesCount: day?.count ?? 0
        )

        guard WidgetSnapshotStore.write(snapshot) else { return }
        WidgetCenter.shared.reloadAllTimelines()
        logLine("[widget] snapshot published (valid: \(snapshot.valid) · entries: \(snapshot.entriesCount))")
        #endif
    }
}
