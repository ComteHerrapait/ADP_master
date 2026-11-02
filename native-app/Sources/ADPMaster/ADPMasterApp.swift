// ADPMasterApp.swift — M3 entry point: menu-bar-only SwiftUI app.
//
// No Dock icon (accessory activation policy + LSUIElement in the bundle):
// the whole UI is the MenuBarExtra popover (settings live inline there).
// The heavy WKWebView only exists during the transient login flow.

import ADPCore
import AppKit
import SwiftUI
import UserNotifications

@main
struct ADPMasterApp: App {

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    @StateObject private var state = AppState()

    var body: some Scene {
        #if DEBUG_MODE
        // Debug mode: a regular window so the UI can be driven offline next to
        // the debug sidebar. Release keeps the menu-bar-only scene below.
        WindowGroup("ADP Master") {
            DebugRootView()
                .environmentObject(state)
        }
        .defaultSize(width: 720, height: 640)
        #else
        MenuBarExtra {
            PopoverView()
                .environmentObject(state)
        } label: {
            MenuBarLabelView(state: state)
        }
        .menuBarExtraStyle(.window)
        #endif
    }
}

/// Notification identifiers shared by the delegate (registration/dispatch) and
/// `AppState` (which posts the notifications).
enum PunchNotification {
    /// Category carrying the two actions.
    static let categoryID = "PUNCH"
    /// Action that actually punches (mirrors the extension's "Pointer" button).
    static let punchActionID = "PUNCH"
    /// Action that opens mon.adp.com in the default browser.
    static let openActionID = "OPEN"

    /// `UNUserNotificationCenter.current()` is unusable when the process has no
    /// bundle identifier (a bare `swift run` binary): every notification path is
    /// skipped there instead of trapping. Same condition as `SMAppService`.
    static var isAvailable: Bool {
        Bundle.main.bundleIdentifier != nil
    }
}

/// `adpmaster://` deep links (declared in the bundle's `CFBundleURLTypes`).
///
/// The widget only ever links: `punch` opens the app's confirmation window,
/// `open` just raises the app. No deep link punches by itself.
enum URLScheme {
    static let name = "adpmaster"
    static let punch = "adpmaster://punch"
    static let open = "adpmaster://open"
}

/// Belt and braces with `LSUIElement`: a bare SwiftPM binary has no Info.plist,
/// so the activation policy is set in code too.
///
/// M4: also the `UNUserNotificationCenter` delegate, so a click on a
/// notification action reaches `AppState`.
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {

    /// Set by `AppState.start()` once the delegate exists.
    weak var appState: AppState?

    /// Deep links received before `AppState` exists (cold launch from the
    /// widget). Replayed by `flushPendingURLs()`.
    private var pendingPunchRequest = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG_MODE
        // Debug mode is a normal app window: it needs a Dock icon and focus.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        #else
        NSApp.setActivationPolicy(.accessory)
        #endif
        configureNotifications()
    }

    // MARK: - URL scheme (`adpmaster://…`)

    /// Widget deep links. `punch` opens the confirmation window (the widget can
    /// never punch on its own); anything else just brings the app forward.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            handle(url)
        }
    }

    private func handle(_ url: URL) {
        guard url.scheme?.lowercased() == URLScheme.name else { return }
        // `adpmaster://punch` → host "punch"; tolerate a `adpmaster:punch` form.
        let route = (url.host ?? url.path).lowercased()
        logLine("[app] url: adpmaster://\(route)")

        switch route {
        case "punch":
            guard let appState else {
                // Cold launch: deliver once `AppState.start()` has run.
                pendingPunchRequest = true
                return
            }
            Task { @MainActor in
                await appState.handleExternalPunchRequest()
            }
        default:
            // "open" and anything unknown: the popover is menu-bar driven, so
            // activation is all there is to do.
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    /// Replays a deep link that arrived before the state was ready.
    func flushPendingURLs() {
        guard pendingPunchRequest, let appState else { return }
        pendingPunchRequest = false
        Task { @MainActor in
            await appState.handleExternalPunchRequest()
        }
    }

    /// Release: the login window closing must never quit the app.
    /// Debug: the debug window is a real window, so closing it quits.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        #if DEBUG_MODE
        // Debug mode has a real window: closing it quits, like a normal app.
        return true
        #else
        return false
        #endif
    }

    // MARK: - Notifications

    private func configureNotifications() {
        guard PunchNotification.isAvailable else {
            logLine("[notif] skipped: no bundle identifier (run from the .app bundle)")
            return
        }

        let center = UNUserNotificationCenter.current()
        center.delegate = self

        // Categories are registered before AppState exists, so the titles are
        // read straight from the persisted language.
        AppDelegate.registerCategories(strings: Strings(lang: SettingsStore.load().lang))

        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            let detail = error.map { "error: \($0.localizedDescription)" } ?? "no error"
            logLine("[notif] authorization granted: \(granted) · \(detail)")
        }
    }

    /// (Re)declares the "PUNCH" category; also called when the language changes
    /// so the action titles follow without a restart.
    static func registerCategories(strings: Strings) {
        guard PunchNotification.isAvailable else { return }

        let punch = UNNotificationAction(
            identifier: PunchNotification.punchActionID,
            title: strings.notifTargetPunch,
            options: []
        )
        let open = UNNotificationAction(
            identifier: PunchNotification.openActionID,
            title: strings.notifTargetOpen,
            options: []
        )
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(
                identifier: PunchNotification.categoryID,
                actions: [punch, open],
                intentIdentifiers: [],
                options: []
            )
        ])
    }

    /// A notification action is a user action: this is the only path that
    /// punches without the popover being visible (same exception as the
    /// extension's "Pointer" button).
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let action = response.actionIdentifier
        logLine("[notif] action: \(action)")

        switch action {
        case PunchNotification.punchActionID:
            Task { @MainActor [weak self] in
                await self?.appState?.punch()
            }
        case PunchNotification.openActionID, UNNotificationDefaultActionIdentifier:
            // Plain click on the banner: open ADP, like the extension's
            // `chrome.notifications.onClicked`.
            Task { @MainActor in
                if let url = URL(string: AdpClient.referer) {
                    NSWorkspace.shared.open(url)
                }
            }
        default:
            // Dismissed: nothing to do.
            break
        }
        completionHandler()
    }

    /// Keep banners visible while the app is frontmost (Settings open, say):
    /// the popover is never "foreground" enough to deserve silence.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}

/// Mirrors the extension badge text; also the safety net that bootstraps the
/// state in case the launch notification fires before `AppState` exists.
///
/// The clock glyph is the same motif as the app icon (artwork/AppIcon.icns), but
/// it is the SF Symbol and deliberately not a bitmap: a menu bar item must stay
/// template-adaptive (it inverts with the light/dark menu bar and the highlighted
/// state), which a raster image cannot do without shipping two variants.
///
/// The glyph follows `state.menuBarStatus`: clock while work remains, check once
/// the target is reached, exclamation-marked clock when the target is overrun.
struct MenuBarLabelView: View {
    @ObservedObject var state: AppState

    var body: some View {
        // `.firstTextBaseline` keeps the symbol and the digits on the same line:
        // plain `.center` alignment made the glyph sit visibly too high.
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: glyphName)
                .font(.system(size: 12))
            Text(state.menuBarLabel)
        }
        .help(state.menuBarTooltip)
        .onAppear {
            state.start()
        }
    }

    private var glyphName: String {
        switch state.menuBarStatus {
        case .grinding: return "clock.fill"
        case .okay: return "checkmark.circle.fill"
        case .overtime: return "clock.badge.exclamationmark"
        case .none: return "clock.fill"
        }
    }
}
