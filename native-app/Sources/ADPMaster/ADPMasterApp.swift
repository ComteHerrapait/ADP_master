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
        MenuBarExtra {
            PopoverView()
                .environmentObject(state)
                .onAppear {
                    // Bootstraps the app if the launch notification was missed, and
                    // refreshes whenever the popover is opened.
                    state.start()
                    state.refreshCredentialPresence()
                    Task { await state.refreshStatus() }
                }
        } label: {
            MenuBarLabelView(state: state)
                .onAppear { state.start() }
        }
        .menuBarExtraStyle(.window)
    }
}

/// Notification availability shared by the delegate and `AppState` (which
/// posts the notifications).
enum PunchNotification {
    /// `UNUserNotificationCenter.current()` is unusable when the process has no
    /// bundle identifier (a bare `swift run` binary): every notification path is
    /// skipped there instead of trapping. Same condition as `SMAppService`.
    static var isAvailable: Bool {
        Bundle.main.bundleIdentifier != nil
    }
}

/// `adpmaster://` deep links (declared in the bundle's `CFBundleURLTypes`).
///
/// The widget is display-only: its single link, `open`, just raises the app.
/// No deep link punches.
enum URLScheme {
    static let name = "adpmaster"
}

/// Belt and braces with `LSUIElement`: a bare SwiftPM binary has no Info.plist,
/// so the activation policy is set in code too.
///
/// M4: also the `UNUserNotificationCenter` delegate, so a click on a
/// notification banner opens ADP.
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        configureNotifications()
    }

    // MARK: - URL scheme (`adpmaster://…`)

    /// Widget deep links (`open`, or anything unknown): bring the app forward.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            handle(url)
        }
    }

    /// Only activates the app: the popover is menu-bar driven, so there is no
    /// route to dispatch and nothing is ever punched from a URL.
    private func handle(_ url: URL) {
        guard url.scheme?.lowercased() == URLScheme.name else { return }
        // `adpmaster://open` → host "open"; tolerate a `adpmaster:open` form.
        let route = (url.host ?? url.path).lowercased()
        logLine("[app] url: adpmaster://\(route)")
        NSApp.activate(ignoringOtherApps: true)
    }

    /// The login window closing must never quit the app.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    // MARK: - Notifications

    private func configureNotifications() {
        guard PunchNotification.isAvailable else {
            logLine("[notif] skipped: no bundle identifier (run from the .app bundle)")
            return
        }

        let center = UNUserNotificationCenter.current()
        center.delegate = self

        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            let detail = error.map { "error: \($0.localizedDescription)" } ?? "no error"
            logLine("[notif] authorization granted: \(granted) · \(detail)")
        }
    }

    /// Notifications carry no actions (nothing punches from a notification):
    /// a plain click on the banner opens ADP, like the extension's
    /// `chrome.notifications.onClicked`. Dismissal does nothing.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let action = response.actionIdentifier
        logLine("[notif] action: \(action)")

        if action == UNNotificationDefaultActionIdentifier {
            Task { @MainActor in
                if let url = URL(string: AdpClient.referer) {
                    NSWorkspace.shared.open(url)
                }
            }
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

/// Mirrors the extension badge text.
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
                .monospacedDigit()
        }
        .help(state.menuBarTooltip)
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

// MARK: - Previews

#Preview { MenuBarLabelView(state: previewState(punchesAgo: [180])) }
