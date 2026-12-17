// LoginFlow.swift — TRANSIENT login window: a WKWebView that lives only while the
// user signs in, then is torn down (its WebContent process is what ate ~1 GB in
// the M1 PoC). After success the session lives in the shared cookie store, so the
// API client needs no web view at all.
//
// Flow (M1 semantics preserved):
//   1. Load the exact ADP sign-in URL (Akamai Bot Manager runs in real WebKit).
//   2. Sign-in happens on the real ADP page: two screens in ONE document (no
//      navigation between steps). Two modes:
//      • automatic — the stored Keychain pair is typed into screen 1 (username),
//        then the real Next control is clicked; the flow then waits for the
//        password screen and types the password before clicking the real
//        Sign-in control. One attempt per flow. A disabled control is re-tried
//        briefly (it enables once ADP accepts the input). When ADP skips
//        screen 1 ("remember user ID"), the same attempt fills the password only.
//      • manual — the user types; capture-phase listeners only OBSERVE the
//        Sign-in action (never the page's own default handling) and post the
//        password. The account id is not known yet at that point (a first run
//        has none cached), so the pair is completed after a successful login
//        from the resolved `aoid` and offered for saving.
//   3. Success = main-frame navigation to host `mon.adp.com`, path prefix
//      `/static/redbox`. Detection fires at most once per landing.
//   4. Wait ~1.8 s for cookies to be committed, then require `EMEASMSESSION`
//      (WKHTTPCookieStore and/or NSHTTPCookieStorage).
//   5. On success: close the window, destroy the web view, call back.
//
// Auto-attempt fallback: a screen that never rendered (the probe times out after
// ~15 s), a field that could not be filled, a missing or never-enabled button, or no redbox
// landing within 20 s all leave the user with a CLEAN manual page — `manualOnly`
// then forbids any further injection in this window (the form is cleared, never
// re-submitted).
//
// Security: cookie NAMES only in logs, never values, never a password field.
// The captured manual pair lives in memory only until the popover asks for it.

import ADPCore
import AppKit
import WebKit

final class LoginFlowController: NSObject, NSWindowDelegate, WKNavigationDelegate, WKScriptMessageHandler {

    /// Exact ADP sign-in URL, copied verbatim from the M1 PoC (validated flow).
    static let signInURLString = "https://online.emea.adp.com/signin/v1?APPID=MonADP&productId=2e5003de-7304-43fa-b452-8bf3b24c8cb0&returnURL=https://mon.adp.com/static/redbox/&callingAppId=MonADP&TARGET=-SM-https://mon.adp.com/static/redbox/"

    /// How long the cookie store gets to settle after the redbox page loads.
    private static let settleDelay: TimeInterval = 1.8
    /// Cookie checks after landing (the store can still be committing).
    private static let sessionCheckAttempts = 3
    private static let sessionRetryDelay: TimeInterval = 1.2
    /// Delay between filling the username and clicking Next, so the page's own
    /// `input`/`change` handlers settle and the click looks human.
    private static let nextClickDelay: TimeInterval = 0.5
    /// Same idea between filling the password and clicking Sign in.
    private static let signInDelay: TimeInterval = 0.8
    /// Cadence + deadline of the re-click while a control is still disabled.
    private static let enableRetryInterval: TimeInterval = 0.25
    private static let enableTimeout: TimeInterval = 5
    /// Cadence + deadline of each DOM probe (first screen, then password screen).
    /// The page re-renders in place after the identify XHR, so the only way to
    /// know a screen is there is to look at it.
    private static let screenPollInterval: TimeInterval = 0.5
    private static let screenPollTimeout: TimeInterval = 15
    /// Watchdog cadence + deadline of one auto attempt.
    private static let attemptPollInterval: TimeInterval = 1.0
    private static let attemptTimeout: TimeInterval = 20
    /// Message-handler name used by the manual credential capture.
    private static let credentialHandlerName = "adpCredential"

    /// Which screen the running probe poll is waiting for.
    private enum ScreenPoll: Equatable {
        /// The first screen: either step 1 (username field AND a Next control),
        /// or — "remember user ID" — the password screen.
        case firstScreen
        /// Step 2: password field (rendered in place after Next).
        case passwordScreen
    }

    private let strings: Strings
    /// Shared with `AppState` (one item, one instance): `hasStoredCredential`
    /// is a metadata-only query, `load()` is the one that reads the item.
    private let keychain: KeychainStore
    private let autoLoginEnabled: Bool
    private let headlessLogin: Bool
    private let completion: (Bool, StoredCredential?) -> Void

    private var window: NSWindow?
    /// Presentation recorded right after the window is built, so the reveal
    /// restores exactly what AppKit chose for it (the background mode changes
    /// both to stay visible to WebKit).
    private var normalLevel: NSWindow.Level?
    private var normalCollectionBehavior: NSWindow.CollectionBehavior?
    private var webView: WKWebView?
    private let promptLabel = NSTextField(wrappingLabelWithString: "")
    private let errorLabel = NSTextField(labelWithString: "")
    private let cancelButton = NSButton()

    /// Guards the settle check per landing; reset on failure so a retry works.
    private var didScheduleSettle = false
    /// Finish runs at most once (success, cancel, or window close).
    private var didComplete = false
    /// HTTP status of the last main-frame navigation (0 before any response).
    /// A 5xx means ADP served an error page instead of the sign-in form.
    private var mainFrameStatus: Int = 0

    /// True as soon as this window may no longer inject anything.
    private var manualOnly = false
    /// One auto attempt per flow (also true while the keychain read is pending).
    private var autoAttemptConsumed = false
    /// Pair observed on a manual submit. In memory only: never logged, and only
    /// handed to the caller (which asks the user) after a successful login.
    private var capturedCredential: StoredCredential?
    /// Watchdog of the running auto attempt.
    private var attemptTimer: Timer?
    private var attemptStartedAt: Date?
    /// Poll waiting for one of the two screens to render (screen 1 then 2).
    private var screenPollTimer: Timer?
    private var screenPollStartedAt: Date?
    private var screenPoll: ScreenPoll = .firstScreen
    /// One probe evaluation at a time (the poll is async; ticks must not stack).
    private var probeInFlight = false
    /// Pair held between step 1 and step 2 of the attempt. In memory only and
    /// dropped as soon as the attempt ends, whatever the outcome.
    private var pendingCredential: StoredCredential?

    // MARK: - Init

    init(
        strings: Strings,
        keychain: KeychainStore = KeychainStore(),
        autoLoginEnabled: Bool,
        headlessLogin: Bool,
        completion: @escaping (Bool, StoredCredential?) -> Void
    ) {
        self.strings = strings
        self.keychain = keychain
        self.autoLoginEnabled = autoLoginEnabled
        self.headlessLogin = headlessLogin
        self.completion = completion
        super.init()
    }

    // MARK: - Presentation

    func show() {
        guard !didComplete else { return }
        let window = buildWindow()
        self.window = window
        normalLevel = window.level
        normalCollectionBehavior = window.collectionBehavior
        window.center()
        // Headless: the window (and its web view) must be on screen for WebKit
        // to run — a page that is not visible reports `visibilityState ===
        // "hidden"`, so rAF stops and ADP's web components never hydrate their
        // inner inputs. Zero alpha + click-through keeps it invisible and inert
        // without activating the app (zero-input vault: no prompt, no panel).
        // It also sits above normal windows and follows the user across Spaces:
        // a covering window or a Space switch flips the page back to hidden.
        // Every failure path reveals it with a clean manual page.
        if !startsHidden {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        } else {
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.orderFrontRegardless()
        }
        loadSignInPage()
    }

    func bringToFront() {
        revealWindow()
    }

    /// The automatic attempt will run without a visible window.
    private var startsHidden: Bool {
        autoLoginEnabled && headlessLogin
    }

    /// The flow may still inject: auto is on, nothing has been attempted and no
    /// failure has forced manual entry.
    private var canStartAutoAttempt: Bool {
        autoLoginEnabled && !autoAttemptConsumed && !manualOnly && !didComplete
    }

    /// No stored pair, auto disabled, or the attempt already failed: the user is
    /// (or will be) typing, so the capture listener belongs on the page.
    private var isManualFlow: Bool {
        manualOnly || !autoLoginEnabled || !keychain.hasStoredCredential()
    }

    /// The one un-hide path: undoes everything the background mode changed
    /// (opacity, click handling, window level, Spaces behaviour), then brings
    /// the window forward.
    private func revealWindow() {
        guard let window, !didComplete else { return }
        window.alphaValue = 1
        window.ignoresMouseEvents = false
        window.level = normalLevel ?? .normal
        window.collectionBehavior = normalCollectionBehavior ?? .managed
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func buildWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = strings.loginWindowTitle
        window.minSize = NSSize(width: 640, height: 480)
        window.isReleasedWhenClosed = false
        window.delegate = self

        // Default data store: on macOS its cookies are backed by the shared
        // NSHTTPCookieStorage, which is exactly how URLSession sees the session
        // after this web view is gone.
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()

        // Manual-capture channel. Registered at creation and removed in
        // `teardown()` (the controller retains its handlers strongly).
        configuration.userContentController.add(self, name: Self.credentialHandlerName)

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self
        webView.translatesAutoresizingMaskIntoConstraints = false
        self.webView = webView

        promptLabel.stringValue = strings.loginPrompt
        promptLabel.font = .systemFont(ofSize: 12)
        promptLabel.textColor = .secondaryLabelColor
        promptLabel.translatesAutoresizingMaskIntoConstraints = false

        errorLabel.stringValue = ""
        errorLabel.font = .systemFont(ofSize: 12)
        errorLabel.textColor = .systemRed
        errorLabel.lineBreakMode = .byTruncatingTail
        errorLabel.translatesAutoresizingMaskIntoConstraints = false
        errorLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        cancelButton.title = strings.cancel
        cancelButton.bezelStyle = .rounded
        cancelButton.target = self
        cancelButton.action = #selector(cancelTapped)
        cancelButton.keyEquivalent = "\u{1b}" // Esc = cancel
        cancelButton.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(promptLabel)
        content.addSubview(webView)
        content.addSubview(errorLabel)
        content.addSubview(cancelButton)
        window.contentView = content

        NSLayoutConstraint.activate([
            promptLabel.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            promptLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            promptLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),

            webView.topAnchor.constraint(equalTo: promptLabel.bottomAnchor, constant: 10),
            webView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            webView.heightAnchor.constraint(greaterThanOrEqualToConstant: 320),
            webView.bottomAnchor.constraint(equalTo: errorLabel.topAnchor, constant: -8),

            errorLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            errorLabel.trailingAnchor.constraint(equalTo: cancelButton.leadingAnchor, constant: -12),
            errorLabel.centerYAnchor.constraint(equalTo: cancelButton.centerYAnchor),

            cancelButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            cancelButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
        ])

        return window
    }

    private func loadSignInPage() {
        guard let url = URL(string: Self.signInURLString), let webView else { return }
        logLine("[login] opening ADP sign-in page in a transient webview")
        webView.load(URLRequest(url: url))
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // A new navigation invalidates the previous main-frame status.
        mainFrameStatus = 0
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        if isMainFrame, let url = navigationAction.request.url {
            logLine("[login] nav → \(shorten(url))")
            if isRedboxLanding(url) {
                scheduleSettleCheck(stage: "decidePolicyFor")
            }
        }
        decisionHandler(.allow)
    }

    /// Records the HTTP status of the main frame so `didFinish` can spot an
    /// ADP error page instead of the sign-in form. Always navigates.
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if navigationResponse.isForMainFrame,
           let http = navigationResponse.response as? HTTPURLResponse {
            mainFrameStatus = http.statusCode
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // ADP served an error page (e.g. 502) instead of the sign-in form:
        // no form to fill, so skip every auto/settle path and explain it.
        if mainFrameStatus >= 500 {
            errorLabel.stringValue = strings.outageTitle(mainFrameStatus)
            promptLabel.stringValue = strings.loginOutage
            logError("sign-in page HTTP \(mainFrameStatus)")
            revealWindow()
            return
        }
        guard let url = webView.url else { return }
        logLine("[login] finished ← \(shorten(url))")
        if isRedboxLanding(url) {
            scheduleSettleCheck(stage: "didFinish")
            return
        }
        if canStartAutoAttempt {
            startAutoAttempt()
        } else if isManualFlow {
            installCredentialCapture()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        logError("didFail: \(error.localizedDescription)")
    }

    func webView(_ webView: WKWebView,
                 didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        logError("didFailProvisionalNavigation: \(error.localizedDescription)")
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard !didComplete else { return }
        logError("WebContent process terminated — reloading the sign-in page")
        webView.reload()
    }

    // MARK: - Auto attempt (two screens, one document)

    /// ADP renders username and password as two screens of the SAME document, so
    /// the attempt is a DOM state machine — `didFinish` only fires once:
    ///   1. poll for the first screen: step 1 (username + Next) or, when ADP
    ///      skipped it ("remember user ID"), the password screen on its own;
    ///   2. read the vault, fill the username, click Next (step-1 route);
    ///   3. poll for screen 2 (the password field), fill it, click Sign in;
    ///   4. the existing URL watchdog takes over (redbox landing or timeout).
    /// A page may be an intermediate redirect with no form at all, which is why
    /// the first probe is a poll rather than a single check.
    private func startAutoAttempt() {
        guard !didComplete, !manualOnly else { return }
        logLine("[login] auto attempt — window isVisible=\(window?.isVisible == true) occluded=\(window?.occlusionState.contains(.visible) == true) alpha=\(window?.alphaValue ?? 1)")
        logLine("[login] auto attempt — polling for the first sign-in screen")
        startScreenPoll(.firstScreen)
    }

    /// Reads the stored pair off-main, then fills the username (or, when
    /// `passwordOnly`, the password straight away). The pair is put in
    /// `pendingCredential` before any fill so step 2 can reach it.
    private func loadStoredCredentialThenFill(passwordOnly: Bool) {
        autoAttemptConsumed = true
        // Visible mode already shows the window; headless stays hidden and the
        // attempt is entirely silent for the user.
        promptLabel.stringValue = strings.autoAttempt
        if !headlessLogin {
            revealWindow()
        }
        logLine("[login] auto attempt — reading the stored credential")

        // The keychain read touches the file system, so it stays off main: the
        // popover spinner and the menu bar keep responding meanwhile.
        let keychain = self.keychain
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let credential = keychain.load()
            DispatchQueue.main.async {
                guard let self, !self.didComplete else { return }
                guard let credential else {
                    logLine("[login] no credential (missing or unreadable) — manual sign-in")
                    // Silently: nothing was asked of the user, so the window
                    // simply goes back to its normal manual prompt.
                    self.fallbackToManual(showsFailure: false)
                    return
                }
                self.pendingCredential = credential
                if passwordOnly {
                    self.fillPasswordThenSignIn()
                } else {
                    self.fillUsername(with: credential)
                }
            }
        }
    }

    // MARK: Step 1 — username

    private func fillUsername(with credential: StoredCredential) {
        guard let webView, !didComplete, !manualOnly else { return }
        let script = LoginInjection.usernameFillScript(login: credential.login)
        webView.evaluateJavaScript(script) { [weak self] result, error in
            guard let self, !self.didComplete, !self.manualOnly else { return }
            if let error {
                self.logError("username fill failed: \(error.localizedDescription)")
                self.clearFormThenFallBack()
                return
            }
            guard (result as? Bool) == true else {
                logLine("[login] username fill did not read back — manual sign-in")
                self.clearFormThenFallBack()
                return
            }
            logLine("[login] username filled — clicking Next in \(Self.nextClickDelay)s")
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.nextClickDelay) { [weak self] in
                self?.click(LoginInjection.nextClickScript, label: "Next", input: "username") { [weak self] in
                    // No navigation happens here: wait for the password screen.
                    logLine("[login] Next clicked — polling for the password screen (step 2/2)")
                    self?.startScreenPoll(.passwordScreen)
                }
            }
        }
    }

    // MARK: Step 2 — password

    private func fillPasswordThenSignIn() {
        guard let credential = pendingCredential, let webView, !didComplete, !manualOnly else {
            clearFormThenFallBack()
            return
        }
        let script = LoginInjection.passwordFillScript(password: credential.password)
        webView.evaluateJavaScript(script) { [weak self] result, error in
            guard let self, !self.didComplete, !self.manualOnly else { return }
            if let error {
                self.logError("password fill failed: \(error.localizedDescription)")
                self.clearFormThenFallBack()
                return
            }
            guard (result as? Bool) == true else {
                logLine("[login] password fill did not read back — manual sign-in")
                self.clearFormThenFallBack()
                return
            }
            logLine("[login] password filled — signing in in \(Self.signInDelay)s")
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.signInDelay) { [weak self] in
                self?.click(LoginInjection.signInClickScript, label: "Sign in", input: "password") { [weak self] in
                    // `pendingCredential` is dropped on teardown or the manual fallback.
                    logLine("[login] Sign in clicked — watching for the redbox landing")
                    self?.startAttemptWatchdog()
                }
            }
        }
    }

    // MARK: Click (shared by both steps)

    /// Runs one click script. `"disabled"` means ADP has not accepted the input
    /// yet: re-run every `enableRetryInterval` for up to `enableTimeout`, then
    /// fall back. Every re-run re-checks the `didComplete`/`manualOnly` guards, so
    /// teardown and the manual fallback cancel the wait.
    private func click(_ script: String,
                       label: String,
                       input: String,
                       disabledSince: Date? = nil,
                       then onClicked: @escaping () -> Void) {
        guard let webView, !didComplete, !manualOnly else { return }
        webView.evaluateJavaScript(script) { [weak self] result, error in
            guard let self, !self.didComplete, !self.manualOnly else { return }
            if let error {
                self.logError("\(label) click failed: \(error.localizedDescription)")
                self.clearFormThenFallBack()
                return
            }
            switch result as? String {
            case "found":
                onClicked()
            case "disabled":
                let since = disabledSince ?? Date()
                if disabledSince == nil {
                    logLine("[login] \(label) still disabled — waiting for the form to accept the \(input)")
                }
                guard Date().timeIntervalSince(since) < Self.enableTimeout else {
                    logLine("[login] \(label) never enabled — manual sign-in")
                    self.clearFormThenFallBack()
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.enableRetryInterval) { [weak self] in
                    self?.click(script, label: label, input: input, disabledSince: since, then: onClicked)
                }
            default:
                logLine("[login] auto attempt found no \(label) button — manual sign-in")
                self.clearFormThenFallBack()
            }
        }
    }

    // MARK: - Screen probe poll

    /// Polls the current screen every 0.5 s. One timer for both steps (the kind
    /// says what it is waiting for); it always ends in `stopScreenPoll()`.
    private func startScreenPoll(_ kind: ScreenPoll) {
        stopScreenPoll()
        screenPoll = kind
        screenPollStartedAt = Date()
        let timer = Timer(timeInterval: Self.screenPollInterval, repeats: true) { [weak self] _ in
            self?.pollScreen()
        }
        // `.common` so the probe keeps running while a menu or a drag tracks.
        RunLoop.main.add(timer, forMode: .common)
        screenPollTimer = timer
        // First look right away: the screen may already be rendered.
        pollScreen()
    }

    private func stopScreenPoll() {
        screenPollTimer?.invalidate()
        screenPollTimer = nil
        screenPollStartedAt = nil
        probeInFlight = false
    }

    private func pollScreen() {
        guard !didComplete, !manualOnly, let webView, let startedAt = screenPollStartedAt else {
            stopScreenPoll()
            return
        }
        let kind = screenPoll
        let elapsed = Date().timeIntervalSince(startedAt)
        if elapsed >= Self.screenPollTimeout {
            stopScreenPoll()
            let seconds = Int(Self.screenPollTimeout)
            switch kind {
            case .firstScreen:
                logScreenDiagnostics(prefix: "[login] sign-in form never rendered in \(seconds)s") { [weak self] in
                    self?.fallbackToManual()
                }
            case .passwordScreen:
                logScreenDiagnostics(prefix: "[login] password screen never rendered in \(seconds)s") { [weak self] in
                    self?.clearFormThenFallBack()
                }
            }
            return
        }
        // The evaluation is async: never stack probes on a slow page.
        guard !probeInFlight else { return }
        probeInFlight = true
        webView.evaluateJavaScript(LoginInjection.screenProbeScript) { [weak self] result, error in
            guard let self else { return }
            guard !self.didComplete, !self.manualOnly else {
                self.stopScreenPoll()
                return
            }
            // A probe from a poll that has since stopped or changed kind is stale.
            guard self.screenPollStartedAt != nil, self.screenPoll == kind else { return }
            self.probeInFlight = false
            if let error {
                // Transient (page still booting): keep polling until the deadline.
                self.logError("screen probe failed: \(error.localizedDescription)")
                return
            }
            switch (kind, result as? String) {
            case (.firstScreen, "user"):
                self.stopScreenPoll()
                // One attempt per flow, even if a stale document answers.
                guard self.canStartAutoAttempt else { return }
                self.loadStoredCredentialThenFill(passwordOnly: false)
            case (.firstScreen, "password"):
                self.stopScreenPoll()
                guard self.canStartAutoAttempt else { return }
                logLine("[login] remember-me flow — password screen without username")
                self.loadStoredCredentialThenFill(passwordOnly: true)
            case (.passwordScreen, "password"):
                self.stopScreenPoll()
                self.fillPasswordThenSignIn()
            default:
                return
            }
        }
    }

    /// One diagnostic line when a screen poll gives up: what the page reports
    /// about its own visibility and hydration. Booleans and a visibility string
    /// only — never a field value. `then` always runs (the fallback is never
    /// blocked by a failing or empty evaluation).
    private func logScreenDiagnostics(prefix: String, then: @escaping () -> Void) {
        guard let webView, !didComplete else {
            then()
            return
        }
        webView.evaluateJavaScript(LoginInjection.screenDiagnosticsScript) { [weak self] result, error in
            guard let self else {
                then()
                return
            }
            guard !self.didComplete else { return }
            if let error {
                self.logError("screen diagnostics failed: \(error.localizedDescription)")
                then()
                return
            }
            guard let text = result as? String,
                  let data = text.data(using: .utf8),
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            else {
                self.logError("screen diagnostics returned no JSON")
                then()
                return
            }
            let visibility = object["vis"] as? String ?? "unknown"
            logLine("\(prefix) — visibility=\(visibility) userHost=\(Self.flag(object["userHost"])) userInput=\(Self.flag(object["userInput"])) next=\(Self.flag(object["next"])) passHost=\(Self.flag(object["passHost"])) passInput=\(Self.flag(object["passInput"])) — manual sign-in")
            then()
        }
    }

    /// JSON booleans arrive as `Bool` or `NSNumber`; anything else is "0".
    private static func flag(_ value: Any?) -> String {
        if let bool = value as? Bool { return bool ? "1" : "0" }
        if let number = value as? NSNumber { return number.boolValue ? "1" : "0" }
        return "0"
    }

    /// Empties the half-filled form before handing the page to the user: a form
    /// pre-filled with their saved login would look like a wrong password.
    private func clearFormThenFallBack() {
        // No further injection from here, and no watchdog or probe poll can
        // re-enter while the clear script is in flight.
        stopAttemptWatchdog()
        stopScreenPoll()
        pendingCredential = nil
        manualOnly = true
        guard let webView, !didComplete else {
            fallbackToManual()
            return
        }
        webView.evaluateJavaScript(LoginInjection.clearScript) { [weak self] _, _ in
            self?.fallbackToManual()
        }
    }

    /// Single exit from every failed automatic path: no more injection, clean
    /// manual page, visible window. `showsFailure` is false when the attempt
    /// never had a user-visible failure (e.g. no stored credential readable).
    private func fallbackToManual(showsFailure: Bool = true) {
        guard !didComplete else { return }
        stopAttemptWatchdog()
        stopScreenPoll()
        pendingCredential = nil
        manualOnly = true
        promptLabel.stringValue = showsFailure ? strings.autoFailed : strings.loginPrompt
        errorLabel.stringValue = ""
        revealWindow()
        installCredentialCapture()
        logLine("[login] manual fallback — no further injection for this window")
    }

    // MARK: - Attempt watchdog

    private func startAttemptWatchdog() {
        stopAttemptWatchdog()
        attemptStartedAt = Date()
        let timer = Timer(timeInterval: Self.attemptPollInterval, repeats: true) { [weak self] _ in
            self?.pollAttempt()
        }
        // `.common` so the check keeps running while a menu or a drag tracks.
        RunLoop.main.add(timer, forMode: .common)
        attemptTimer = timer
    }

    private func stopAttemptWatchdog() {
        attemptTimer?.invalidate()
        attemptTimer = nil
        attemptStartedAt = nil
    }

    private func pollAttempt() {
        guard !didComplete, !manualOnly, let startedAt = attemptStartedAt else {
            stopAttemptWatchdog()
            return
        }
        let elapsed = Date().timeIntervalSince(startedAt)
        switch LoginInjection.classifyAttempt(
            currentURL: webView?.url?.absoluteString,
            elapsed: elapsed,
            timeout: Self.attemptTimeout
        ) {
        case .inProgress:
            return
        case .succeeded:
            // The redbox landing path is the existing one (cookie settle check);
            // its `didScheduleSettle` guard makes this call idempotent.
            stopAttemptWatchdog()
            logLine("[login] watchdog: redbox landing detected")
            scheduleSettleCheck(stage: "watchdog")
        case .failed:
            logLine("[login] watchdog: still on the sign-in page after \(Int(elapsed))s — manual sign-in")
            // Clear the filled form first: the user must not be left with their
            // own saved login pre-filled in a page that refused it.
            clearFormThenFallBack()
        }
    }

    // MARK: - Manual credential capture

    /// Observation only: capture-phase click + Enter listeners post the typed
    /// password on Sign in; it is kept in memory here with an empty login. They
    /// never cancel the page's own default action, so its submit path (and the
    /// Bot Manager sensors) are untouched.
    private func installCredentialCapture() {
        guard let webView, !didComplete else { return }
        webView.evaluateJavaScript(LoginInjection.captureScript) { [weak self] _, error in
            guard let self, !self.didComplete else { return }
            if let error {
                self.logError("credential capture not installed: \(error.localizedDescription)")
            } else {
                logLine("[login] manual credential capture installed")
            }
        }
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard !didComplete, message.name == Self.credentialHandlerName else { return }
        guard message.frameInfo.isMainFrame else { return }
        guard let text = message.body as? String,
              let data = text.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let password = object["password"] as? String,
              !password.isEmpty
        else { return }

        // Kept in memory only. The login is resolved by the caller after a
        // successful login (the account id may not be cached on a first run).
        capturedCredential = StoredCredential(login: "", password: password)
        logLine("[login] manual credential captured (in memory only)")
    }

    // MARK: - Login detection

    /// Success = host `mon.adp.com` and path starting with `/static/redbox`.
    private func isRedboxLanding(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "mon.adp.com" && url.path.hasPrefix("/static/redbox")
    }

    private func scheduleSettleCheck(stage: String) {
        guard !didComplete, !didScheduleSettle else { return }
        didScheduleSettle = true
        logLine("[login] redbox landing detected (\(stage)) — letting cookies settle")
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleDelay) { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                await self.afterLanding()
            }
        }
    }

    /// Cookies must be committed before the web view dies: check, retry briefly,
    /// then succeed or report the inline error (the BMP-blocked case is a human
    /// decision — we stop and report, no alternative flow).
    @MainActor
    private func afterLanding(attempt: Int = 1) async {
        guard !didComplete else { return }

        let store = webView?.configuration.websiteDataStore.httpCookieStore
        let webViewCookies = await Self.adpCookies(in: store)
        let webViewNames = Self.adpNames(from: webViewCookies)
        // Off the main thread: `HTTPCookieStorage` syncs on a default-QoS queue,
        // so touching it from main is a priority inversion (Thread Performance Checker).
        let sharedNames = await Task.detached { Self.adpNames(from: HTTPCookieStorage.shared.cookies ?? []) }.value

        logLine("[login] cookie names (WKWebView store, .adp.com): \(namesList(webViewNames))")
        logLine("[login] cookie names (NSHTTPCookieStorage, .adp.com): \(namesList(sharedNames))")
        let hasSession = webViewNames.contains(AdpClient.sessionCookieName)
            || sharedNames.contains(AdpClient.sessionCookieName)
        logLine("[login] \(AdpClient.sessionCookieName) present — WKWebView: \(yesNo(webViewNames.contains(AdpClient.sessionCookieName))), shared: \(yesNo(sharedNames.contains(AdpClient.sessionCookieName)))")

        if hasSession {
            // WKWebView's cookie mirroring into NSHTTPCookieStorage is not
            // reliable on every macOS version, so URLSession would otherwise see
            // an anonymous session. Copy the cookies explicitly while the web
            // view (and its WebContent process) is still alive, then tear down.
            await handOffCookiesToSharedStore(webViewCookies)
            finish(success: true)
            return
        }

        if attempt < Self.sessionCheckAttempts {
            logLine("[login] no session cookie yet (attempt \(attempt)/\(Self.sessionCheckAttempts)) — checking again in \(Self.sessionRetryDelay)s")
            try? await Task.sleep(nanoseconds: UInt64(Self.sessionRetryDelay * 1_000_000_000))
            guard !didComplete else { return }
            await afterLanding(attempt: attempt + 1)
            return
        }

        // Let a later landing (user retries / reloads) schedule a new check.
        didScheduleSettle = false
        // The user has to finish by hand from here: the automatic attempt is
        // over (consumed) and no further form is auto-submitted.
        manualOnly = true
        errorLabel.stringValue = strings.loginNoSession
        revealWindow()
        logError("Landed on redbox but no \(AdpClient.sessionCookieName) — BMP may have blocked WKWebView")
    }

    // MARK: - Teardown

    /// Cancels the running flow. Tears down a visible window or a hidden
    /// background window.
    func cancel() {
        finish(success: false)
    }

    @objc
    private func cancelTapped() {
        cancel()
    }

    /// Closes the window and destroys the web view: dropping the last strong
    /// reference is what terminates the WebContent process and reclaims the RAM.
    private func finish(success: Bool) {
        guard !didComplete else { return }
        didComplete = true
        // Only a successful sign-in can be worth saving, and only the manual
        // path captured anything in the first place.
        let credential = success ? capturedCredential : nil
        capturedCredential = nil
        teardown()
        logLine("[login] " + (success ? "login success — webview destroyed" : "login cancelled — webview destroyed"))

        let completion = self.completion
        // Async: let this controller unwind (and be released) before the owner reacts.
        DispatchQueue.main.async {
            completion(success, credential)
        }
    }

    /// Every teardown path goes through `finish()` first (Esc/cancel, window
    /// close, success), so both timers are always invalidated and the message
    /// handler always unregistered here.
    private func teardown() {
        stopAttemptWatchdog()
        stopScreenPoll()
        pendingCredential = nil

        if let webView {
            webView.stopLoading()
            webView.navigationDelegate = nil
            // The user content controller strongly retains its handlers; leaving
            // it registered would keep this controller alive past the flow.
            webView.configuration.userContentController
                .removeScriptMessageHandler(forName: Self.credentialHandlerName)
            webView.removeFromSuperview()
        }
        webView = nil

        if let window {
            window.delegate = nil
            window.contentView = nil
            window.orderOut(nil)
            window.close()
        }
        window = nil
    }

    func windowWillClose(_ notification: Notification) {
        // User closed the login window manually → same as cancel.
        finish(success: false)
    }

    // MARK: - Cookies (names only in logs)

    private static func adpCookies(in store: WKHTTPCookieStore?) async -> [HTTPCookie] {
        guard let store else { return [] }
        return await withCheckedContinuation { continuation in
            store.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
    }

    nonisolated private static func adpNames(from cookies: [HTTPCookie]) -> [String] {
        let names = cookies
            .filter { $0.domain.lowercased().hasSuffix("adp.com") }
            .map(\.name)
        return Set(names).sorted()
    }

    /// Copies every `.adp.com` cookie out of the WKWebView store into the shared
    /// `HTTPCookieStorage` so `URLSession` sees the same session. Values move
    /// only between OS cookie stores — never logged, never written to disk by us.
    /// Cookie NAMES only in the log lines below.
    private func handOffCookiesToSharedStore(_ cookies: [HTTPCookie]) async {
        let adpCookies = cookies.filter { $0.domain.lowercased().hasSuffix("adp.com") }
        let names = Set(adpCookies.map(\.name)).sorted()
        logLine("[login] handing off \(adpCookies.count) .adp.com cookie(s) to the shared store: \(namesList(names))")

        let copies = adpCookies.compactMap { cookie -> HTTPCookie? in
            // Rebuild the cookie so `.domain` (leading-dot form) and the
            // expiration survive the store-to-store copy.
            let copy = HTTPCookie(properties: [
                .name: cookie.name,
                .value: cookie.value,
                .domain: cookie.domain,
                .path: cookie.path,
                .secure: cookie.isSecure ? "TRUE" : "FALSE",
                .expires: cookie.expiresDate ?? Date.distantFuture,
                .version: cookie.version,
            ])
            if copy == nil { logError("could not rebuild cookie \(cookie.name) — skipped") }
            return copy
        }
        // Off the main thread, for the reason given in `afterLanding`.
        let sharedNames = await Task.detached {
            copies.forEach(HTTPCookieStorage.shared.setCookie)
            return Self.adpNames(from: HTTPCookieStorage.shared.cookies ?? [])
        }.value
        let hasSession = sharedNames.contains(AdpClient.sessionCookieName)
        let hasXsrf = sharedNames.contains(AdpClient.xsrfCookieName)
        logLine("[login] shared store after hand-off — \(AdpClient.sessionCookieName): \(yesNo(hasSession)), \(AdpClient.xsrfCookieName): \(yesNo(hasXsrf))")

        if !hasSession {
            logError("hand-off left \(AdpClient.sessionCookieName) ABSENT from the shared cookie store — URLSession will look unauthenticated (the refresh will surface the error)")
        }
    }

    // MARK: - Logging

    private func namesList(_ names: [String]) -> String {
        names.isEmpty ? "(none)" : names.joined(separator: ", ")
    }

    private func yesNo(_ value: Bool) -> String {
        value ? "yes" : "NO"
    }

    private func shorten(_ url: URL) -> String {
        let absolute = url.absoluteString
        return absolute.count > 120 ? String(absolute.prefix(120)) + "…" : absolute
    }

    private func logError(_ message: String) {
        FileHandle.standardError.write(Data("[login][error] \(message)\n".utf8))
    }
}
