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
// The snapshot schema is mirrored by the private `WidgetSnapshot` decoder below;
// every field is optional-tolerant so an older file cannot crash the widget.

import ADPCore
import AppIntents
import AppKit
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
        // The gallery preview has no real data: show a representative state.
        if context.isPreview {
            completion(SnapshotEntry(date: Date(), snapshot: .loggedOut))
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
    var punch: String { pick("Pointer", "Punch") }
    var logIn: String { pick("Se connecter", "Log in") }
    var lastPunch: String { pick("Dernier pointage", "Last punch") }
    var loggedOut: String { pick("Non connecté", "Not signed in") }
    var noPunch: String { pick("Aucun pointage", "No punch yet") }
    var clockIn: String { pick("Entrée", "Clock-in") }
    var clockOut: String { pick("Sortie", "Clock-out") }

    func workedTarget(worked: String, target: String) -> String {
        pick("Travaillé \(worked) / cible \(target)", "Worked \(worked) / target \(target)")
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
        .containerBackground(for: .widget) {
            // Appearance-aware solid background: the default material can look
            // washed out on bright wallpapers and this widget is text-heavy.
            Color(nsColor: .controlBackgroundColor)
        }
    }

    // MARK: Small

    private var small: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(strings.remaining)
                .font(.caption2)
                .foregroundStyle(.secondary)

            Text(headline)
                .font(.system(size: 26, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.55)

            if snapshot.valid {
                MiniProgressBar(fraction: progressFraction, done: isDone)
            }

            Spacer(minLength: 0)

            footerLine
        }
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    // MARK: Medium

    private var medium: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(strings.remaining)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text(headline)
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)

                if snapshot.valid {
                    MiniProgressBar(fraction: progressFraction, done: isDone)
                    Text(strings.workedTarget(
                        worked: DayCore.formatDuration(snapshot.worked),
                        target: DayCore.formatDuration(snapshot.target)
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                } else {
                    Text(strings.loggedOut)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)
                footerLine
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(spacing: 8) {
                if snapshot.valid {
                    Button(intent: PunchIntent()) {
                        Label(strings.punch, systemImage: "clock")
                            .font(.callout.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                } else {
                    Button(intent: OpenAppIntent()) {
                        Label(strings.logIn, systemImage: "person.crop.circle")
                            .font(.callout.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                }

                Text(snapshot.valid ? directionLine : strings.loggedOut)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 0)
            }
            .frame(width: 120)
        }
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Shared pieces

    /// "7h 24m" · "travail terminé" when the target is reached · "–" unsynced.
    private var headline: String {
        guard snapshot.valid else { return "–" }
        return isDone ? strings.done : DayCore.formatDuration(snapshot.remaining)
    }

    private var isDone: Bool { snapshot.valid && snapshot.remaining <= 0 }

    /// Same clamp/`target == 0` convention as the popover progress bar.
    private var progressFraction: Double {
        guard snapshot.valid else { return 0 }
        guard snapshot.target > 0 else { return 1 }
        return min(max(Double(snapshot.worked) / Double(snapshot.target), 0), 1)
    }

    /// "→ 12:45" when a punch exists, "Aucun pointage" on a fresh day.
    @ViewBuilder
    private var footerLine: some View {
        if !snapshot.valid {
            Text(strings.loggedOut)
                .font(.caption2)
                .foregroundStyle(.secondary)
        } else if let last = snapshot.lastPunchTime {
            Text("→ \(last)")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .accessibilityLabel("\(strings.lastPunch) \(last)")
        } else {
            Text(strings.noPunch)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    /// "Entrée" / "Sortie" hint under the button (direction only, no action).
    private var directionLine: String {
        snapshot.nextAction == "out" ? strings.clockOut : strings.clockIn
    }
}

/// 8 pt worked/target bar: blue while time remains, green once done.
private struct MiniProgressBar: View {
    let fraction: Double
    let done: Bool

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.18))

                Capsule()
                    .fill(done ? Color.green : Color.blue)
                    .frame(width: max(0, geo.size.width * fraction))
            }
        }
        .frame(height: 8)
        .accessibilityHidden(true)
    }
}
