// ADPMasterWidget.swift — WidgetKit extension (large only).
//
// Hard constraints, by design:
//   • The widget NEVER talks to ADP: no URLSession, no cookie store, no auth.
//   • The widget NEVER punches: it is display-only. A tap anywhere opens the
//     app (`adpmaster://open`); punching happens only from the popover.
//   • The only input is the snapshot JSON the app writes (schema and path in
//     Sources/ADPCore/WidgetSnapshot.swift). Missing/undecodable → "not signed in".
//
// Visual design: the popover's always-dark card, ring-dominant. Large family
// only: header (label + next-punch chip), a big progress ring whose centre
// carries the signed figure ("-3h 12m" / "+0h 10m"), then the worked/target and
// last-punch details. Solid `#1d1d20` container background (no system material:
// widgets cannot render live blur), 16 pt content margins, SF Pro with tabular
// digits on every figure.

import ADPCore
import Foundation
import SwiftUI
import WidgetKit

// MARK: - Entry point

@main
struct ADPMasterWidgetBundle: WidgetBundle {
    var body: some Widget {
        ADPMasterWidget()
    }
}

struct ADPMasterWidget: Widget {
    /// Must match the identifier used by `WidgetCenter` (kind is stable: changing
    /// it would orphan every instance already on a user's desktop).
    private let kind = "ADPMasterWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: SnapshotProvider()) { entry in
            ADPMasterWidgetView(entry: entry)
        }
        .configurationDisplayName("ADP Master")
        .description("Restant aujourd'hui · prochain pointage / Remaining today · next punch")
        .supportedFamilies([.systemLarge])
        // Strict, uniform grid: drop the system widget margins; the view draws
        // its own 16 pt inset.
        .contentMarginsDisabled()
    }
}

// MARK: - Snapshot (read-only)

extension WidgetSnapshot {
    /// What the widget shows when the app has never published anything (or the
    /// file does not decode).
    static let loggedOut = WidgetSnapshot(
        lang: "fr", valid: false, worked: 0, remaining: 0, target: 0,
        nextAction: "in", lastPunchTime: nil
    )

    /// Static gallery/snapshot preview data only (never read from disk, never
    /// written): a representative mid-day state — 4h 12m worked of 7h 24m,
    /// clocked in, punched out at 12:45, so the gallery shows a live-looking day
    /// instead of the "not signed in" placeholder.
    static let galleryPreview = WidgetSnapshot(
        lang: "fr", valid: true, worked: 252, remaining: 192, target: 444,
        nextAction: "out", lastPunchTime: "12:45"
    )

    /// Reads the app's snapshot. Fallback when the App Group does not resolve:
    /// the sandboxed widget's home, i.e. its own container Data dir.
    static func read() -> WidgetSnapshot {
        let url = fileURL(fallbackBase: FileManager.default.homeDirectoryForCurrentUser)
        return (try? JSONDecoder().decode(WidgetSnapshot.self, from: Data(contentsOf: url))) ?? .loggedOut
    }
}

// MARK: - Timeline

/// Diagnostic trail for the widget extension: appends one bounded line to
/// `Library/Application Support/ADPMaster/widget.log` in the shared App Group
/// container on every provider call. Widgets have no console, so this file is
/// the only way to tell "timeline never requested" (stale/orphan instance)
/// apart from "requested but read failed" (container/permission issue).
/// Rotation keeps it under 64 KB. The snapshot contains times only — no
/// secrets — so logging its counters is safe.
private enum WidgetLog {
    static func write(_ message: String) {
        let fileManager = FileManager.default
        let base = fileManager.containerURL(forSecurityApplicationGroupIdentifier: WidgetSnapshot.appGroupID)
            ?? fileManager.homeDirectoryForCurrentUser
        let directory = base
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("ADPMaster", isDirectory: true)
        let url = directory.appendingPathComponent("widget.log")

        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        if let size = (try? fileManager.attributesOfItem(atPath: url.path))?[.size] as? Int,
           size > 64_000 {
            try? fileManager.removeItem(at: url)
        }

        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let line = "\(ISO8601DateFormatter().string(from: Date())) [build \(build)] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }

        if let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }
}

struct SnapshotEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
}

struct SnapshotProvider: TimelineProvider {

    /// 15 min: WidgetKit's budget is tight and the app pushes a reload on every
    /// refresh anyway, so this is only a safety net for a dead/quit app.
    private static let refreshInterval: TimeInterval = 15 * 60

    func placeholder(in context: Context) -> SnapshotEntry {
        SnapshotEntry(date: Date(), snapshot: .loggedOut)
    }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        // The gallery preview has no real data: show a representative day.
        if context.isPreview {
            completion(SnapshotEntry(date: Date(), snapshot: .galleryPreview))
            return
        }
        let snapshot = WidgetSnapshot.read()
        WidgetLog.write(
            "snapshot family=\(String(describing: context.family)) "
            + "group=\(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: WidgetSnapshot.appGroupID) != nil) "
            + "valid=\(snapshot.valid) worked=\(snapshot.worked) remaining=\(snapshot.remaining) target=\(snapshot.target)"
        )
        completion(SnapshotEntry(date: Date(), snapshot: snapshot))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        let snapshot = WidgetSnapshot.read()
        WidgetLog.write(
            "timeline family=\(String(describing: context.family)) "
            + "group=\(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: WidgetSnapshot.appGroupID) != nil) "
            + "valid=\(snapshot.valid) worked=\(snapshot.worked) remaining=\(snapshot.remaining) target=\(snapshot.target)"
        )
        let entry = SnapshotEntry(date: Date(), snapshot: snapshot)
        let next = Date().addingTimeInterval(Self.refreshInterval)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

// MARK: - Deep link (opens the app; nothing is written to ADP here)

private enum WidgetLink {
    static let open = URL(string: "adpmaster://open")!
}

// MARK: - Views

struct ADPMasterWidgetView: View {

    let entry: SnapshotEntry

    private var snapshot: WidgetSnapshot { entry.snapshot }
    private var strings: Strings { Strings(lang: snapshot.lang) }

    var body: some View {
        Group {
            if snapshot.valid {
                large
            } else {
                loggedOutLarge
            }
        }
        // Strict, uniform grid: the system margins are disabled on the
        // configuration, so this 16 pt inset is the only one.
        .padding(16)
        // Whole-widget link: "open the app".
        .widgetURL(WidgetLink.open)
        // Always-dark card: the palette is tuned for `#1d1d20`.
        .containerBackground(for: .widget) {
            Palette.background
        }
    }

    // MARK: Large (ring-dominant)

    private var large: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            Spacer(minLength: 0)

            ring(diameter: 180, lineWidth: 13)
                .frame(maxWidth: .infinity, alignment: .center)

            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 6) {
                workedTargetRow
                lastPunchRow
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var loggedOutLarge: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "person.crop.circle.badge.exclamationmark")
                    .font(.title2)
                    .foregroundStyle(Palette.textSecondary)
                Text(strings.loggedOut)
                    .font(.headline)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
            }

            Text(strings.loggedOutPrompt)
                .font(.callout)
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 8)

            logInButton()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    /// "Restant" label on the left (over-time once the target is reached), next-
    /// punch direction chip on the right.
    private var header: some View {
        HStack(spacing: 6) {
            Label(
                isDone ? strings.overtimeLabel : strings.remaining,
                systemImage: isDone ? "clock.badge.checkmark" : "hourglass"
            )
            .font(.subheadline)
            .foregroundStyle(Palette.textSecondary)
            .lineLimit(1)

            Spacer(minLength: 4)

            HStack(spacing: 3) {
                Image(systemName: directionSymbol)
                    .font(.system(size: 11, weight: .semibold))
                Text(directionLabel)
                    .font(.caption)
                    .lineLimit(1)
            }
            .foregroundStyle(Palette.textSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(Palette.border))
            .accessibilityElement(children: .combine)
        }
    }

    /// "Travaillé 4h 12m / cible 7h 24m".
    private var workedTargetRow: some View {
        Text(strings.workedTarget(
            worked: DayCore.formatDuration(snapshot.worked),
            target: DayCore.formatDuration(snapshot.target)
        ))
        .font(.callout)
        .monospacedDigit()
        .foregroundStyle(Palette.textSecondary)
        .lineLimit(1)
        .minimumScaleFactor(0.75)
    }

    /// "→ 12:45", or nothing when the day has no punch yet.
    @ViewBuilder
    private var lastPunchRow: some View {
        if let last = snapshot.lastPunchTime {
            Text("→ \(last)")
                .font(.callout)
                .monospacedDigit()
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(1)
                .accessibilityLabel("\(strings.lastPunch) \(last)")
        }
    }

    /// "Log in" call-to-action when the session is not valid: opens the app,
    /// which presents its login window.
    private func logInButton() -> some View {
        Link(destination: WidgetLink.open) {
            Label(strings.connect, systemImage: "person.crop.circle")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(Palette.buttonBlue)
        .controlSize(.large)
    }

    /// Shared ring: track/arc/label sizes scale with the diameter (the label is
    /// one glyph wider when signed, so it scales down instead of truncating).
    private func ring(diameter: CGFloat, lineWidth: CGFloat) -> some View {
        Ring(
            fraction: progressFraction,
            done: isDone,
            diameter: diameter,
            lineWidth: lineWidth,
            label: ringLabel,
            font: .system(size: diameter * 0.17, weight: .semibold),
            labelPadding: lineWidth + 4
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ringLabel)
    }

    /// Signed centre figure of the ring: "-3h 12m" while time remains, "+0h 10m"
    /// of over-time once the target is reached, "–" unsynced. The sign replaces
    /// the old "Restant" / "Heures sup." caption inside the ring.
    private var ringLabel: String {
        guard snapshot.valid else { return "–" }
        return isDone
            ? "+" + DayCore.formatDuration(max(0, snapshot.worked - snapshot.target))
            : "-" + DayCore.formatDuration(snapshot.remaining)
    }

    private var isDone: Bool { snapshot.valid && snapshot.remaining <= 0 }

    /// Same clamp/`target == 0` convention as the popover progress bar.
    private var progressFraction: Double {
        guard snapshot.valid else { return 0 }
        guard snapshot.target > 0 else { return 1 }
        return min(max(Double(snapshot.worked) / Double(snapshot.target), 0), 1)
    }

    /// Next punch direction, as an SF Symbol + short label.
    private var directionSymbol: String {
        snapshot.nextAction == "out" ? "arrow.down.circle.fill" : "arrow.up.circle.fill"
    }

    private var directionLabel: String {
        snapshot.nextAction == "out" ? strings.subOut : strings.subIn
    }
}
