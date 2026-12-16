// ADPMasterApp.swift — M3 entry point: menu-bar-only app.
//
// No Dock icon (accessory activation policy + LSUIElement in the bundle).
// AppKit owns the menu bar item (`NSStatusItem`) and hosts the popover in a
// borderless `PopoverPanel` without an arrow. Settings are drill-in pages
// inside the same popover. SwiftUI has no window scene; `Settings` is an
// empty placeholder.
// The heavy WKWebView only exists during the transient login flow.
//
// The app delegate bridges SwiftUI page heights to the panel frame height.
// `NSAnimationContext` animates the resize with the shared motion duration.

import ADPCore
import AppKit
import Combine
import Darwin
import Foundation
import QuartzCore
import SwiftUI
import UserNotifications

/// Process entry point. The `--mcp` stdio proxy runs before AppKit starts.
@main
@MainActor
enum ADPMasterMain {
    static func main() {
        if CommandLine.arguments.dropFirst().contains("--mcp") {
            _ = signal(SIGPIPE, SIG_IGN)
            exit(MCPStdioProxy.run())
        }
        ADPMasterApp.main()
    }
}

/// App version display: "1.5.0 (54)" from the bundle, or "dev" outside one.
enum AppVersion {
    static var display: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String
        let build = info?["CFBundleVersion"] as? String
        if let short, let build {
            return "\(short) (\(build))"
        }
        return "dev"
    }
}

/// Runtime environment of this process.
enum AppEnvironment {
    /// Xcode runs the whole app in a "preview host" to feed the SwiftUI canvas.
    /// That host must not install the real menu bar item: its popover cannot
    /// render and it would probe ADP / open a login window as a side effect.
    static let isPreviewHost =
        ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
}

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
    /// Borderless panel that hosts the popover content without an arrow.
    private var panel: PopoverPanel?
    /// Router of the current popover. It owns the active page.
    private var router = PopoverRouter()
    /// Last content height applied to the panel. It filters duplicate
    /// SwiftUI height reports.
    private var lastContentHeight: CGFloat = 0
    private var cancellables = Set<AnyCancellable>()
    /// Local key monitor for ⌘, (open Settings), ⌘[ (back), Esc (back or
    /// close), ⌘W (close the popover) and ⌘Q (quit while the popover is shown).
    private var keyMonitor: Any?
    /// Number of NSMenu popups currently tracking (SwiftUI Menu and Picker).
    private var menuTrackingDepth = 0
    /// Local monitor for mouse-down events delivered to this app.
    private var localMouseMonitor: Any?
    /// Global monitor for mouse-down events delivered to other apps.
    private var globalMouseMonitor: Any?
    /// Local MCP control server host. nil while MCP access is disabled.
    private var mcpHost: MCPServerHost?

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
        observeMenuTracking()
        observeAppDeactivation()
        installKeyMonitor()
        state.refreshCredentialPresence()

        if state.settings.mcpEnabled {
            let host = MCPServerHost(state: state)
            mcpHost = host
            host.setEnabled(true)
        }
        observeMCPSetting()
    }

    /// Starts or stops the MCP host when the setting changes.
    /// The host exists only while MCP access is enabled.
    private func observeMCPSetting() {
        state.$settings
            .map(\.mcpEnabled)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] enabled in
                Task { @MainActor in
                    self?.applyMCPSetting(enabled: enabled)
                }
            }
            .store(in: &cancellables)
    }

    private func applyMCPSetting(enabled: Bool) {
        if enabled {
            let host = mcpHost ?? MCPServerHost(state: state)
            mcpHost = host
            host.setEnabled(true)
        } else {
            mcpHost?.setEnabled(false)
            mcpHost = nil
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        mcpHost?.stop()
        mcpHost = nil
    }

    /// Observes app deactivation. Cmd+Tab or another app closes the panel.
    /// An attached sheet, alert or menu keeps it open.
    private func observeAppDeactivation() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidResignActive(_:)),
            name: NSApplication.didResignActiveNotification,
            object: nil
        )
    }

    @objc private func appDidResignActive(_ notification: Notification) {
        guard let panel, panel.isVisible else {
            removeMouseMonitors()
            return
        }
        guard !hasPresentedModalOrMenu else { return }
        closePopover()
    }

    /// Observes NSMenu tracking. SwiftUI Menu and Picker popups use NSMenu.
    /// They must not close the panel before their action runs.
    private func observeMenuTracking() {
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(menuDidBeginTracking(_:)),
            name: NSMenu.didBeginTrackingNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(menuDidEndTracking(_:)),
            name: NSMenu.didEndTrackingNotification,
            object: nil
        )
    }

    @objc private func menuDidBeginTracking(_ notification: Notification) {
        menuTrackingDepth += 1
    }

    @objc private func menuDidEndTracking(_ notification: Notification) {
        menuTrackingDepth = max(0, menuTrackingDepth - 1)
        guard menuTrackingDepth == 0, let panel, panel.isVisible else { return }
        // Wait for the menu window to leave before checking key status.
        Task { @MainActor [weak self, weak panel] in
            guard let self, let panel, self.panel === panel, panel.isVisible,
                  !panel.isKeyWindow else { return }
            if self.hasPresentedModalOrMenu { return }
            if NSApp.isActive {
                let keyWindow = NSApp.keyWindow
                let otherWindowKey = keyWindow != nil && keyWindow?.isVisible == true
                    && keyWindow !== panel
                    && keyWindow?.level != .popUpMenu && keyWindow?.level != .statusBar
                if otherWindowKey {
                    self.closePopover()
                } else {
                    panel.makeKey()
                }
            } else {
                self.closePopover()
            }
        }
    }

    // MARK: - Outside click

    /// Installs mouse-down monitors for outside-click dismissal. The local
    /// monitor sees clicks in this app. The global monitor sees clicks in
    /// other apps. A new install replaces any existing monitors.
    private func installMouseMonitors() {
        removeMouseMonitors()
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            guard let self else { return event }
            return self.handleLocalMouseDown(event)
        }
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleGlobalMouseDown()
            }
        }
    }

    /// Removes the outside-click monitors. Safe when no monitor is installed.
    private func removeMouseMonitors() {
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
            self.localMouseMonitor = nil
        }
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
    }

    /// Closes the panel when a mouse-down lands outside it. Clicks inside the
    /// panel, the status item, sheets, alerts and menu popups keep it open.
    private func handleLocalMouseDown(_ event: NSEvent) -> NSEvent? {
        guard let panel, panel.isVisible else {
            removeMouseMonitors()
            return event
        }
        if event.window === panel || event.window === statusItem?.button?.window {
            return event
        }
        if hasPresentedModalOrMenu { return event }
        closePopover()
        return event
    }

    /// Closes the panel when another app receives a mouse-down. Sheets, alerts
    /// and menu popups keep it open.
    private func handleGlobalMouseDown() {
        guard let panel, panel.isVisible else {
            removeMouseMonitors()
            return
        }
        if hasPresentedModalOrMenu { return }
        closePopover()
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
            if panel?.isVisible == true {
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
            guard panel?.isVisible == true else { return event }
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

    /// True when the panel is shown and the key event targets its window.
    /// Keys for the login window or another window pass through.
    private func isPopoverKeyEvent(_ event: NSEvent) -> Bool {
        guard let panel, panel.isVisible else { return false }
        return event.window === panel
    }

    /// True when a visible app window other than the panel is key, such as
    /// the login window. Popover-only commands leave the key event to it.
    private func isOtherAppWindowKey() -> Bool {
        guard let keyWindow = NSApp.keyWindow, keyWindow.isVisible else { return false }
        if let panel, keyWindow === panel {
            return false
        }
        return true
    }

    /// True when a modal alert or an attached sheet is up.
    private var hasPresentedModal: Bool {
        if NSApp.modalWindow != nil {
            return true
        }
        if let panel, panel.attachedSheet != nil {
            return true
        }
        return false
    }

    /// True when a sheet, alert or menu popup must keep the panel open.
    private var hasPresentedModalOrMenu: Bool {
        hasPresentedModal || menuTrackingDepth > 0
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
        let title = statusItemTitle()
        let image = statusGlyph()
        button.attributedTitle = title
        button.image = image
        // Keep the default template color. A non-nil contentTintColor can make
        // the status item render black.
        button.contentTintColor = nil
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
    private func statusItemTitle() -> NSAttributedString {
        let color = NSColor.labelColor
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
        if panel?.isVisible == true {
            closePopover()
            return
        }
        // A menu-bar click always starts on Main.
        showPopover(startingAt: .main)
    }

    /// Opens a fresh popover on `page`. A new panel starts on Main unless the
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
        // fight the SwiftUI slide and double-resize the panel.
        hosting.sizingOptions = []

        let fitted = hosting.sizeThatFits(
            in: CGSize(width: PopoverMetrics.width, height: 0)
        )
        let initialHeight = max(1, fitted.height)

        let frame = panelFrame(for: button, height: initialHeight)
        let panel = PopoverPanel(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.contentViewController = hosting
        panel.setFrame(frame, display: false)

        // Clip the SwiftUI content to continuous 12 pt corners. The panel
        // shadow follows this rounded shape.
        hosting.view.wantsLayer = true
        hosting.view.layer?.backgroundColor = NSColor(Palette.background).cgColor
        hosting.view.layer?.cornerRadius = PopoverPanel.cornerRadius
        hosting.view.layer?.cornerCurve = .continuous
        hosting.view.layer?.masksToBounds = true

        self.panel = panel
        lastContentHeight = initialHeight
        observePanelResignKey(panel)
        installMouseMonitors()

        // Activate the accessory app so the controls and text fields accept input.
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    /// Frame below the status item button: horizontally centered and clamped
    /// inside the screen visible frame, top edge fixed below the menu bar.
    private func panelFrame(for button: NSStatusBarButton, height: CGFloat) -> NSRect {
        let width = PopoverMetrics.width
        let gap: CGFloat = 5
        let margin: CGFloat = 8
        let buttonWindow = button.window
        let buttonFrame = buttonWindow?.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = buttonWindow?.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: width, height: height)

        let anchorTop = min(buttonFrame?.minY ?? visible.maxY, visible.maxY)
        let top = anchorTop - gap
        let centerX = buttonFrame?.midX ?? visible.midX
        let minX = visible.minX + margin
        let maxX = visible.maxX - margin - width
        let clampedX = min(max(centerX - width / 2, minX), max(maxX, minX))
        return NSRect(x: clampedX.rounded(), y: top - height, width: width, height: height)
    }

    /// Closes the panel when focus moves to another real window, such as the
    /// login window or a Sparkle dialog. Sheets, alerts and menus keep it open.
    private func observePanelResignKey(_ panel: PopoverPanel) {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(panelDidResignKey(_:)),
            name: NSWindow.didResignKeyNotification,
            object: panel
        )
    }

    @objc private func panelDidResignKey(_ notification: Notification) {
        guard let resigned = notification.object as? PopoverPanel, resigned === panel else {
            return
        }
        Task { @MainActor [weak self, weak resigned] in
            guard let self, let resigned, self.panel === resigned else { return }
            self.closeIfPanelResignedKey(resigned)
        }
    }

    private func closeIfPanelResignedKey(_ resigned: PopoverPanel) {
        guard resigned.isVisible, !resigned.isKeyWindow else { return }
        if hasPresentedModalOrMenu { return }
        // A menu or the status item window takes key without closing the panel.
        if let keyWindow = NSApp.keyWindow,
           keyWindow !== resigned,
           keyWindow.level == .popUpMenu || keyWindow.level == .statusBar {
            return
        }
        closePopover()
    }

    private func closePopover() {
        removeMouseMonitors()
        guard let current = panel else { return }
        panel = nil
        NotificationCenter.default.removeObserver(
            self,
            name: NSWindow.didResignKeyNotification,
            object: current
        )
        current.orderOut(nil)
        router = PopoverRouter()
        lastContentHeight = 0
    }

    /// Bridges a SwiftUI page height to the panel frame height. The resize runs
    /// in the same layout turn as the page transition and uses the shared
    /// duration. The timing curve is monotonic: it never overshoots the height.
    /// The top edge stays fixed; the bottom edge moves.
    private func contentHeightDidChange(_ height: CGFloat) {
        guard let panel, panel.isVisible else { return }
        let target = max(1, height)
        guard abs(target - lastContentHeight) > 0.5 else { return }
        lastContentHeight = target
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let frame = panel.frame
        let newFrame = NSRect(
            x: frame.minX,
            y: frame.maxY - target,
            width: PopoverMetrics.width,
            height: target
        )

        NSAnimationContext.runAnimationGroup { context in
            context.duration = PopoverMotion.resolvedDuration(reduceMotion: reduceMotion)
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            context.allowsImplicitAnimation = true
            panel.animator().setFrame(newFrame, display: true)
        }
    }

    /// Opens the popover on Settings. An open popover navigates to Settings. A
    /// closed popover is shown directly on Settings.
    private func openSettings() {
        if panel?.isVisible == true {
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
        // The right-click handler closes the panel before showing the menu.
        // Drop any panel still open and open a fresh one on Settings.
        closePopover()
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

/// Borderless panel that hosts the popover content without an arrow.
/// It can become key so text fields and controls accept input.
final class PopoverPanel: NSPanel {
    static let cornerRadius: CGFloat = 12

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
