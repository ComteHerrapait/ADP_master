// ADPMasterWidget.swift — WidgetKit extension (small + medium).
//
// Hard constraints, by design:
//   • The widget NEVER talks to ADP: no URLSession, no cookie store, no auth.
//   • The widget NEVER punches. Its Pointer button is a deep link
//     (`adpmaster://punch`) that opens the app's confirmation window; the punch
//     only happens after the user clicks in that window.
//   • The only input is the snapshot JSON the app writes (see
//     Sources/ADPMaster/WidgetSnapshot.swift). Missing file → "not signed in".
//
// Visual design: the always-dark card of the popover mockup
// (docs/designs/punch-assist-revised-popover.html), palette below in
// `WidgetPalette`. Solid `#1d1d20` container background (no system material), a
// `#f2f2f4` / `#a9a9b2` text hierarchy, one information column per family, SF
// Symbols, a `#2c2c30` capsule direction chip, a compact progress ring
// (worked/target — `#4f9bff` while time remains, `#34c759` once the target is
// reached) whose centre carries the signed figure ("-3h 12m" / "+0h 10m"), and
// a `#2f6fed` `.borderedProminent` action button (green once done). Every figure
// is `.monospacedDigit()`.
//
// The snapshot schema is mirrored by the private `WidgetSnapshot` decoder below;
// every field is optional-tolerant so an older file cannot crash the widget.

import ADPCore
import AppIntents
import AppKit
import SwiftUI
import WidgetKit

// MARK: - Palette

/// Fixed palette, sampled from the popover mockup
/// (`docs/designs/punch-assist-revised-popover.html`). The widget is always
/// dark: it never follows the system appearance, so these are opaque literals
/// rather than semantic/asset colours.
private enum WidgetPalette {
    /// Card surface — the widget container background.
    static let card = Color(hex: 0x1D1D20)
    /// Dividers, ring track, chip fill.
    static let track = Color(hex: 0x2C2C30)
    /// Primary text (figures, titles).
    static let textPrimary = Color(hex: 0xF2F2F4)
    /// Secondary text (captions, legends, last punch).
    static let textSecondary = Color(hex: 0xA9A9B2)
    /// Progress arc while time remains.
    static let ringProgress = Color(hex: 0x4F9BFF)
    /// Primary action button fill.
    static let buttonBlue = Color(hex: 0x2F6FED)
    /// Done state: arc, signed "+" figure, punch button.
    static let green = Color(hex: 0x34C759)
}

private extension Color {
    /// Opaque sRGB colour from `0xRRGGBB`, so the palette above reads exactly
    /// like the mockup's hex values.
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}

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

// MARK: - Snapshot (read-only mirror of the app's schema)

/// Decoded snapshot. All fields optional-tolerant: a partially written or older
/// file degrades to the "not signed in" state instead of failing the timeline.
struct WidgetSnapshot: Decodable, Equatable {
    var updatedAt: String?
    var lang: String
    var valid: Bool
    var worked: Int
    var remaining: Int
    var target: Int
    var open: Bool
    var nextAction: String
    var lastPunchTime: String?
    var entriesCount: Int

    private enum CodingKeys: String, CodingKey {
        case updatedAt, lang, valid, worked, remaining, target
        case open, nextAction, lastPunchTime, entriesCount
    }

    /// Explicit memberwise initializer (declaring `init(from:)` suppresses the
    /// synthesized one) — used for previews and the "no snapshot" placeholder.
    init(
        updatedAt: String? = nil,
        lang: String = "fr",
        valid: Bool = false,
        worked: Int = 0,
        remaining: Int = 0,
        target: Int = 0,
        open: Bool = false,
        nextAction: String = "in",
        lastPunchTime: String? = nil,
        entriesCount: Int = 0
    ) {
        self.updatedAt = updatedAt
        self.lang = lang
        self.valid = valid
        self.worked = worked
        self.remaining = remaining
        self.target = target
        self.open = open
        self.nextAction = nextAction
        self.lastPunchTime = lastPunchTime
        self.entriesCount = entriesCount
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
        lang = try container.decodeIfPresent(String.self, forKey: .lang) ?? "fr"
        valid = try container.decodeIfPresent(Bool.self, forKey: .valid) ?? false
        worked = try container.decodeIfPresent(Int.self, forKey: .worked) ?? 0
        remaining = try container.decodeIfPresent(Int.self, forKey: .remaining) ?? 0
        target = try container.decodeIfPresent(Int.self, forKey: .target) ?? 0
        open = try container.decodeIfPresent(Bool.self, forKey: .open) ?? false
        nextAction = try container.decodeIfPresent(String.self, forKey: .nextAction) ?? "in"
        lastPunchTime = try container.decodeIfPresent(String.self, forKey: .lastPunchTime)
        entriesCount = try container.decodeIfPresent(Int.self, forKey: .entriesCount) ?? 0
    }

    /// What the widget shows when the app has never published anything.
    static let loggedOut = WidgetSnapshot()

    /// Static gallery/snapshot preview data only (never read from disk, never
    /// written): a representative mid-day state — 4h 12m worked of 7h 24m,
    /// clocked in, punched out at 12:45, so the gallery shows a live-looking day
    /// instead of the "not signed in" placeholder.
    static let galleryPreview = WidgetSnapshot(
        updatedAt: ISO8601DateFormatter().string(from: Date()),
        lang: "fr",
        valid: true,
        worked: 252,
        remaining: 192,
        target: 444,
        open: true,
        nextAction: "out",
        lastPunchTime: "12:45",
        entriesCount: 3
    )
}

/// Reads `<group container>/Library/Application Support/ADPMaster/snapshot.json`.
///
/// Mirrors `WidgetSnapshotStore.directoryURL` in the app target (mirrored, not
/// shared: the widget target must not depend on the app executable). Fallback
/// when the App Group does not resolve: the sandboxed widget's home, i.e. its own
/// container Data dir — the same path as the app's `widgetContainerURL`.
private enum SnapshotFile {

    /// Must equal `WidgetSnapshotStore.appGroupID`.
    static let appGroupID = "Y5M72SD82P.com.legallais.adpmaster"

    static var url: URL {
        (FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)
            ?? FileManager.default.homeDirectoryForCurrentUser)
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("ADPMaster", isDirectory: true)
            .appendingPathComponent("snapshot.json")
    }

    static func read() -> WidgetSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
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
        completion(SnapshotEntry(date: Date(), snapshot: SnapshotFile.read() ?? .loggedOut))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        let entry = SnapshotEntry(date: Date(), snapshot: SnapshotFile.read() ?? .loggedOut)
        let next = Date().addingTimeInterval(Self.refreshInterval)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

// MARK: - Strings

/// Tiny FR/EN table for the widget only. The app's `Strings` type lives in the
/// app executable and cannot be imported here; wording is kept identical.
struct WidgetStrings {
    let lang: String

    init(lang: String) {
        self.lang = lang == "en" ? "en" : "fr"
    }

    private func pick(_ fr: String, _ en: String) -> String { lang == "fr" ? fr : en }

    var remaining: String { pick("Restant", "Remaining") }
    var worked: String { pick("Travaillé", "Worked") }
    var target: String { pick("Cible", "Target") }
    var done: String { pick("travail terminé", "work done") }
    /// Header label once the target is reached (over-time replaces the remaining).
    var overtimeLabel: String { pick("Heures sup.", "Over time") }
    var punch: String { pick("Pointer", "Punch") }
    var logIn: String { pick("Se connecter", "Log in") }
    var lastPunch: String { pick("Dernier pointage", "Last punch") }
    var loggedOut: String { pick("Non connecté", "Not signed in") }
    var loggedOutPrompt: String {
        pick("Ouvrez ADP Master pour vous connecter.", "Open ADP Master to sign in.")
    }
    var noPunch: String { pick("Aucun pointage", "No punch yet") }
    var clockIn: String { pick("Entrée", "Clock-in") }
    var clockOut: String { pick("Sortie", "Clock-out") }

    func workedTarget(worked: String, target: String) -> String {
        pick("Travaillé \(worked) / cible \(target)", "Worked \(worked) / target \(target)")
    }

    /// Caption under the ring, e.g. "Cible 7h 24m" / "Target 7h 24m".
    func targetLegend(_ t: String) -> String {
        pick("Cible \(t)", "Target \(t)")
    }
}

// MARK: - Intents (deep links only — nothing is written to ADP here)

private enum WidgetLink {
    static let punch = URL(string: "adpmaster://punch")!
    static let open = URL(string: "adpmaster://open")!
}

/// Widget **Pointer** button: opens the app's punch confirmation window.
///
/// The extension only requests the URL: `AppDelegate.application(_:open:)` turns
/// it into `AppState.startPunchFlow()`, i.e. the same confirmation window the
/// popover uses. Nothing is punched until the user clicks in that window.
///
/// Note: `NSWorkspace.open` is the app-launching route the design specifies; a
/// sandboxed extension can be denied URL opening by the system, in which case
/// only the widget's own link areas (`widgetURL`) still work.
struct PunchIntent: AppIntent {
    static var title: LocalizedStringResource = "Pointer"
    static var description = IntentDescription(
        "Ouvre la fenêtre de confirmation du pointage dans ADP Master."
    )

    func perform() async throws -> some IntentResult {
        NSWorkspace.shared.open(WidgetLink.punch)
        return .result()
    }
}

/// "Log in" button when the snapshot says the session is not valid: raises the
/// app, which presents its login window.
struct OpenAppIntent: AppIntent {
    static var title: LocalizedStringResource = "Ouvrir ADP Master"
    static var description = IntentDescription("Ouvre ADP Master.")

    func perform() async throws -> some IntentResult {
        NSWorkspace.shared.open(WidgetLink.open)
        return .result()
    }
}

// MARK: - Views

struct ADPMasterWidgetView: View {
    @Environment(\.widgetFamily) private var family

    let entry: SnapshotEntry

    private var snapshot: WidgetSnapshot { entry.snapshot }
    private var strings: WidgetStrings { WidgetStrings(lang: snapshot.lang) }

    var body: some View {
        Group {
            switch family {
            case .systemMedium: medium
            default: small
            }
        }
        // Whole-widget link (outside the interactive buttons): "open the app".
        .widgetURL(WidgetLink.open)
        // Always-dark card: the mockup's solid surface, not the system widget
        // material — the palette is tuned for `#1d1d20` and only reads correctly
        // on it.
        .containerBackground(for: .widget) {
            WidgetPalette.card
        }
    }

    // MARK: Small (single column: label · ring · footer row)

    private var small: some View {
        VStack(alignment: .leading, spacing: 4) {
            if snapshot.valid {
                Text(isDone ? strings.overtimeLabel : strings.remaining)
                    .font(.caption2)
                    .foregroundStyle(WidgetPalette.textSecondary)
                    .lineLimit(1)

                // The ring carries both the figure (signed centre text) and the
                // worked/target progress (arc), so it replaces the old hero
                // number + linear bar pair. 34 pt (not 30): the signed label is
                // one glyph wider, so the extra room keeps it legible.
                WidgetRing(
                    fraction: progressFraction,
                    done: isDone,
                    diameter: 34,
                    label: ringLabel
                )
                .frame(maxWidth: .infinity, alignment: .center)

                Spacer(minLength: 0)

                smallFooter
            } else {
                loggedOutSmall
            }
        }
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    /// Compact footer: "→ 12:45" (or "Aucun pointage") + the punch button.
    /// `ViewThatFits` keeps the time when it fits at the smallest small size and
    /// falls back to the button alone (never a truncated pair).
    private var smallFooter: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                compactPunchTime
                Spacer(minLength: 0)
                punchButton(compact: true)
            }
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                punchButton(compact: true)
            }
        }
        .controlSize(.small)
    }

    private var loggedOutSmall: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: "person.crop.circle.badge.exclamationmark")
                    .font(.caption)
                    .foregroundStyle(WidgetPalette.textSecondary)
                Text(strings.loggedOut)
                    .font(.caption2)
                    .foregroundStyle(WidgetPalette.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }

            Text("–")
                .font(.system(size: 24, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(WidgetPalette.textSecondary)

            Spacer(minLength: 0)

            logInButton(compact: true)
        }
    }

    // MARK: Medium (header · ring column + details/action column)

    private var medium: some View {
        VStack(alignment: .leading, spacing: 6) {
            if snapshot.valid {
                header

                HStack(spacing: 12) {
                    // Left column: the ring with its remaining/overtime figure
                    // centred inside, target caption directly underneath.
                    VStack(alignment: .leading, spacing: 3) {
                        WidgetRing(
                            fraction: progressFraction,
                            done: isDone,
                            diameter: 44,
                            label: ringLabel
                        )

                        Text(strings.targetLegend(DayCore.formatDuration(snapshot.target)))
                            .font(.caption2)
                            .foregroundStyle(WidgetPalette.textSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }

                    // Right column: worked/target, last punch, primary action.
                    VStack(alignment: .leading, spacing: 3) {
                        workedTargetRow

                        mediumLastPunch

                        Spacer(minLength: 2)

                        punchButton(compact: false)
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
            .foregroundStyle(WidgetPalette.textSecondary)
            .lineLimit(1)

            Spacer(minLength: 4)

            HStack(spacing: 3) {
                Image(systemName: directionSymbol)
                    .font(.system(size: 10, weight: .semibold))
                Text(directionLabel)
                    .font(.caption2)
                    .lineLimit(1)
            }
            .foregroundStyle(WidgetPalette.textSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(WidgetPalette.track))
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
        .foregroundStyle(WidgetPalette.textSecondary)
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
                .foregroundStyle(WidgetPalette.textSecondary)
                .lineLimit(1)
                .accessibilityLabel("\(strings.lastPunch) \(last)")
        }
    }

    private var loggedOutMedium: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "person.crop.circle.badge.exclamationmark")
                    .font(.title3)
                    .foregroundStyle(WidgetPalette.textSecondary)
                Text(strings.loggedOut)
                    .font(.headline)
                    .foregroundStyle(WidgetPalette.textPrimary)
                    .lineLimit(1)
            }

            Text(strings.loggedOutPrompt)
                .font(.caption)
                .foregroundStyle(WidgetPalette.textSecondary)
                .lineLimit(2)
                .minimumScaleFactor(0.85)

            Spacer(minLength: 4)

            logInButton(compact: false)
        }
    }

    // MARK: Shared pieces

    /// Primary action, full width in medium, compact (small control size) in small.
    /// Blue `#2f6fed` while time remains, green `#34c759` once done; the label is
    /// white on both fills.
    private func punchButton(compact: Bool) -> some View {
        Button(intent: PunchIntent()) {
            Label(strings.punch, systemImage: "clock.arrow.circlepath")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .frame(maxWidth: compact ? nil : .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(isDone ? WidgetPalette.green : WidgetPalette.buttonBlue)
    }

    private func logInButton(compact: Bool) -> some View {
        Button(intent: OpenAppIntent()) {
            Label(strings.logIn, systemImage: "person.crop.circle")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .frame(maxWidth: compact ? nil : .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(WidgetPalette.buttonBlue)
    }

    /// "→ 12:45" when a punch exists, "Aucun pointage" on a fresh day.
    @ViewBuilder
    private var compactPunchTime: some View {
        if let last = snapshot.lastPunchTime {
            Text("→ \(last)")
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(WidgetPalette.textSecondary)
                .lineLimit(1)
                .accessibilityLabel("\(strings.lastPunch) \(last)")
        } else {
            Text(strings.noPunch)
                .font(.caption2)
                .foregroundStyle(WidgetPalette.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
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
        snapshot.nextAction == "out" ? strings.clockOut : strings.clockIn
    }
}

/// Compact circular progress ring with the signed remaining/over-time figure
/// centred inside it: `#4f9bff` while time remains, `#34c759` once the target is
/// reached (figure and arc share that state).
///
/// The track is `#2c2c30`; the arc is `trim(from: 0, to: fraction)` rotated so it
/// starts at 12 o'clock and runs clockwise. Rounded caps keep the small sizes
/// from looking clipped. The centre text scales down instead of truncating (a
/// 34 pt ring only has ~24 pt of usable width, and the signed label is one glyph
/// wider than the old unsigned one).
private struct WidgetRing: View {
    let fraction: Double
    let done: Bool
    let diameter: CGFloat
    let label: String

    private var lineWidth: CGFloat { diameter >= 40 ? 5 : 4 }

    var body: some View {
        ZStack {
            Circle()
                .stroke(WidgetPalette.track, lineWidth: lineWidth)

            Circle()
                .trim(from: 0, to: fraction)
                .stroke(
                    done ? WidgetPalette.green : WidgetPalette.ringProgress,
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))

            Text(label)
                .font(.system(size: diameter * 0.26, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(done ? WidgetPalette.green : WidgetPalette.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .padding(.horizontal, lineWidth + 1)
        }
        .frame(width: diameter, height: diameter)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }
}
