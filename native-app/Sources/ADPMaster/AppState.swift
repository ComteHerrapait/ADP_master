// AppState.swift — single source of truth for the menu-bar app.
//
// Owns the API client, the last known status, the computed day and the user
// settings. Everything is main-actor isolated: views observe `@Published`
// properties, and all network work is awaited from main (URLSession does the
// work off-main).
//
// Refresh policy (HANDOFF.md §4 + M3 spec, tuned in P1):
//   • every 30 s while the last known day is open (session valid), 60 s otherwise
//     — the loop re-reads that state after each cycle,
//   • when the popover opens, after a login, after a successful punch,
//   • after a wake from sleep,
//   • never automatically on a failed tick: a login window is only presented at
//     launch (once), or after an explicit user action (Punch / Refresh / Log in).

import ADPCore
import AppKit
import Combine
import Foundation
import UserNotifications

@MainActor
final class AppState: ObservableObject {

    // MARK: - Tuning

    /// Menu-bar label and remaining-time refresh cadence. The loop re-reads the
    /// day after every cycle, so a clocked-in day ticks twice as fast:
    /// 30 s while clocked in, 60 s otherwise (see `startRefreshLoop`).
    private static let openRefreshInterval: UInt64 = 30 * 1_000_000_000
    private static let idleRefreshInterval: UInt64 = 60 * 1_000_000_000
    /// How long a punch feedback line stays visible.
    private static let feedbackLifetime: UInt64 = 8 * 1_000_000_000

    // MARK: - Dependencies

    let client: AdpClient

    // MARK: - Published state

    @Published var status: StatusResult?
    @Published var day: DayResult?
    @Published var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            SettingsStore.save(settings)
            // Notification action titles must follow a language switch too.
            if settings.lang != oldValue.lang {
                AppDelegate.registerCategories(strings: Strings(lang: settings.lang))
            }
            // Settings take effect immediately in the popover.
            recomputeDay()
            // The widget mirrors `day`, so a target/lunch change must reach it
            // without waiting for the next refresh tick.
            publishWidgetSnapshot()
        }
    }
    @Published var isLoggingIn = false
    @Published var isPunching = false
    @Published var isRefreshing = false
    @Published var punchFeedback: String?
    @Published var punchFeedbackIsError = false
    @Published var lastError: String?
    /// When the last status probe completed (success or failure). nil until the
    /// very first probe answers, so the popover shows nothing before that.
    @Published private(set) var lastSyncAt: Date?
    /// "Débit crédit" balance as reported by ADP (`timeOffBalances`). Seeded from
    /// disk so the popover has something to show before the first fetch; nil
    /// until the first successful load. Kept stale on a transient failure.
    @Published var debitCreditText: String?

    // MARK: - Debug mode state (compiled out of release builds)

    #if DEBUG_MODE
    /// Offline punch store: the only source of punches in debug mode. Kept
    /// sorted ascending by ISO time; in/out is decided by index parity, exactly
    /// like `DayCore.computeDay` pairs the entries.
    @Published var debugEntries: [ClockEntry] = []
    /// Frozen clock override. nil = real time. Never advances on its own, so the
    /// UI can be inspected at any moment of the day without waiting.
    @Published var simulatedNow: Date?
    #endif

    // MARK: - Private state

    private var loginFlow: LoginFlowController?
    private var punchConfirm: PunchConfirmController?
    private var refreshLoop: Task<Void, Never>?
    private var feedbackClear: Task<Void, Never>?
    private var launchObserver: AnyCancellable?
    private var wakeObserver: AnyCancellable?
    private var didStart = false
    /// In-flight balance fetch: `apply` is synchronous and runs on every tick, so
    /// the fetch is detached and never stacked (a second tick skips it).
    private var debitCreditTask: Task<Void, Never>?

    // MARK: - Init

    init(client: AdpClient = AdpClient(), settings: AppSettings? = nil) {
        self.client = client
        self.settings = (settings ?? SettingsStore.load()).normalized

        // Seed the balance from the last successful fetch (the popover may open
        // before the first `timeOffBalances` answer).
        let storedBalance = UserDefaults.standard.string(forKey: AppState.debitCreditKey)
        self.debitCreditText = (storedBalance?.isEmpty == false) ? storedBalance : nil

        // Bootstrap once the app has finished launching (the menu bar item and
        // the delegate are in place by then). `start()` is idempotent, so the
        // view-level fallback below is harmless.
        launchObserver = NotificationCenter.default
            .publisher(for: NSApplication.didFinishLaunchingNotification)
            .sink { [weak self] _ in
                Task { @MainActor in
                    self?.start()
                }
            }

        // The 60 s tick is suspended while the Mac sleeps, so a wake can leave
        // the popover/menu bar minutes stale. Refresh as soon as the system is
        // back (the loop itself keeps running and re-arms on its own).
        wakeObserver = NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didWakeNotification)
            .sink { [weak self] _ in
                Task { @MainActor in
                    await self?.refreshStatus()
                }
            }
    }

    // MARK: - Derived values

    /// Menu-bar glyph state, driven by how far `worked` is from `target`.
    enum MenuBarStatus {
        /// More than 15 min left to work.
        case grinding
        /// Within ±15 min of the target.
        case okay
        /// At least 15 min past the target.
        case overtime
        /// Unknown or invalid session: nothing meaningful to show.
        case none
    }

    /// Glyph selector for `MenuBarLabelView`; `.none` when the session is
    /// invalid or the day has not been computed yet.
    var menuBarStatus: MenuBarStatus {
        guard status?.valid == true, let day else { return .none }
        let delta = day.target - day.worked
        if delta > 15 { return .grinding }
        if delta <= -15 { return .overtime }
        return .okay
    }

    var strings: Strings {
        Strings(lang: settings.lang)
    }

    var isSessionValid: Bool {
        #if DEBUG_MODE
        // Debug mode fakes a valid session: no ADP probe, no login window.
        return true
        #else
        return status?.valid == true
        #endif
    }

    /// The single "now" used by the app logic. Release: the real clock. Debug:
    /// the frozen simulated clock when one is set (see `DebugSidebarView`).
    func currentDate() -> Date {
        #if DEBUG_MODE
        return simulatedNow ?? Date()
        #else
        return Date()
        #endif
    }

    /// Mirrors the extension badge: "!" invalid, "3h12"/"45m" remaining, "OK" done.
    /// "…" until the very first probe answers (unknown is not "invalid").
    var menuBarLabel: String {
        guard let status else { return "…" }
        guard status.valid, let day else { return "!" }
        guard day.remaining > 0 else { return "OK" }
        let hours = day.remaining / 60
        let minutes = day.remaining % 60
        return hours > 0 ? "\(hours)h\(Self.twoDigits(minutes))" : "\(minutes)m"
    }

    var menuBarTooltip: String {
        let strings = self.strings
        guard isSessionValid, let day else {
            return "\(strings.appName) — \(strings.sessionExpired)"
        }
        return "\(strings.appName) — \(strings.remaining) : \(DayCore.formatDuration(day.remaining))"
    }

    private static func twoDigits(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }

    // MARK: - Lifecycle

    /// Probe the session, present the login window if needed, then start ticking.
    func start() {
        guard !didStart else { return }
        didStart = true
        // The AppDelegate dispatches notification actions (Punch / Open) and
        // needs a way back to the state.
        (NSApp.delegate as? AppDelegate)?.appState = self
        // A widget deep link that launched the app arrived before this state
        // existed; deliver it now that the punching path is wired.
        (NSApp.delegate as? AppDelegate)?.flushPendingURLs()
        #if DEBUG_MODE
        // Offline: no probe, no login window, no refresh loop. The day is
        // computed from the fake entries and the simulated clock only.
        recomputeDay()
        #else
        Task { @MainActor in
            await refreshStatus()
            if !isSessionValid {
                presentLogin()
            }
            startRefreshLoop()
        }
        #endif
    }

    /// Ticks forever, re-reading the cadence every cycle: a clocked-in day needs
    /// fresh remaining/suggestion values twice as often as an idle one.
    private func startRefreshLoop() {
        #if DEBUG_MODE
        // No ticking in debug mode: the simulated clock is frozen on purpose.
        return
        #else
        refreshLoop?.cancel()
        refreshLoop = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let interval = (self.isSessionValid && self.day?.open == true)
                    ? AppState.openRefreshInterval
                    : AppState.idleRefreshInterval
                try? await Task.sleep(nanoseconds: interval)
                guard !Task.isCancelled else { return }
                await self.refreshStatus()
            }
        }
        #endif
    }

    // MARK: - Status

    /// Silent refresh: updates state, never opens a window.
    func refreshStatus() async {
        #if DEBUG_MODE
        // Debug mode never talks to ADP: the fake session needs no refresh.
        return
        #else
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let result = await client.status()
        apply(result)
        log("[app] refresh → valid: \(result.valid) · HTTP \(result.httpStatus) · entries: \(result.entries.count)")
        #endif
    }

    /// User-initiated refresh: if the session turns out to be dead, offer login.
    func refreshNow() async {
        #if DEBUG_MODE
        return
        #else
        await refreshStatus()
        if !isSessionValid {
            lastError = strings.sessionExpired
            presentLogin()
        }
        #endif
    }

    private func apply(_ result: StatusResult) {
        #if DEBUG_MODE
        // A network result must never overwrite the fake session or the fake
        // punches. Nothing in debug mode calls this, but the guard keeps it true.
        _ = result
        return
        #else
        status = result
        lastSyncAt = Date()
        if result.valid {
            lastError = nil
            recomputeDay(entries: result.entries)
            if let day {
                evaluateNotifications(day: day)
            }
            refreshDebitCredit()
        } else {
            day = nil
        }
        // Single publication point: `apply` is where status/day are set, so the
        // widget is refreshed exactly when the displayed numbers change.
        publishWidgetSnapshot()
        #endif
    }

    // MARK: - Debit / credit balance

    /// UserDefaults key holding the last successfully loaded balance.
    private static let debitCreditKey = "debitCredit.v1"

    /// Fetches the time-off balance after a successful refresh. `apply` is
    /// synchronous, so this spawns a task; a fetch already in flight makes the
    /// call a no-op (the loop ticks every 30–60 s, stacking would be pointless).
    ///
    /// A failed fetch keeps the previous value: a transient API error must not
    /// blank the popover.
    private func refreshDebitCredit() {
        guard debitCreditTask == nil else { return }
        debitCreditTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.debitCreditTask = nil }

            let result = await self.client.timeOffBalances()
            self.log("[app] debit-credit → ok: \(result.ok)")
            guard result.ok else { return }

            self.debitCreditText = result.debitCredit
            let defaults = UserDefaults.standard
            if let text = result.debitCredit {
                defaults.set(text, forKey: AppState.debitCreditKey)
            } else {
                defaults.removeObject(forKey: AppState.debitCreditKey)
            }
        }
    }

    private func recomputeDay(entries: [ClockEntry]? = nil) {
        #if DEBUG_MODE
        // Offline: always the fake store + simulated clock. `entries` is only
        // passed by the network path, which does not run in debug mode.
        _ = entries
        day = DayCore.computeDay(entries: debugEntries, now: currentDate(), settings: settings.daySettings)
        #else
        guard let entries = entries ?? status?.entries, isSessionValid else {
            day = nil
            return
        }
        day = DayCore.computeDay(entries: entries, now: currentDate(), settings: settings.daySettings)
        #endif
    }

    // MARK: - Punch

    /// Entry point for the widget's **Pointer** button (`adpmaster://punch`).
    ///
    /// The widget never punches: this is a deep link, and it opens the exact same
    /// confirmation window as the popover button, so the rule "never write to ADP
    /// without an explicit click in the app" still holds.
    ///
    /// A cold-start URL event can arrive before the very first probe, where
    /// `status == nil` means "not yet known" rather than "session expired": probe
    /// (or wait for the launch probe) first, then decide, so the user is not sent
    /// to the login window by mistake.
    func handleExternalPunchRequest() async {
        await awaitFirstStatus()
        if status == nil {
            await refreshStatus()
        }
        if isSessionValid {
            startPunchFlow()
        } else {
            presentLogin()
        }
    }

    /// Waits for an in-flight launch probe instead of treating `status == nil`
    /// as invalid. Bounded (~6 s) so a hung refresh still falls through to
    /// `refreshStatus()`, which is a no-op while one is running.
    private func awaitFirstStatus() async {
        for _ in 0..<20 {
            guard status == nil, isRefreshing else { return }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
    }

    /// Popover **Pointer** button: capture the predicted direction and open the
    /// confirmation window instead of punching straight away. The punch itself
    /// runs from `punch(at:)` once the user confirms.
    func startPunchFlow() {
        guard !isPunching else { return }

        guard isSessionValid else {
            lastError = strings.sessionExpired
            presentLogin()
            return
        }

        // A window is already up (double click) — just raise it, no second punch.
        if let punchConfirm {
            punchConfirm.bringToFront()
            return
        }

        // The day is normally already computed; if a tick is between two states,
        // recompute so the Entrée/Sortie label matches parity.
        if day == nil {
            recomputeDay()
        }
        guard let day else { return }

        let nextAction = day.nextAction
        let now = currentDate()
        let initialTime = DayCore.formatTime(
            DayCore.minutesSinceMidnight(now, calendar: .current, timeZone: .current)
        )

        let controller = PunchConfirmController(
            direction: nextAction,
            initialTime: initialTime,
            lastPunchISO: day.entries.last?.iso,
            strings: strings
        ) { [weak self] decision in
            Task { @MainActor in
                self?.handlePunchDecision(decision, nextAction: nextAction)
            }
        }
        punchConfirm = controller
        controller.show()
    }

    private func handlePunchDecision(_ decision: PunchDecision?, nextAction: String) {
        punchConfirm = nil
        // nil = manual window close → same as cancel, nothing is punched.
        guard case .confirm(let date) = decision else { return }
        Task { @MainActor in
            await punch(at: date, nextAction: nextAction)
        }
    }

    /// Notification **Pointer** action: punch now, no confirmation window — the
    /// notification click is already an explicit user action.
    func punch() async {
        await punch(at: currentDate())
    }

    /// One punch at `date`, never automatic.
    ///
    /// `nextAction` is the direction the confirmation window showed the user;
    /// nil → predicted from the current day (notification path).
    func punch(at date: Date, nextAction captured: String? = nil) async {
        guard !isPunching else { return }

        #if DEBUG_MODE
        // Debug mode is offline: the same UI path records the punch locally
        // instead of POSTing to ADP.
        debugRecordPunch(at: date, nextAction: captured)
        #else
        guard isSessionValid else {
            lastError = strings.sessionExpired
            presentLogin()
            return
        }

        if day == nil {
            recomputeDay()
        }
        guard let nextAction = captured ?? day?.nextAction else { return }

        isPunching = true
        clearFeedback()
        let result = await client.punch(now: date)
        isPunching = false
        log("[app] punch → ok: \(result.ok) · HTTP \(result.status.map(String.init) ?? "-") · error: \(result.error ?? "none")")

        if result.ok {
            await reportSuccess(result, nextAction: nextAction)
            return
        }

        switch result.error {
        case "session_expired":
            if result.status == 401 || result.status == 302 {
                await handleExpiredSession()
            } else {
                // status 0 = the request never got an answer (network error or
                // timeout). The punch may have landed anyway → reconcile first.
                await reconcileUncertainPunch(result, nextAction: nextAction)
            }
        case "no_xsrf":
            lastError = strings.noXsrf
            setFeedback(strings.noXsrf, isError: true)
            presentLogin()
        default:
            setFeedback(strings.notComplete, isError: true)
        }
        #endif
    }

    private func reportSuccess(_ result: PunchResult, nextAction: String) async {
        let time = DayCore.formatTime(DayCore.toMinutes(iso: result.entryDateTime))
        let message = nextAction == "in"
            ? strings.punchOkIn(time)
            : strings.punchOkOut(time)
        setFeedback(message, isError: false)
        // The 60 s tick may be in flight; its result predates the punch, so wait
        // for it to land and fetch once more instead of showing stale times.
        await refreshStatusEventually()
    }

    /// Refresh, waiting out a concurrent refresh (which `refreshStatus` drops).
    private func refreshStatusEventually(attempts: Int = 10) async {
        for _ in 0..<attempts {
            if isRefreshing {
                try? await Task.sleep(nanoseconds: 300_000_000)
                continue
            }
            await refreshStatus()
            return
        }
    }

    private func handleExpiredSession() async {
        setFeedback(strings.sessionExpired, isError: true)
        lastError = strings.sessionExpired
        await refreshStatus()
        presentLogin()
    }

    /// Double-punch-safe timeout recovery (background.js `doPunch`): if the sent
    /// timestamp shows up in clock-entries, the punch landed despite the timeout.
    private func reconcileUncertainPunch(_ result: PunchResult, nextAction: String) async {
        let check = await client.status()
        apply(check)

        guard check.valid else {
            // Can't reconcile without a session → treat as expired, ask to log in.
            setFeedback(strings.sessionExpired, isError: true)
            lastError = strings.sessionExpired
            presentLogin()
            return
        }

        if check.entries.contains(where: { $0.entryDateTime == result.entryDateTime }) {
            let time = DayCore.formatTime(DayCore.toMinutes(iso: result.entryDateTime))
            let confirmed = nextAction == "in"
                ? strings.punchOkIn(time)
                : strings.punchOkOut(time)
            setFeedback("\(strings.punchConfirmedTimeout) \(confirmed)", isError: false)
        } else {
            setFeedback(strings.punchFailedTimeout, isError: true)
        }
    }

    // MARK: - Notifications

    /// Once-per-day UserDefaults keys (existence is all that is checked, like
    /// the extension's `chrome.storage.local` flags).
    private static let targetNotifyPrefix = "notify.target."
    private static let lunchNotifyPrefix = "notify.lunch."

    /// Verbatim port of `evaluateNotifications` (poc-extension/background.js
    /// ~427-468), called after every successful refresh.
    ///
    /// Two independent notifications, each gated to once per local day:
    ///   • target reached (`day.open && remaining <= 0`) → 🎯 + Pointer/Ouvrir;
    ///   • lunch reminder (no break detected, clocked in since before the
    ///     window, now ≥ window end + 30 min) → 🍽️.
    /// Delivery failures are silent: a denied permission simply no-ops.
    func evaluateNotifications(day: DayResult, now: Date? = nil) {
        // Resolved here (not in the default argument) so the debug clock seam
        // can supply the simulated time; release behaviour is unchanged.
        let now = now ?? currentDate()
        guard PunchNotification.isAvailable else { return }
        guard status?.valid == true, !day.today.isEmpty else { return }

        let strings = self.strings
        let defaults = UserDefaults.standard

        // Target reached: offer to punch out (background.js "Objectif atteint").
        if settings.notifyEnabled, day.open, day.remaining <= 0 {
            let key = Self.targetNotifyPrefix + day.today
            if defaults.object(forKey: key) == nil {
                let content = UNMutableNotificationContent()
                content.title = strings.notifTargetTitle
                content.body = strings.notifTargetBody(DayCore.formatDuration(day.target))
                content.sound = .default
                content.categoryIdentifier = PunchNotification.categoryID
                post(
                    identifier: "punchOut." + day.today,
                    content: content,
                    gateKey: key,
                    defaults: defaults
                )
            }
        }

        // Lunch reminder: 30 min after the lunch window end, still clocked in.
        // `day.open` required: the extension's outer guard skips everything when
        // the worker is not clocked in (a clocked-out worker is at lunch already).
        if settings.lunchReminderEnabled, day.open, day.lunchDetected == nil, day.startedBeforeLunch {
            let threshold = DayCore.parseHHMM(settings.lunchWindowEnd) + 30
            if DayCore.minutesSinceMidnight(now) >= threshold {
                let key = Self.lunchNotifyPrefix + day.today
                if defaults.object(forKey: key) == nil {
                    let content = UNMutableNotificationContent()
                    content.title = strings.notifLunchTitle
                    content.body = strings.notifLunchBody
                    content.sound = .default
                    post(
                        identifier: "lunchReminder." + day.today,
                        content: content,
                        gateKey: key,
                        defaults: defaults
                    )
                }
            }
        }
    }

    /// Delivers immediately (1 s trigger is the reliable "now" form) and records
    /// the day gate. The gate is written even if delivery fails, exactly like
    /// the extension records its flag after `chrome.notifications.create`.
    private func post(
        identifier: String,
        content: UNMutableNotificationContent,
        gateKey: String,
        defaults: UserDefaults
    ) {
        let request = UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        )
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                logLine("[notif] delivery failed (\(identifier)): \(error.localizedDescription)")
            }
        }
        defaults.set(Date(), forKey: gateKey)
        log("[notif] posted \(identifier)")
    }

    // MARK: - Feedback

    private func setFeedback(_ message: String, isError: Bool) {
        punchFeedback = message
        punchFeedbackIsError = isError
        feedbackClear?.cancel()
        feedbackClear = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: AppState.feedbackLifetime)
            guard !Task.isCancelled else { return }
            self?.punchFeedback = nil
        }
    }

    private func clearFeedback() {
        feedbackClear?.cancel()
        punchFeedback = nil
    }

    // MARK: - Logging

    /// Diagnostics only — never contains cookie values, tokens or passwords.
    private func log(_ message: String) {
        logLine(message)
    }

    // MARK: - Login

    /// Presents the transient login window (or brings it back to front).
    func presentLogin() {
        if let loginFlow {
            loginFlow.bringToFront()
            return
        }
        guard !isLoggingIn else { return }

        isLoggingIn = true
        let flow = LoginFlowController(strings: strings) { [weak self] success in
            Task { @MainActor in
                self?.loginDidFinish(success: success)
            }
        }
        loginFlow = flow
        flow.show()
    }

    private func loginDidFinish(success: Bool) {
        loginFlow = nil
        isLoggingIn = false
        log("[app] login finished success=\(success)")
        guard success else { return }

        Task { @MainActor in
            await refreshStatus()
            if !isSessionValid {
                lastError = strings.noSession
            }
        }
    }
}

// MARK: - Debug mode store (compiled out of release builds)

#if DEBUG_MODE
extension AppState {

    /// Local ISO string for `minutes` since midnight on the *simulated* day.
    /// Every fake punch goes through here, so it always belongs to the day the
    /// popover computes.
    func debugISO(minutes: Int) -> String {
        var calendar = Calendar.current
        calendar.timeZone = .current
        let start = calendar.startOfDay(for: currentDate())
        let date = calendar.date(byAdding: .minute, value: minutes, to: start) ?? start
        return DayCore.localISO(date: date, calendar: calendar, timeZone: .current)
    }

    /// Insert one fake punch, keep the store sorted, recompute the day.
    func debugAdd(entry: ClockEntry) {
        debugEntries = debugSorted(debugEntries + [entry])
        recomputeDay()
    }

    /// Insert one fake punch at an "HH:MM" (minutes since midnight).
    func debugAdd(minutes: Int) {
        debugAdd(entry: ClockEntry(entryDateTime: debugISO(minutes: minutes)))
    }

    /// Replace one fake punch (same slot, new time); the store is re-sorted, so
    /// the in/out parity is recomputed by position.
    func debugUpdate(at index: Int, entry: ClockEntry) {
        guard debugEntries.indices.contains(index) else { return }
        var entries = debugEntries
        entries[index] = entry
        debugEntries = debugSorted(entries)
        recomputeDay()
    }

    func debugUpdate(at index: Int, minutes: Int) {
        debugUpdate(at: index, entry: ClockEntry(entryDateTime: debugISO(minutes: minutes)))
    }

    func debugRemove(at index: Int) {
        guard debugEntries.indices.contains(index) else { return }
        debugEntries.remove(at: index)
        recomputeDay()
    }

    func debugClear() {
        debugEntries = []
        recomputeDay()
    }

    /// A realistic French office day: in 09:02, out 12:31, in 13:28, out 18:07.
    func debugLoadSampleDay() {
        debugEntries = debugSorted([542, 751, 808, 1087].map {
            ClockEntry(entryDateTime: debugISO(minutes: $0))
        })
        recomputeDay()
    }

    /// Freeze/unfreeze the clock. nil = real time.
    ///
    /// When the simulated *date* changes, the fake punches follow it (rebuilt on
    /// the new day, same HH:MM): otherwise the popover would compute an empty
    /// day from punches belonging to another date.
    func debugSetSimulatedNow(_ date: Date?) {
        let previousKey = DayCore.localDateKey(currentDate())
        simulatedNow = date
        let newKey = DayCore.localDateKey(currentDate())
        if previousKey != newKey {
            let minutes = debugEntries.map { DayCore.toMinutes(iso: $0.entryDateTime) }
            debugEntries = debugSorted(minutes.map {
                ClockEntry(entryDateTime: debugISO(minutes: $0))
            })
        }
        recomputeDay()
    }

    /// Local stand-in for the ADP punch path: records the punch and shows the
    /// same success feedback as a real punch, with no network call.
    func debugRecordPunch(at date: Date, nextAction: String?) {
        let minutes = DayCore.minutesSinceMidnight(date)
        // Direction must be read before the punch changes the parity.
        let direction = nextAction ?? day?.nextAction ?? "in"
        debugAdd(minutes: minutes)
        let time = DayCore.formatTime(minutes)
        setFeedback(
            direction == "out" ? strings.punchOkOut(time) : strings.punchOkIn(time),
            isError: false
        )
    }

    private func debugSorted(_ entries: [ClockEntry]) -> [ClockEntry] {
        entries.sorted { $0.entryDateTime < $1.entryDateTime }
    }
}
#endif
