// ADPMasterApp.swift — M3 entry point: menu-bar-only app.
//
// No Dock icon (accessory activation policy + LSUIElement in the bundle).
// AppKit owns the menu bar item (`NSStatusItem`) and hosts the popover in an
// `NSPopover`. SwiftUI has no window scene; `Settings` is an empty placeholder.
// The heavy WKWebView only exists during the transient login flow.

import ADPCore
import AppKit
import Combine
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

    init() {
        // AppKit owns the .help delay and exposes no public API for it. The
        // undocumented default is in milliseconds; register it before launch.
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 300])
    }

    var body: some Scene {
        // The app has no SwiftUI window. AppDelegate owns the status item and
        // the popover. Settings open from SettingsWindowController.
        Settings {
            EmptyView()
        }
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
/// The delegate owns the single `AppState`, the status item and the popover.
/// M4: also the `UNUserNotificationCenter` delegate, so a click on a
/// notification banner is logged and dismissed (nothing opens).
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {

    /// Single app state. The popover and the settings window share it.
    let state = AppState()

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var cancellables = Set<AnyCancellable>()
    /// Time of the last popover close. A transient close on the status item
    /// mouse-down must not reopen the popover on the mouse-up.
    private var lastPopoverClose: Date?
    /// Local key monitor for ⌘, (open Settings) and ⌘W (close Settings).
    private var keyMonitor: Any?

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

        state.start()
        installStatusItem()
        observeStateChanges()
        observeSettingsOpen()
        installKeyMonitor()
        state.refreshCredentialPresence()
    }

    /// Closes the popover when the settings window opens from any path.
    private func observeSettingsOpen() {
        NotificationCenter.default.publisher(for: .adpSettingsDidOpen)
            .sink { [weak self] _ in
                Task { @MainActor in
                    self?.closePopover()
                }
            }
            .store(in: &cancellables)
    }

    /// Local key monitor: it only receives events while the app is active.
    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleLocalKeyDown(event)
        }
    }

    /// ⌘, opens Settings and closes the popover. ⌘W closes the key Settings
    /// window. Other key events pass through unchanged.
    private func handleLocalKeyDown(_ event: NSEvent) -> NSEvent? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.intersection([.command, .option, .control, .shift]) == .command else {
            return event
        }

        switch event.charactersIgnoringModifiers?.lowercased() {
        case ",":
            closePopover()
            SettingsWindowController.shared.show(state: state)
            return nil
        case "w":
            if let window = NSApp.keyWindow, isSettingsWindow(window) {
                window.performClose(nil)
                return nil
            }
            return event
        default:
            return event
        }
    }

    /// True only for the Settings window. Other windows keep the system close
    /// behavior for ⌘W.
    private func isSettingsWindow(_ window: NSWindow) -> Bool {
        window === SettingsWindowController.shared.window
    }

    /// The login window closing must never quit the app.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    // MARK: - Status item

    /// Installs the menu bar item. The button handles left and right clicks.
    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
            button.imageHugsTitle = true
            button.imageScaling = .scaleProportionallyDown
        }
        statusItem = item
        updateStatusItem()
    }

    /// Keeps the status item label, glyph and tooltip in sync with `state`.
    private func observeStateChanges() {
        state.objectWillChange
            .sink { [weak self] _ in
                // `objectWillChange` fires before the value changes. Update on
                // the next main run loop turn to read the new value.
                Task { @MainActor in
                    self?.updateStatusItem()
                }
            }
            .store(in: &cancellables)
    }

    /// Applies the current state to the status item button.
    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        let done = state.menuBarDone
        let color: NSColor = done ? .systemGreen : .labelColor

        let title = statusItemTitle(color: color)
        let image = statusGlyph()
        button.attributedTitle = title
        button.image = image
        // A nil tint keeps the default template color and adapts to light and
        // dark menu bars.
        button.contentTintColor = done ? .systemGreen : nil
        button.toolTip = state.menuBarTooltip

        // Measure the glyph and the title on every update, so the item never
        // clips when the label changes ("3h12" → "+6m" → "OK").
        let titleWidth = title.size().width
        let imageWidth = image?.size.width ?? 0
        let gap: CGFloat = imageWidth > 0 && titleWidth > 0 ? 5 : 0
        let horizontalPadding: CGFloat = 8
        let width = imageWidth + gap + titleWidth + horizontalPadding
        statusItem?.length = width.rounded(.up)
    }

    /// Title text: an optional DEBUG "DEV" marker, then the monospaced label.
    private func statusItemTitle(color: NSColor) -> NSAttributedString {
        let title = NSMutableAttributedString()
        #if DEBUG
        title.append(NSAttributedString(
            string: "DEV ",
            attributes: [
                .font: NSFont.systemFont(ofSize: 9, weight: .semibold),
                .foregroundColor: color,
            ]
        ))
        #endif
        title.append(NSAttributedString(
            string: state.menuBarLabel,
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(
                    ofSize: NSFont.systemFontSize,
                    weight: .regular
                ),
                .foregroundColor: color,
            ]
        ))
        return title
    }

    /// Template glyph for `state.menuBarStatus`. The template image inverts
    /// with the light and dark menu bar.
    private func statusGlyph() -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
        let image = NSImage(
            systemSymbolName: glyphName,
            accessibilityDescription: state.strings.appName
        )?.withSymbolConfiguration(configuration)
        image?.isTemplate = true
        return image
    }

    /// Glyph name for each status. Same mapping as the old SwiftUI label.
    private var glyphName: String {
        switch state.menuBarStatus {
        case .grinding: return "clock.fill"
        case .okay: return "checkmark.circle.fill"
        case .overtime: return "clock.badge.exclamationmark"
        case .down: return "exclamationmark.triangle.fill"
        case .none: return "clock.fill"
        }
    }

    // MARK: - Click and menu

    /// Left click toggles the popover. Right click and control-click open the
    /// quit menu.
    @objc private func handleStatusItemClick(_ sender: Any?) {
        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseUp
            || (event?.type == .leftMouseUp && event?.modifierFlags.contains(.control) == true)
        if isRightClick {
            closePopover()
            showQuitMenu()
        } else {
            togglePopover()
        }
    }

    /// Closes the popover when it is open. Otherwise it opens the popover.
    private func togglePopover() {
        if popover?.isShown == true {
            closePopover()
            return
        }
        // A transient popover can close on the mouse-down of the status item.
        // The mouse-up action must not reopen it right away.
        if let lastPopoverClose, Date().timeIntervalSince(lastPopoverClose) < 0.3 {
            return
        }
        showPopover()
    }

    /// Opens the popover and runs the same bootstrap as the old popover onAppear.
    private func showPopover() {
        guard let button = statusItem?.button else { return }
        let popover = self.popover ?? makePopover()

        state.start()
        state.refreshCredentialPresence()
        Task { await state.refreshStatus() }

        // Activate the accessory app so the controls and text fields accept input.
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    private func closePopover() {
        popover?.performClose(nil)
    }

    /// Builds the popover. The hosting controller reports the SwiftUI content
    /// size, so the popover resizes when the content changes.
    private func makePopover() -> NSPopover {
        let popover = NSPopover()
        popover.behavior = .transient
        let hosting = NSHostingController(
            rootView: PopoverView().environmentObject(state)
        )
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting
        popover.delegate = self
        self.popover = popover
        return popover
    }

    /// Shows a menu with Settings and Quit.
    private func showQuitMenu() {
        guard let statusItem else { return }
        let menu = NSMenu()
        let settingsItem = NSMenuItem(
            title: state.strings.settingsMenuItem,
            action: #selector(openSettingsFromMenu(_:)),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)
        menu.addItem(.separator())
        let quitItem = NSMenuItem(
            title: state.strings.quit,
            action: #selector(quit(_:)),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        // A temporary menu makes the status item button pop the menu on click.
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func openSettingsFromMenu(_ sender: Any?) {
        closePopover()
        SettingsWindowController.shared.show(state: state)
    }

    @objc private func quit(_ sender: Any?) {
        NSApp.terminate(nil)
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
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        logLine("[notif] action: \(response.actionIdentifier)")
        completionHandler()
    }

    /// Keep banners visible while the app is frontmost (Settings open, say):
    /// the popover is never "foreground" enough to deserve silence.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}

extension AppDelegate: NSPopoverDelegate {
    func popoverDidClose(_ notification: Notification) {
        lastPopoverClose = Date()
    }
}
