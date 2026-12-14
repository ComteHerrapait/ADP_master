// ADPMasterApp.swift — M3 entry point: menu-bar-only SwiftUI app.
//
// No Dock icon (accessory activation policy + LSUIElement in the bundle):
// the whole UI is the MenuBarExtra popover (settings live inline there).
// The heavy WKWebView only exists during the transient login flow.

import ADPCore
import AppKit
import Foundation
import SwiftUI
import UserNotifications

/// Runtime environment of this process.
enum AppEnvironment {
    /// Xcode runs the whole app in a "preview host" to feed the SwiftUI canvas.
    /// That host must not install the real menu bar item: its popover cannot
    /// render and it would probe ADP / open a login window as a side effect.
    static let isPreviewHost =
        ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
}

@main
struct ADPMasterApp: App {

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    @StateObject private var state = AppState()

    @State private var menuBarInserted = !AppEnvironment.isPreviewHost

    init() {
        // AppKit owns the .help delay and exposes no public API for it. The
        // undocumented default is in milliseconds; register it before launch.
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 300])
    }

    var body: some Scene {
        MenuBarExtra(isInserted: $menuBarInserted) {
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

/// Belt and braces with `LSUIElement`: a bare SwiftPM binary has no Info.plist,
/// so the activation policy is set in code too.
///
/// M4: also the `UNUserNotificationCenter` delegate, so a click on a
/// notification banner is logged and dismissed (nothing opens).
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        if AppEnvironment.isPreviewHost {
            logLine("[app] previews host: menu bar item disabled")
            return
        }

        configureNotifications()
        // Starts Sparkle now, not on the first popover open: the daily
        // `SUScheduledCheckInterval` check must run for a login item the user
        // may never click. Inert in DEBUG / keyless builds.
        _ = UpdateController.shared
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

    /// Notifications carry no actions: they never punch and they never open
    /// anything. A plain click on the banner only dismisses it; a click never
    /// opens ADP.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        logLine("[notif] action: \(response.actionIdentifier)")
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

/// Menu bar label text: `3h12` / `45m` / `+6m` / `OK` / `!` / `ADP`.
///
/// The clock glyph is the same motif as the app icon (artwork/AppIcon.icns), but
/// it is the SF Symbol and deliberately not a bitmap: a menu bar item must stay
/// template-adaptive (it inverts with the light/dark menu bar and the highlighted
/// state), which a raster image cannot do without shipping two variants.
///
/// The glyph follows `state.menuBarStatus`: clock while work remains, check once
/// the target is reached, exclamation-marked clock when the target is overrun,
/// warning triangle while ADP is down. The glyph and the text turn green when
/// the day is done (`state.menuBarDone`).
struct MenuBarLabelView: View {
    @ObservedObject var state: AppState

    var body: some View {
        HStack(alignment: .center, spacing: 4) {
            Image(systemName: glyphName)
                .font(.system(size: 12))
            #if DEBUG
            Text("DEV")
                .font(.system(size: 9, weight: .semibold))
            #endif
            Text(state.menuBarLabel)
                .monospacedDigit()
        }
        .foregroundStyle(state.menuBarDone ? Palette.green : Color.primary)
        .help(state.menuBarTooltip)
    }

    private var glyphName: String {
        switch state.menuBarStatus {
        case .grinding: return "clock.fill"
        case .okay: return "checkmark.circle.fill"
        case .overtime: return "clock.badge.exclamationmark"
        case .down: return "exclamationmark.triangle.fill"
        case .none: return "clock.fill"
        }
    }
}

// MARK: - Previews

#Preview { MenuBarLabelView(state: previewState(punchesAgo: [180])).padding(120) }
