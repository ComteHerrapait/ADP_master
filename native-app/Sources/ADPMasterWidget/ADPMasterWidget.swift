// ADPMasterWidget.swift — WidgetKit extension (small + medium).
//
// Hard constraints, by design:
//   • The widget NEVER talks to ADP: no URLSession, no cookie store, no auth.
//   • The widget NEVER punches: it is display-only. A tap anywhere opens the
//     app (`adpmaster://open`); punching happens only from the popover.
//   • The only input is the snapshot JSON the app writes (schema and path in
//     Sources/ADPCore/WidgetSnapshot.swift). Missing/undecodable → "not signed in".
//
// Visual design: the always-dark card of the popover mockup
// (docs/designs/punch-assist-revised-popover.html), palette in ADPCore
// `Palette`. Solid `#1d1d20` container background (no system material), a
// `#f2f2f4` / `#a9a9b2` text hierarchy, one information column per family, SF
// Symbols, a `#2c2c30` capsule direction chip, a compact progress ring
// (worked/target — `#4f9bff` while time remains, `#34c759` once the target is
// reached) whose centre carries the signed figure ("-3h 12m" / "+0h 10m").
// Every figure is `.monospacedDigit()`.

import ADPCore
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
        .supportedFamilies([.systemSmall, .systemMedium])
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
        completion(SnapshotEntry(date: Date(), snapshot: WidgetSnapshot.read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        let entry = SnapshotEntry(date: Date(), snapshot: WidgetSnapshot.read())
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
    @Environment(\.widgetFamily) private var family

    let entry: SnapshotEntry

    private var snapshot: WidgetSnapshot { entry.snapshot }
    private var strings: Strings { Strings(lang: snapshot.lang) }

    var body: some View {
        Group {
            switch family {
            case .systemMedium: medium
            default: small
            }
        }
        // Whole-widget link: "open the app".
        .widgetURL(WidgetLink.open)
        // Always-dark card: the mockup's solid surface, not the system widget
        // material — the palette is tuned for `#1d1d20` and only reads correctly
        // on it.
        .containerBackground(for: .widget) {
            Palette.background
        }
    }

    // MARK: Small (single column: label · ring · footer row)

    private var small: some View {
        VStack(alignment: .leading, spacing: 4) {
            if snapshot.valid {
                Text(isDone ? strings.overtimeLabel : strings.remaining)
                    .font(.caption2)
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)

                // The ring carries both the figure (signed centre text) and the
                // worked/target progress (arc), so it replaces the old hero
                // number + linear bar pair. 34 pt (not 30): the signed label is
                // one glyph wider, so the extra room keeps it legible.
                ring(diameter: 34, lineWidth: 4)
                    .frame(maxWidth: .infinity, alignment: .center)

                Spacer(minLength: 0)

                compactPunchTime
            } else {
                loggedOutSmall
            }
        }
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var loggedOutSmall: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: "person.crop.circle.badge.exclamationmark")
                    .font(.caption)
                    .foregroundStyle(Palette.textSecondary)
                Text(strings.loggedOut)
                    .font(.caption2)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }

            Text("–")
                .font(.system(size: 24, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Palette.textSecondary)

            Spacer(minLength: 0)

            logInButton(compact: true)
        }
    }

    // MARK: Medium (header · ring column + details column)

    private var medium: some View {
        VStack(alignment: .leading, spacing: 6) {
            if snapshot.valid {
                header

                HStack(spacing: 12) {
                    // Left column: the ring with its remaining/overtime figure
                    // centred inside, target caption directly underneath.
                    VStack(alignment: .leading, spacing: 3) {
                        ring(diameter: 44, lineWidth: 5)

                        Text(strings.targetLegend(DayCore.formatDuration(snapshot.target)))
                            .font(.caption2)
                            .foregroundStyle(Palette.textSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }

                    // Right column: worked/target, last punch.
                    VStack(alignment: .leading, spacing: 3) {
                        workedTargetRow

                        mediumLastPunch
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                loggedOutMedium
            }
        }
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    /// "Restant" label on the left (over-time once the target is reached), next-
    /// punch direction chip on the right (this merges what used to be a
    /// duplicated separate direction line).
    private var header: some View {
        HStack(spacing: 6) {
            Label(
                isDone ? strings.overtimeLabel : strings.remaining,
                systemImage: isDone ? "clock.badge.checkmark" : "hourglass"
            )
            .font(.caption)
            .foregroundStyle(Palette.textSecondary)
            .lineLimit(1)

            Spacer(minLength: 4)

            HStack(spacing: 3) {
                Image(systemName: directionSymbol)
                    .font(.system(size: 10, weight: .semibold))
                Text(directionLabel)
                    .font(.caption2)
                    .lineLimit(1)
            }
            .foregroundStyle(Palette.textSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(Palette.border))
            .accessibilityElement(children: .combine)
        }
    }

    /// "Travaillé 4h 12m / cible 7h 24m" — the medium details column.
    private var workedTargetRow: some View {
        Text(strings.workedTarget(
            worked: DayCore.formatDuration(snapshot.worked),
            target: DayCore.formatDuration(snapshot.target)
        ))
        .font(.caption)
        .foregroundStyle(Palette.textSecondary)
        .lineLimit(1)
        .minimumScaleFactor(0.75)
    }

    /// "→ 12:45", or nothing when the day has no punch yet.
    @ViewBuilder
    private var mediumLastPunch: some View {
        if let last = snapshot.lastPunchTime {
            Text("→ \(last)")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(1)
                .accessibilityLabel("\(strings.lastPunch) \(last)")
        }
    }

    private var loggedOutMedium: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "person.crop.circle.badge.exclamationmark")
                    .font(.title3)
                    .foregroundStyle(Palette.textSecondary)
                Text(strings.loggedOut)
                    .font(.headline)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
            }

            Text(strings.loggedOutPrompt)
                .font(.caption)
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(2)
                .minimumScaleFactor(0.85)

            Spacer(minLength: 4)

            logInButton(compact: false)
        }
    }

    // MARK: Shared pieces

    /// "Log in" call-to-action when the session is not valid: a link that
    /// raises the app, which presents its login window.
    private func logInButton(compact: Bool) -> some View {
        Link(destination: WidgetLink.open) {
            Label(strings.connect, systemImage: "person.crop.circle")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .frame(maxWidth: compact ? nil : .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(Palette.buttonBlue)
    }

    /// "→ 12:45" when a punch exists, "Aucun pointage" on a fresh day.
    @ViewBuilder
    private var compactPunchTime: some View {
        if let last = snapshot.lastPunchTime {
            Text("→ \(last)")
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(1)
                .accessibilityLabel("\(strings.lastPunch) \(last)")
        } else {
            Text(strings.noPunchYet)
                .font(.caption2)
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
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
            font: .system(size: diameter * 0.26, weight: .semibold, design: .rounded),
            labelPadding: lineWidth + 1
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
