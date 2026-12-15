// ADPMasterApp.swift — M3 entry point: menu-bar-only app.
//
// No Dock icon (accessory activation policy + LSUIElement in the bundle).
// AppKit owns the menu bar item (`NSStatusItem`) and hosts the popover in an
// `NSPopover`. Settings are drill-in pages inside the same popover. SwiftUI
// has no window scene; `Settings` is an empty placeholder.
// The heavy WKWebView only exists during the transient login flow.
//
// The app delegate bridges SwiftUI page heights to `NSPopover.contentSize`.
// `NSAnimationContext` animates the resize with the shared motion duration.

import ADPCore
import AppKit
import Combine
import Foundation
import QuartzCore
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
        // the popover, including the Settings pages. Remove the empty system
        // Settings command so no blank window is reachable from the app menu.
        Settings {
            EmptyView()
        }
        .commands {
            CommandGroup(replacing: .appSettings) {}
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

    /// Single app state. Every popover page observes it.
    let state = AppState()

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    /// Router of the current popover. It owns the active page.
    private var router = PopoverRouter()
    /// Last content height applied to the popover. It filters duplicate
    /// SwiftUI height reports.
    private var lastContentHeight: CGFloat = 0
    private var cancellables = Set<AnyCancellable>()
    /// Time of the last popover close. A transient close on the status item
    /// mouse-down must not reopen the popover on the mouse-up.
    private var lastPopoverClose: Date?
    /// Local key monitor for ⌘, (open Settings), ⌘[ (back), Esc (back or
    /// close), ⌘W (close the popover) and ⌘Q (quit while the popover is shown).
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
        installKeyMonitor()
        state.refreshCredentialPresence()
    }

    /// Local key monitor: it only receives events while the app is active.
    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleLocalKeyDown(event)
        }
    }

    /// Esc and ⌘[ go back one level. Esc on Main closes the popover unless the
    /// inline punch editor is open. ⌘, opens the popover on Settings. ⌘W closes
    /// the popover and leaves the login window its system shortcut. ⌘Q quits
    /// while the popover is shown. Other key events pass through unchanged.
    private func handleLocalKeyDown(_ event: NSEvent) -> NSEvent? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let commandFlags = flags.intersection([.command, .option, .control, .shift])

        // Escape key.
        if event.keyCode == 53, commandFlags.isEmpty {
            return handleEscapeInPopover(event)
        }

        guard commandFlags == .command else { return event }

        switch event.charactersIgnoringModifiers?.lowercased() {
        case ",":
            guard !hasPresentedModal else { return event }
            if popover?.isShown == true {
                guard isPopoverKeyEvent(event) else { return event }
                openSettings()
                return nil
            }
            if isOtherAppWindowKey() { return event }
            openSettings()
            return nil
        case "[":
            guard isPopoverKeyEvent(event), !hasPresentedModal, router.page != .main else {
                return event
            }
            router.goBack()
            return nil
        case "w":
            guard isPopoverKeyEvent(event), !hasPresentedModal else { return event }
            closePopover()
            return nil
        case "q":
            guard popover?.isShown == true else { return event }
            NSApp.terminate(nil)
            return nil
        default:
            return event
        }
    }

    /// Escape handling for the popover. On a subpage it goes back one level. On
    /// Main it closes the popover, unless the inline punch-time editor is open:
    /// that editor owns Escape and cancels itself.
    private func handleEscapeInPopover(_ event: NSEvent) -> NSEvent? {
        guard isPopoverKeyEvent(event) else { return event }
        // A displayed alert or sheet owns Escape and other keys.
        if hasPresentedModal {
            return event
        }
        if router.page != .main {
            router.goBack()
            return nil
        }
        if router.isEditingPunchTime {
            return event
        }
        closePopover()
        return nil
    }

    /// True when the popover is shown and the key event targets its window.
    /// Keys for the login window or another window pass through.
    private func isPopoverKeyEvent(_ event: NSEvent) -> Bool {
        guard let popover, popover.isShown,
              let window = popover.contentViewController?.view.window
        else { return false }
        return event.window === window
    }

    /// True when a visible app window other than the popover is key, such as
    /// the login window. Popover-only commands leave the key event to it.
    private func isOtherAppWindowKey() -> Bool {
        guard let keyWindow = NSApp.keyWindow, keyWindow.isVisible else { return false }
        if let popoverWindow = popover?.contentViewController?.view.window,
           keyWindow === popoverWindow {
            return false
        }
        return true
    }

    /// True when a modal alert or an attached sheet is up.
    private var hasPresentedModal: Bool {
        if NSApp.modalWindow != nil {
            return true
        }
        if let window = popover?.contentViewController?.view.window,
           window.attachedSheet != nil {
            return true
        }
        return false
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
        // A menu-bar click always starts on Main.
        showPopover(startingAt: .main)
    }

    /// Opens a fresh popover on `page`. A new popover starts on Main unless the
    /// caller asks for Settings. The initial content size is measured before
    /// the show, so the first frame has no jump.
    private func showPopover(startingAt page: PopoverPage) {
        guard let button = statusItem?.button else { return }

        state.start()
        state.refreshCredentialPresence()
        Task { await state.refreshStatus() }

        let router = PopoverRouter(page: page)
        self.router = router

        let root = PopoverHostView(router: router) { [weak self] height in
            self?.contentHeightDidChange(height)
        }
        .environmentObject(state)
        let hosting = NSHostingController(rootView: root)
        // The bridge owns the height. Automatic preferred-content sizing would
        // fight the SwiftUI slide and double-resize the popover.
        hosting.sizingOptions = []

        let fitted = hosting.sizeThatFits(
            in: CGSize(width: PopoverMetrics.width, height: 0)
        )
        let initialHeight = max(1, fitted.height)

        let popover = NSPopover()
        popover.behavior = .transient
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.contentViewController = hosting
        popover.contentSize = NSSize(width: PopoverMetrics.width, height: initialHeight)
        popover.delegate = self
        self.popover = popover
        lastContentHeight = initialHeight

        // Activate the accessory app so the controls and text fields accept input.
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    private func closePopover() {
        popover?.performClose(nil)
    }

    /// Bridges a SwiftUI page height to `NSPopover.contentSize`. The resize runs
    /// in the same layout turn as the page transition and uses the shared
    /// duration. The timing curve is monotonic: it never overshoots the height.
    private func contentHeightDidChange(_ height: CGFloat) {
        guard let popover, popover.isShown else { return }
        let target = max(1, height)
        guard abs(target - lastContentHeight) > 0.5 else { return }
        lastContentHeight = target
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let size = NSSize(width: PopoverMetrics.width, height: target)

        NSAnimationContext.runAnimationGroup { context in
            context.duration = PopoverMotion.resolvedDuration(reduceMotion: reduceMotion)
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            context.allowsImplicitAnimation = true
            popover.contentSize = size
        }
    }

    /// Opens the popover on Settings. An open popover navigates to Settings. A
    /// closed popover is shown directly on Settings.
    private func openSettings() {
        if popover?.isShown == true {
            router.navigate(to: .settings)
        } else {
            showPopover(startingAt: .settings)
        }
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
        // The right-click handler closes the popover before showing the menu.
        // Drop any popover still animating out and open a fresh one on Settings.
        if let old = popover {
            old.close()
            popover = nil
        }
        lastContentHeight = 0
        showPopover(startingAt: .settings)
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

    /// Keep banners visible while the app is frontmost (the popover open, say):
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
        guard let closed = notification.object as? NSPopover, closed === popover else {
            return
        }
        popover = nil
        router = PopoverRouter()
        lastContentHeight = 0
    }
}
