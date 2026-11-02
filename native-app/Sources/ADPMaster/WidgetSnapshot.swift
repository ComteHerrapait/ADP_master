// WidgetSnapshot.swift — the app → widget data channel.
//
// The widget extension is a separate process: it cannot read `AppState`, and it
// must never touch ADP (no cookies, no network, no auth). The app therefore
// writes a tiny JSON snapshot after every refresh and asks WidgetKit to reload:
//
//   AppState.apply(result) → WidgetSnapshotStore.write(...) → reloadAllTimelines()
//   WidgetKit timeline provider → WidgetSnapshot.fileURL (widget side, read-only)
//
// Channel: a plain JSON file in the team-prefixed App Group container
// (`WidgetSnapshot.appGroupID`). When the group does not resolve (stripped
// signature, old bundle), both sides fall back to the widget's sandbox
// container, which the unsandboxed app writes into explicitly:
//
//   ~/Library/Containers/com.legallais.adpmaster.widget/Data/Library/Application Support/ADPMaster/
//
// Contents are deliberately limited to times and integers: no cookie value, no
// token, no password, no ADP identifier ever reaches this file.

import ADPCore
import Foundation
import WidgetKit

/// Read/write access to the widget's snapshot file, inside the shared App Group
/// container (fallback: the widget extension's sandbox container):
/// `~/Library/Group Containers/Y5M72SD82P.com.legallais.adpmaster/Library/Application Support/ADPMaster/snapshot.json`.
enum WidgetSnapshotStore {

    /// Bundle identifier of the embedded widget extension. The app hardcodes it
    /// (rather than reading CFBundleIdentifier of the .appex) because the app
    /// itself must agree with the path the sandboxed widget resolves on its own.
    static let widgetBundleID = "com.legallais.adpmaster.widget"

    /// The widget extension's container data directory:
    /// `~/Library/Containers/<widget bundle id>/Data` — the fallback channel when
    /// the App Group is not resolvable (stripped signature, old bundle).
    private static var widgetContainerURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers", isDirectory: true)
            .appendingPathComponent(widgetBundleID, isDirectory: true)
            .appendingPathComponent("Data", isDirectory: true)
    }

    /// Shared App Group container, else the widget's own sandbox container.
    static var fileURL: URL {
        WidgetSnapshot.fileURL(fallbackBase: widgetContainerURL)
    }

    /// Atomic write: the widget polls this file from another process, so a
    /// half-written JSON must never be observable. Failures are logged, never
    /// fatal — a missing snapshot only degrades the widget.
    @discardableResult
    static func write(_ snapshot: WidgetSnapshot) -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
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
            lang: settings.lang,
            valid: isSessionValid,
            worked: day?.worked ?? 0,
            remaining: day?.remaining ?? 0,
            // A logged-out snapshot still carries the configured target so the
            // widget can show "cible 7h 24m" next to a "not signed in" state.
            target: day?.target ?? settings.daySettings.targetMinutes,
            nextAction: day?.nextAction ?? "in",
            lastPunchTime: day?.entries.last.map {
                DayCore.formatTime(DayCore.toMinutes(iso: $0.iso))
            }
        )

        guard WidgetSnapshotStore.write(snapshot) else { return }
        WidgetCenter.shared.reloadAllTimelines()
        logLine("[widget] snapshot published (valid: \(snapshot.valid) · entries: \(day?.count ?? 0))")
        #endif
    }
}
