// LoginFlow.swift — TRANSIENT login window: a WKWebView that lives only while the
// user signs in, then is torn down (its WebContent process is what ate ~1 GB in
// the M1 PoC). After success the session lives in the shared cookie store, so the
// API client needs no web view at all.
//
// Flow (M1 semantics preserved):
//   1. Load the exact ADP sign-in URL (Akamai Bot Manager runs in real WebKit).
//   2. The user types credentials in the real ADP page — we never see them.
//   3. Success = main-frame navigation to host `mon.adp.com`, path prefix
//      `/static/redbox`. Detection fires at most once per landing.
//   4. Wait ~1.8 s for cookies to be committed, then require `EMEASMSESSION`
//      (WKHTTPCookieStore and/or NSHTTPCookieStorage).
//   5. On success: close the window, destroy the web view, call back.
//
// Security: cookie NAMES only in logs, never values, never a password field.

import ADPCore
import AppKit
import WebKit

final class LoginFlowController: NSObject, NSWindowDelegate, WKNavigationDelegate {

    /// Exact ADP sign-in URL, copied verbatim from the M1 PoC (validated flow).
    static let signInURLString = "https://online.emea.adp.com/signin/v1?APPID=MonADP&productId=2e5003de-7304-43fa-b452-8bf3b24c8cb0&returnURL=https://mon.adp.com/static/redbox/&callingAppId=MonADP&organizationId=4faa15c7-85d2-4556-9f88-871ef8ef2c1a&TARGET=-SM-https://mon.adp.com/static/redbox/"

    /// How long the cookie store gets to settle after the redbox page loads.
    private static let settleDelay: TimeInterval = 1.8
    /// Cookie checks after landing (the store can still be committing).
    private static let sessionCheckAttempts = 3
    private static let sessionRetryDelay: TimeInterval = 1.2
    private static let sessionRetryDelayNanoseconds: UInt64 = 1_200_000_000

    private let strings: Strings
    private let completion: (Bool) -> Void

    private var window: NSWindow?
    private var webView: WKWebView?
    private let promptLabel = NSTextField(wrappingLabelWithString: "")
    private let errorLabel = NSTextField(labelWithString: "")
    private let cancelButton = NSButton()

    /// Guards the settle check per landing; reset on failure so a retry works.
    private var didScheduleSettle = false
    /// Finish runs at most once (success, cancel, or window close).
    private var didComplete = false

    // MARK: - Init

    init(strings: Strings, completion: @escaping (Bool) -> Void) {
        self.strings = strings
        self.completion = completion
        super.init()
    }

    // MARK: - Presentation

    func show() {
        guard !didComplete else { return }
        let window = buildWindow()
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.center()
        window.makeKeyAndOrderFront(nil)
        loadSignInPage()
    }

    func bringToFront() {
        guard let window else { return }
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
        log("opening ADP sign-in page in a transient webview")
        webView.load(URLRequest(url: url))
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        if isMainFrame, let url = navigationAction.request.url {
            log("nav → \(shorten(url))")
            if isRedboxLanding(url) {
                scheduleSettleCheck(stage: "decidePolicyFor")
            }
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let url = webView.url else { return }
        log("finished ← \(shorten(url))")
        if isRedboxLanding(url) {
            scheduleSettleCheck(stage: "didFinish")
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

    // MARK: - Login detection

    /// Success = host `mon.adp.com` and path starting with `/static/redbox`.
    private func isRedboxLanding(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "mon.adp.com" && url.path.hasPrefix("/static/redbox")
    }

    private func scheduleSettleCheck(stage: String) {
        guard !didComplete, !didScheduleSettle else { return }
        didScheduleSettle = true
        log("redbox landing detected (\(stage)) — letting cookies settle")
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
        let sharedNames = Self.sharedStorageCookieNames()

        log("cookie names (WKWebView store, .adp.com): \(namesList(webViewNames))")
        log("cookie names (NSHTTPCookieStorage, .adp.com): \(namesList(sharedNames))")
        let hasSession = webViewNames.contains(AdpClient.sessionCookieName)
            || sharedNames.contains(AdpClient.sessionCookieName)
        log("\(AdpClient.sessionCookieName) present — WKWebView: \(yesNo(webViewNames.contains(AdpClient.sessionCookieName))), shared: \(yesNo(sharedNames.contains(AdpClient.sessionCookieName)))")

        if hasSession {
            // WKWebView's cookie mirroring into NSHTTPCookieStorage is not
            // reliable on every macOS version, so URLSession would otherwise see
            // an anonymous session. Copy the cookies explicitly while the web
            // view (and its WebContent process) is still alive, then tear down.
            handOffCookiesToSharedStore(webViewCookies)
            finish(success: true)
            return
        }

        if attempt < Self.sessionCheckAttempts {
            log("no session cookie yet (attempt \(attempt)/\(Self.sessionCheckAttempts)) — checking again in \(Self.sessionRetryDelay)s")
            try? await Task.sleep(nanoseconds: Self.sessionRetryDelayNanoseconds)
            guard !didComplete else { return }
            await afterLanding(attempt: attempt + 1)
            return
        }

        // Let a later landing (user retries / reloads) schedule a new check.
        didScheduleSettle = false
        errorLabel.stringValue = strings.loginNoSession
        window?.makeKeyAndOrderFront(nil)
        logError("Landed on redbox but no \(AdpClient.sessionCookieName) — BMP may have blocked WKWebView")
    }

    // MARK: - Teardown

    @objc
    private func cancelTapped() {
        finish(success: false)
    }

    /// Closes the window and destroys the web view: dropping the last strong
    /// reference is what terminates the WebContent process and reclaims the RAM.
    private func finish(success: Bool) {
        guard !didComplete else { return }
        didComplete = true
        teardown()
        log(success ? "login success — webview destroyed" : "login cancelled — webview destroyed")

        let completion = self.completion
        // Async: let this controller unwind (and be released) before the owner reacts.
        DispatchQueue.main.async {
            completion(success)
        }
    }

    private func teardown() {
        if let webView {
            webView.stopLoading()
            webView.navigationDelegate = nil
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

    private static func sharedStorageCookieNames() -> [String] {
        adpNames(from: HTTPCookieStorage.shared.cookies ?? [])
    }

    private static func adpNames(from cookies: [HTTPCookie]) -> [String] {
        let names = cookies
            .filter { $0.domain.lowercased().hasSuffix("adp.com") }
            .map(\.name)
        return Set(names).sorted()
    }

    /// Copies every `.adp.com` cookie out of the WKWebView store into the shared
    /// `HTTPCookieStorage` so `URLSession` sees the same session. Values move
    /// only between OS cookie stores — never logged, never written to disk by us.
    /// Cookie NAMES only in the log lines below.
    ///
    /// - Returns: whether `EMEASMSESSION` / `XSRF-TOKEN` are present in the shared
    ///   store after the hand-off (presence only, no values).
    @discardableResult
    private func handOffCookiesToSharedStore(_ cookies: [HTTPCookie]) -> (session: Bool, xsrf: Bool) {
        let adpCookies = cookies.filter { $0.domain.lowercased().hasSuffix("adp.com") }
        let names = Set(adpCookies.map(\.name)).sorted()
        log("handing off \(adpCookies.count) .adp.com cookie(s) to the shared store: \(namesList(names))")

        let storage = HTTPCookieStorage.shared
        for cookie in adpCookies {
            // Rebuild the cookie so `.domain` (leading-dot form) and the
            // expiration survive the store-to-store copy.
            let properties: [HTTPCookiePropertyKey: Any] = [
                .name: cookie.name,
                .value: cookie.value,
                .domain: cookie.domain,
                .path: cookie.path,
                .secure: cookie.isSecure ? "TRUE" : "FALSE",
                .expires: cookie.expiresDate ?? Date.distantFuture,
                .version: cookie.version,
            ]
            guard let copy = HTTPCookie(properties: properties) else {
                logError("could not rebuild cookie \(cookie.name) — skipped")
                continue
            }
            storage.setCookie(copy)
        }

        let sharedNames = Self.sharedStorageCookieNames()
        let hasSession = sharedNames.contains(AdpClient.sessionCookieName)
        let hasXsrf = sharedNames.contains(AdpClient.xsrfCookieName)
        log("shared store after hand-off — \(AdpClient.sessionCookieName): \(yesNo(hasSession)), \(AdpClient.xsrfCookieName): \(yesNo(hasXsrf))")

        if !hasSession {
            logError("hand-off left \(AdpClient.sessionCookieName) ABSENT from the shared cookie store — URLSession will look unauthenticated (the refresh will surface the error)")
        }
        return (session: hasSession, xsrf: hasXsrf)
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

    private func log(_ message: String) {
        print("[login] \(message)")
        fflush(stdout)
    }

    private func logError(_ message: String) {
        FileHandle.standardError.write(Data("[login][error] \(message)\n".utf8))
    }
}
