// AppState.swift — single source of truth for the menu-bar app.
//
// Owns the API client, the last known status, the computed day and the user
// settings. Everything is main-actor isolated: views observe `@Published`
// properties, and all network work is awaited from main (URLSession does the
// work off-main).
//
// Refresh policy (tuned in P1):
//   • every 30 s while the last known day is open (session valid), 60 s otherwise
//     — the loop re-reads that state after each cycle,
//   • while ADP is down (5xx/timeout) the retries back off:
//     30 s, 60 s, 120 s, 240 s, then 300 s; a successful probe restores the
//     normal cadence,
//   • when the popover opens, after a login, after a successful punch,
//   • after a wake from sleep,
//   • never automatically on a failed tick: a login window is only presented at
//     launch (once) for an AUTH failure, or after an explicit user action
//     (Punch / Refresh / Log in). An outage never opens it.

import ADPCore
import AppKit
import Combine
import Foundation
import UserNotifications
import WebKit

/// Typed result of one punch attempt.
enum PunchOutcome: Equatable, Sendable {
    case success(message: String)
    case failure(message: String)
    case sessionExpired
    case alreadyPunching
}

/// Typed result of one lunch reminder schedule attempt.
enum LunchReminderOutcome: Equatable, Sendable {
    case scheduled
    case denied
    case unavailable
    case failed
}

@MainActor
final class AppState: ObservableObject {

    // MARK: - Tuning

    /// Menu-bar label and remaining-time refresh cadence. The loop re-reads the
    /// day after every cycle, so a clocked-in day ticks twice as fast:
    /// 30 s while clocked in, 60 s otherwise (see `startRefreshLoop`).
    private static let openRefreshInterval: UInt64 = 30 * 1_000_000_000
    private static let idleRefreshInterval: UInt64 = 60 * 1_000_000_000
    /// Retry cadence while ADP is down, in seconds: 30 → 60 → 120 → 240 → 300.
    private static let outageBackoffSeconds: [UInt64] = [30, 60, 120, 240, 300]
    /// How long a punch feedback line stays visible.
    private static let feedbackLifetime: UInt64 = 8 * 1_000_000_000

    // MARK: - Dependencies

    let client: AdpClient
    /// The ONE Keychain item both the login flow and the settings UI use.
    /// `hasStoredCredential` is a metadata-only query (no item data requested).
    private let keychain = KeychainStore()

    // MARK: - Published state

    @Published var status: StatusResult?
    @Published var day: DayResult?
    @Published var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            SettingsStore.save(settings)
            let lunchChanged = settings.lunchMinutes != oldValue.lunchMinutes
                || settings.lunchReminderEnabled != oldValue.lunchReminderEnabled
            // Settings take effect immediately in the popover.
            recomputeDay()
            if lunchChanged {
                if isSessionValid, let day {
                    evaluateLunchReminder(day: day)
                } else if !settings.lunchReminderEnabled,
                          lunchReminderIsAutomatic
                              || lunchReminderPendingRequest?.automatic == true {
                    cancelLunchReminder()
                }
            }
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
    @Published var debitCredit: DebitCredit?
    /// Return minute of the scheduled lunch reminder, in minutes since midnight.
    /// nil when no reminder is pending.
    @Published private(set) var lunchReminderAt: Int?

    // MARK: - Saved credentials (zero-input auto sign-in)

    /// Credential observed on a successful MANUAL login, waiting for the user's
    /// answer to the save banner. Transient: never persisted, never logged.
    @Published private(set) var saveCredentialOffer: StoredCredential?
    /// Mirrors `KeychainStore.hasStoredCredential()` so the popover can bind to
    /// it (a Keychain query is not observable on its own). Refreshed by
    /// `refreshCredentialPresence()` and after every save/forget.
    @Published private(set) var hasStoredCredential = false

    // MARK: - Account id (the ADP `associateoid`)

    /// Single published source of truth for the account id shown in Settings.
    /// Auto-filled by the `/self` lookup the first status refresh performs, and
    /// overridable by hand (`setAssociateOID`). Refreshed from storage after
    /// every status probe so the auto-fill shows up without a relaunch.
    @Published private(set) var associateOID = ""

    // MARK: - Private state

    private var loginFlow: LoginFlowController?
    /// Set by "Save credentials now": the click is the consent, so the captured
    /// pair is stored directly instead of going through the banner.
    private var saveCredentialOnSuccess = false
    private var refreshLoop: Task<Void, Never>?
    private var feedbackClear: Task<Void, Never>?
    private var launchObserver: AnyCancellable?
    private var wakeObserver: AnyCancellable?
    private var didStart = false
    /// In-flight balance fetch: `apply` is synchronous and runs on every tick, so
    /// the fetch is detached and never stacked (a second tick skips it).
    private var debitCreditTask: Task<Void, Never>?
    /// Consecutive probes that failed with an outage (0 = healthy). Drives the
    /// retry backoff and resets on the first successful probe.
    private var consecutiveOutages = 0
    /// Set on the transition into an outage so the notification is posted once;
    /// cleared by the next successful probe.
    private var outageNotified = false
    private struct LunchReminderRequest {
        let dayKey: String
        let minutes: Int
        let automatic: Bool
    }

    /// Identifier of the pending lunch reminder. Cancel needs the exact id of
    /// the last schedule, because it carries the day key.
    private var lunchReminderIdentifier: String?
    /// True when the pending reminder was scheduled by the setting, not by the
    /// user's "Remind me" button.
    private var lunchReminderIsAutomatic = false
    /// Return minute the user dismissed for the current lunch. The automatic
    /// setting must not re-schedule it on the next refresh.
    private var lunchReminderSuppressedAt: Int?
    /// Latest requested schedule. Cleared when the operation finishes or is
    /// cancelled.
    private var lunchReminderPendingRequest: LunchReminderRequest?
    /// Generation token. Every new schedule and every cancel increments it.
    private var lunchReminderGeneration = 0
    /// Last schedule operation. A new schedule awaits it before adding, so a
    /// stale cleanup cannot remove a newer pending request.
    private var lunchReminderOperation: Task<LunchReminderOutcome, Never>?

    // MARK: - Init

    init(client: AdpClient = AdpClient(), settings: AppSettings? = nil) {
        self.client = client
        self.settings = (settings ?? SettingsStore.load()).normalized

        // Seed the balance from the last successful fetch (the popover may open
        // before the first `timeOffBalances` answer).
        let storedMinutes = UserDefaults.standard.object(forKey: AppState.debitCreditKey) as? Int
        self.debitCredit = storedMinutes.map { DebitCredit(minutes: $0) }

        // Metadata-only (no item data requested) so it is safe at launch.
        self.hasStoredCredential = self.keychain.hasStoredCredential()

        // Seed the Settings row from the last stored (or auto-filled) id.
        self.associateOID = self.client.storedAssociateOID()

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

    /// What the last probe said, in the shapes the UI reacts to.
    enum SessionState: Equatable {
        /// No probe answered yet.
        case unknown
        /// Valid ADP session with clock entries.
        case valid
        /// Auth failure: log in again.
        case expired
        /// ADP or the network is down: retry, never log in.
        case unavailable
    }

    var sessionState: SessionState {
        guard let status else { return .unknown }
        if status.valid { return .valid }
        return status.failure == .auth ? .expired : .unavailable
    }

    /// True while ADP is unreachable (5xx, timeout, unexpected 2xx body).
    /// A 200 HTML page is the expired-session login page, i.e. `.expired`.
    var isOutage: Bool { sessionState == .unavailable }

    /// Glyph selector for the menu bar item; `.down` during an outage, `.none`
    /// when the session is invalid or the day has not been computed yet.
    var menuBarStatus: DayCore.MenuBarStatus {
        DayCore.menuBarStatus(valid: status?.valid == true, day: day, down: isOutage)
    }

    var strings: Strings {
        Strings(lang: settings.lang)
    }

    var isSessionValid: Bool {
        status?.valid == true
    }

    /// Menu bar label content: "ADP" outage, "!" invalid, "3h12"/"45m"
    /// remaining, "+6m"/"+1h05" overtime, "OK" at the exact target. "…" until
    /// the very first probe answers.
    var menuBarLabel: String {
        DayCore.menuBarLabel(valid: status?.valid, day: day, down: isOutage)
    }

    var menuBarTooltip: String {
        let strings = self.strings
        switch sessionState {
        case .unavailable:
            return "\(strings.appName) — \(strings.outageTooltip(status?.httpStatus ?? 0))"
        case .valid:
            guard let day else { return "\(strings.appName) — \(strings.sessionExpired)" }
            if day.remaining <= 0 {
                return "\(strings.appName) — \(strings.overtime) : \(DayCore.formatDuration(max(0, day.worked - day.target)))"
            }
            return "\(strings.appName) — \(strings.remaining) : \(DayCore.formatDuration(day.remaining))"
        case .expired, .unknown:
            return "\(strings.appName) — \(strings.sessionExpired)"
        }
    }

    // MARK: - Lifecycle

    /// Probe the session, present the login window only for an auth failure,
    /// then start ticking. An ADP outage never opens a window.
    func start() {
        guard !didStart else { return }
        didStart = true
        Task { @MainActor in
            await refreshStatus()
            if sessionState == .expired {
                presentLogin()
            }
            startRefreshLoop()
        }
    }

    /// Ticks forever, re-reading the cadence every cycle: a clocked-in day needs
    /// fresh remaining/suggestion values twice as often as an idle one, and an
    /// outage backs off up to 5 minutes.
    private func startRefreshLoop() {
        refreshLoop?.cancel()
        refreshLoop = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let interval: UInt64
                switch self.sessionState {
                case .unavailable:
                    interval = AppState.outageInterval(consecutiveOutages: self.consecutiveOutages)
                case .valid where self.day?.open == true:
                    interval = AppState.openRefreshInterval
                default:
                    interval = AppState.idleRefreshInterval
                }
                try? await Task.sleep(nanoseconds: interval)
                guard !Task.isCancelled else { return }
                await self.refreshStatus()
            }
        }
    }

    /// Delay before the next probe while ADP is down: 30 s after the first
    /// outage, then 60/120/240 s, capped at 300 s.
    private static func outageInterval(consecutiveOutages: Int) -> UInt64 {
        let index = min(max(consecutiveOutages - 1, 0), outageBackoffSeconds.count - 1)
        return outageBackoffSeconds[index] * 1_000_000_000
    }

    // MARK: - Status

    /// Silent refresh: updates state, never opens a window.
    func refreshStatus() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let result = await client.status()
        apply(result)
        // `client.status()` runs the `/self` fallback, which caches the id when
        // nothing was stored yet: publish it so the Settings row fills in
        // without a relaunch. A value the user typed is returned by the client
        // first and therefore never overwritten here.
        refreshAssociateOIDFromStorage()
        logLine("[app] refresh → valid: \(result.valid) · HTTP \(result.httpStatus) · entries: \(result.entries.count)")
    }

    /// Waits for an in-flight refresh, then returns true. Starts one refresh
    /// when none runs. Never starts a duplicate probe.
    func refreshStatusWaiting() async -> Bool {
        if isRefreshing {
            return await waitForRefreshToEnd(attempts: 100)
        }
        await refreshStatus()
        return true
    }

    /// Re-reads the stored id into the published value (no network, no logging
    /// of the value itself).
    private func refreshAssociateOIDFromStorage() {
        let stored = client.storedAssociateOID()
        if stored != associateOID {
            associateOID = stored
        }
    }

    // MARK: - Account id (settings)

    /// Persists the account id typed in Settings.
    ///
    /// - empty → the stored id is cleared, so the next `/self` lookup fills it
    ///   in again (the published value follows immediately);
    /// - non-empty → stored (a manual value always wins over `/self`), a stored
    ///   credential is re-keyed to the new login, then the status is refreshed
    ///   so the whole app talks to the right account.
    ///
    /// Only the outcome is logged, never the id.
    func setAssociateOID(_ raw: String) {
        let resolved = client.setAssociateOID(raw)
        associateOID = resolved

        guard !resolved.isEmpty else {
            logLine("[app] account id cleared")
            return
        }
        logLine("[app] account id updated")
        resyncStoredCredentialLogin(to: resolved)

        Task { @MainActor in
            await refreshStatus()
        }
    }

    /// The Keychain account IS the login, so a manually corrected id must also
    /// become the stored credential's account, otherwise auto sign-in keeps
    /// typing the old username. The password is read only to be written back
    /// under the new login (never logged). The stale item is removed after the
    /// new one exists, so a failed save leaves a usable credential behind.
    private func resyncStoredCredentialLogin(to id: String) {
        guard let credential = keychain.load(), credential.login != id else { return }
        do {
            try keychain.save(login: id, password: credential.password)
            keychain.delete(login: credential.login)
            logLine("[app] stored credential re-keyed to the new account id")
        } catch {
            logLine("[app] stored credential re-key failed: \(error)")
        }
    }

    /// User-initiated refresh: retry immediately; open the login window only for
    /// an auth failure (never for an ADP outage). Re-arms the poll cadence from
    /// this attempt, since the running loop may be in a long backoff sleep.
    func refreshNow() async {
        await refreshStatus()
        switch sessionState {
        case .expired:
            lastError = strings.sessionExpired
            presentLogin()
        case .unavailable:
            // Outage: the popover explains it; logging in would not help.
            lastError = nil
        case .valid, .unknown:
            break
        }
        startRefreshLoop()
    }

    private func apply(_ result: StatusResult) {
        status = result

        switch result.failure {
        case .auth:
            day = nil
            lastError = strings.sessionExpired
        case .unavailable:
            day = nil
            lastError = nil
            consecutiveOutages += 1
            notifyOutageIfNeeded(result)
        case .none:
            guard result.valid else {
                // 2xx without the expected payload: a service problem, not auth.
                day = nil
                lastError = nil
                consecutiveOutages += 1
                notifyOutageIfNeeded(result)
                return
            }
            // Recovery: normal cadence, and a future outage notifies again.
            consecutiveOutages = 0
            outageNotified = false
            lastError = nil
            // Only a successful probe is a sync: during an outage the header
            // keeps showing when ADP last answered with real data.
            lastSyncAt = Date()
            recomputeDay(entries: result.entries)
            if let day {
                evaluateNotifications(day: day)
            }
            refreshDebitCredit()
        }
    }

    // MARK: - Debit / credit balance

    /// UserDefaults key holding the last successfully loaded balance, in minutes.
    private static let debitCreditKey = "debitCredit.v2"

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
            logLine("[app] debit-credit → ok: \(result.ok)")
            guard result.ok else { return }

            self.debitCredit = result.debitCredit
            let defaults = UserDefaults.standard
            if let balance = result.debitCredit {
                defaults.set(balance.minutes, forKey: AppState.debitCreditKey)
            } else {
                defaults.removeObject(forKey: AppState.debitCreditKey)
            }
        }
    }

    private func recomputeDay(entries: [ClockEntry]? = nil) {
        guard let entries = entries ?? status?.entries, isSessionValid else {
            day = nil
            return
        }
        day = DayCore.computeDay(entries: entries, now: Date(), settings: settings.daySettings)
    }

    // MARK: - Punch

    /// Polls every 300 ms until no refresh is in flight; false if `attempts`
    /// polls all saw one running.
    private func waitForRefreshToEnd(attempts: Int) async -> Bool {
        for _ in 0..<attempts {
            guard isRefreshing else { return true }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        return false
    }

    /// One punch at `date`, never automatic.
    ///
    /// `nextAction` is the direction the popover editor showed the user;
    /// nil → predicted from the current day (notification path).
    /// `presentLoginOnAuthFailure` is false for MCP callers: they get a typed
    /// outcome and never open the login window.
    @discardableResult
    func punch(
        at date: Date,
        nextAction captured: String? = nil,
        presentLoginOnAuthFailure: Bool = true
    ) async -> PunchOutcome {
        guard !isPunching else { return .alreadyPunching }

        switch sessionState {
        case .valid:
            break
        case .expired:
            lastError = strings.sessionExpired
            if presentLoginOnAuthFailure {
                presentLogin()
            }
            return .sessionExpired
        case .unavailable, .unknown:
            // Never a login prompt for an outage: no request was sent.
            setFeedback(strings.punchUnavailable, isError: true)
            return .failure(message: strings.punchUnavailable)
        }

        if day == nil {
            recomputeDay()
        }
        guard let nextAction = captured ?? day?.nextAction else {
            return .failure(message: strings.notComplete)
        }

        isPunching = true
        clearFeedback()
        let result = await client.punch(now: date)
        isPunching = false
        logLine("[app] punch → ok: \(result.ok) · HTTP \(result.status.map(String.init) ?? "-") · error: \(result.error ?? "none")")

        if result.ok {
            let message = await reportSuccess(result, nextAction: nextAction)
            return .success(message: message)
        }

        switch result.error {
        case "session_expired":
            return await handleExpiredSession(presentLoginOnAuthFailure: presentLoginOnAuthFailure)
        case "server_unavailable":
            // 5xx or timeout: the POST may have landed. Reconcile with
            // clock-entries, never re-send it.
            return await reconcileUncertainPunch(
                result,
                nextAction: nextAction,
                presentLoginOnAuthFailure: presentLoginOnAuthFailure
            )
        case "no_xsrf":
            lastError = strings.noXsrf
            setFeedback(strings.noXsrf, isError: true)
            if presentLoginOnAuthFailure {
                presentLogin()
            }
            return .failure(message: strings.noXsrf)
        default:
            setFeedback(strings.notComplete, isError: true)
            return .failure(message: strings.notComplete)
        }
    }

    private func successMessage(_ result: PunchResult, nextAction: String) -> String {
        let time = DayCore.formatTime(DayCore.toMinutes(iso: result.entryDateTime))
        return nextAction == "in" ? strings.punchOkIn(time) : strings.punchOkOut(time)
    }

    private func reportSuccess(_ result: PunchResult, nextAction: String) async -> String {
        let message = successMessage(result, nextAction: nextAction)
        setFeedback(message, isError: false)
        // A new punch starts a new break; an earlier dismissal no longer applies.
        lunchReminderSuppressedAt = nil
        // Any successful punch ends the lunch break.
        cancelLunchReminder()
        // The 60 s tick may be in flight; its result predates the punch, so wait
        // for it to land and fetch once more instead of showing stale times.
        await refreshStatusEventually()
        return message
    }

    /// Refresh, waiting out a concurrent refresh (which `refreshStatus` drops).
    private func refreshStatusEventually(attempts: Int = 10) async {
        if await waitForRefreshToEnd(attempts: attempts) {
            await refreshStatus()
        }
    }

    private func handleExpiredSession(presentLoginOnAuthFailure: Bool) async -> PunchOutcome {
        setFeedback(strings.sessionExpired, isError: true)
        lastError = strings.sessionExpired
        await refreshStatus()
        if presentLoginOnAuthFailure {
            presentLogin()
        }
        return .sessionExpired
    }

    /// Uncertain-punch recovery (timeout or 5xx): check whether the sent
    /// timestamp landed. Never auto-retry the POST, and never report a
    /// definitive failure while the answer is unknown.
    private func reconcileUncertainPunch(
        _ result: PunchResult,
        nextAction: String,
        presentLoginOnAuthFailure: Bool
    ) async -> PunchOutcome {
        let check = await client.status()
        apply(check)

        guard check.valid else {
            if check.failure == .auth {
                setFeedback(strings.sessionExpired, isError: true)
                lastError = strings.sessionExpired
                if presentLoginOnAuthFailure {
                    presentLogin()
                }
                return .sessionExpired
            } else {
                // ADP still unreachable: the punch is unconfirmed, not failed.
                setFeedback(strings.punchUnconfirmed, isError: true)
                return .failure(message: strings.punchUnconfirmed)
            }
        }

        if check.entries.contains(where: { $0.entryDateTime == result.entryDateTime }) {
            let confirmed = successMessage(result, nextAction: nextAction)
            let message = "\(strings.punchConfirmedTimeout) \(confirmed)"
            setFeedback(message, isError: false)
            // The punch landed, so the lunch break is over.
            cancelLunchReminder()
            return .success(message: message)
        } else {
            setFeedback(strings.punchUnconfirmed, isError: true)
            return .failure(message: strings.punchUnconfirmed)
        }
    }

    // MARK: - Notifications

    /// Once-per-day UserDefaults keys (existence is all that is checked).
    private static let targetNotifyPrefix = "notify.target."
    /// Identifier prefix of the lunch reminder. The suffix is the local day key.
    private static let lunchReminderPrefix = "lunchReturn."

    /// One notification per outage, posted on the transition into
    /// `.unavailable`. `outageNotified` is only cleared by a successful probe,
    /// so nothing is posted again until ADP recovers.
    private func notifyOutageIfNeeded(_ result: StatusResult) {
        guard !outageNotified else { return }
        outageNotified = true
        guard PunchNotification.isAvailable else { return }

        let strings = self.strings
        let content = UNMutableNotificationContent()
        content.title = strings.notifOutageTitle
        content.body = strings.notifOutageBody(result.httpStatus)
        post(identifier: "adpOutage", content: content)
    }

    /// Applies the notification rules (`docs/BUSINESS-RULES.md` §4) after every
    /// successful refresh.
    ///
    /// One notification: the end-of-day reminder, gated to once per local day.
    ///   • target reached (`day.open && remaining <= 0`) → 🎯.
    /// Delivery failures are silent: a denied permission simply no-ops.
    func evaluateNotifications(day: DayResult) {
        guard PunchNotification.isAvailable else { return }
        guard status?.valid == true else { return }

        evaluateLunchReminder(day: day)

        let strings = self.strings
        let defaults = UserDefaults.standard
        let due = DayCore.dueNotifications(day: day, notifyEnabled: settings.notifyEnabled)

        // Target reached: remind to punch out.
        if due {
            let key = Self.targetNotifyPrefix + day.today
            if defaults.object(forKey: key) == nil {
                let content = UNMutableNotificationContent()
                content.title = strings.notifTargetTitle
                content.body = strings.notifTargetBody(DayCore.formatDuration(day.target))
                // Custom chime: EndOfDayChime.caf is bundled in Resources.
                content.sound = UNNotificationSound(named: UNNotificationSoundName("EndOfDayChime.caf"))
                post(
                    identifier: "punchOut." + day.today,
                    content: content,
                    gateKey: key,
                    defaults: defaults
                )
            }
        }
    }

    // MARK: - Lunch return reminder

    /// Schedules the lunch return reminder at `minutes`, for the local day
    /// `dayKey`. The user starts the schedule, or the setting starts it.
    /// The reminder never punches.
    ///
    /// `automatic` marks a setting-driven reminder. `showDeniedFeedback` is
    /// false for automatic attempts: a denied permission stays silent.
    @discardableResult
    func scheduleLunchReminder(
        at minutes: Int,
        dayKey: String,
        automatic: Bool = false,
        showDeniedFeedback: Bool = true
    ) async -> LunchReminderOutcome {
        guard PunchNotification.isAvailable else { return .unavailable }

        lunchReminderGeneration += 1
        let generation = lunchReminderGeneration
        lunchReminderPendingRequest = LunchReminderRequest(
            dayKey: dayKey,
            minutes: minutes,
            automatic: automatic
        )
        let previous = lunchReminderOperation
        let operation = Task { @MainActor [weak self] in
            _ = await previous?.value
            guard let self else { return LunchReminderOutcome.failed }
            let outcome = await self.performScheduleLunchReminder(
                at: minutes,
                dayKey: dayKey,
                automatic: automatic,
                showDeniedFeedback: showDeniedFeedback,
                generation: generation
            )
            if self.lunchReminderGeneration == generation {
                self.lunchReminderPendingRequest = nil
            }
            return outcome
        }
        lunchReminderOperation = operation
        return await operation.value
    }

    /// Runs one serialized schedule attempt. The generation checks drop a
    /// request that a cancel or a newer schedule replaced.
    private func performScheduleLunchReminder(
        at minutes: Int,
        dayKey: String,
        automatic: Bool,
        showDeniedFeedback: Bool,
        generation: Int
    ) async -> LunchReminderOutcome {
        guard generation == lunchReminderGeneration else { return .failed }
        guard let date = DayCore.composeDate(minutes: minutes) else { return .failed }
        let interval = date.timeIntervalSinceNow
        guard interval > 0 else { return .failed }

        let notificationSettings = await UNUserNotificationCenter.current().notificationSettings()
        guard generation == lunchReminderGeneration else { return .failed }
        guard notificationSettings.authorizationStatus != .denied else {
            if showDeniedFeedback {
                setFeedback(strings.reminderDenied, isError: true)
            }
            return .denied
        }

        let strings = self.strings
        let identifier = Self.lunchReminderPrefix + dayKey
        let content = UNMutableNotificationContent()
        content.title = strings.notifLunchTitle
        content.body = strings.notifLunchBody
        // Custom chime: LunchChime.caf is bundled in Resources.
        content.sound = UNNotificationSound(named: UNNotificationSoundName("LunchChime.caf"))

        let trigger = UNTimeIntervalNotificationTrigger(
            timeInterval: max(1, interval),
            repeats: false
        )
        let request = UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: trigger
        )

        do {
            try await UNUserNotificationCenter.current().add(request)
        } catch {
            logLine("[notif] lunch reminder failed: \(error.localizedDescription)")
            return .failed
        }

        guard generation == lunchReminderGeneration else {
            // A cancel or a newer schedule superseded this add. Remove the late
            // request and leave the published state to the newer generation.
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: [identifier])
            center.removeDeliveredNotifications(withIdentifiers: [identifier])
            logLine("[notif] stale lunch reminder discarded")
            return .failed
        }

        lunchReminderIdentifier = identifier
        lunchReminderAt = minutes
        lunchReminderIsAutomatic = automatic
        if !automatic {
            // A manual request overrides an earlier dismissal.
            lunchReminderSuppressedAt = nil
        }
        logLine("[notif] lunch reminder scheduled at \(DayCore.formatTime(minutes))")
        return .scheduled
    }

    /// Removes the pending lunch reminder and its delivered banner.
    /// The automatic setting may schedule it again on the next refresh.
    func cancelLunchReminder() {
        lunchReminderGeneration += 1
        let identifier = lunchReminderIdentifier
            ?? lunchReminderPendingRequest.map { Self.lunchReminderPrefix + $0.dayKey }
            ?? day.map { Self.lunchReminderPrefix + $0.today }
        let hadReminder = lunchReminderAt != nil
        lunchReminderAt = nil
        lunchReminderIdentifier = nil
        lunchReminderIsAutomatic = false
        lunchReminderPendingRequest = nil

        guard PunchNotification.isAvailable, let identifier else { return }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
        if hadReminder {
            logLine("[notif] lunch reminder cancelled")
        }
    }

    /// Cancels the reminder on the user's request. The automatic setting must
    /// not re-schedule it for the same lunch.
    func dismissLunchReminder() {
        lunchReminderSuppressedAt = lunchReminderAt
        cancelLunchReminder()
    }

    /// Applies the lunch return rule after a successful refresh or a lunch
    /// setting change.
    ///
    /// - An open day cancels the reminder and clears the dismissal.
    /// - A pending reminder that is stale, past, no longer applies or no longer
    ///   matches the return time is cancelled.
    /// - Disabling the setting cancels an automatic reminder. A manual
    ///   reminder keeps working.
    /// - When the setting is on, a lunch clock-out schedules the reminder
    ///   automatically.
    private func evaluateLunchReminder(day: DayResult) {
        if day.open {
            lunchReminderSuppressedAt = nil
            cancelLunchReminder()
            return
        }

        let expectedIdentifier = Self.lunchReminderPrefix + day.today
        let nowMinute = DayCore.minutesSinceMidnight(Date())
        let returnMinute = DayCore.lunchReturnMinutes(
            day,
            lunchMinutes: settings.lunchMinutes
        )
        let returnIsFuture = returnMinute.map { $0 > nowMinute } ?? false

        let manualPublished = lunchReminderAt != nil
            && !lunchReminderIsAutomatic
            && lunchReminderIdentifier == expectedIdentifier
        let manualInFlight = lunchReminderPendingRequest.map {
            !$0.automatic && $0.dayKey == day.today
        } ?? false
        let manualPending = manualPublished || manualInFlight

        let publishedValid = lunchReminderAt != nil
            && returnIsFuture
            && lunchReminderAt == returnMinute
            && lunchReminderIdentifier == expectedIdentifier
        let inFlightValid = lunchReminderPendingRequest.map {
            $0.dayKey == day.today && $0.minutes == returnMinute && returnIsFuture
        } ?? false

        if (lunchReminderAt != nil || lunchReminderIdentifier != nil) && !publishedValid {
            cancelLunchReminder()
        }
        if lunchReminderPendingRequest != nil && !inFlightValid {
            cancelLunchReminder()
        }

        guard settings.lunchReminderEnabled else {
            if lunchReminderAt != nil, lunchReminderIsAutomatic {
                cancelLunchReminder()
            }
            if lunchReminderPendingRequest?.automatic == true {
                cancelLunchReminder()
            }
            if manualPending,
               returnIsFuture,
               let returnMinute,
               lunchReminderAt != returnMinute,
               lunchReminderPendingRequest?.minutes != returnMinute {
                scheduleLunchReminderSilently(
                    at: returnMinute,
                    dayKey: day.today,
                    automatic: false
                )
            }
            return
        }

        guard returnIsFuture, let returnMinute else { return }
        guard lunchReminderSuppressedAt != returnMinute else { return }
        guard lunchReminderAt != returnMinute else { return }
        if let request = lunchReminderPendingRequest,
           request.dayKey == day.today,
           request.minutes == returnMinute {
            return
        }

        // A manual reminder follows the new lunch length, not the setting.
        if manualPending {
            scheduleLunchReminderSilently(
                at: returnMinute,
                dayKey: day.today,
                automatic: false
            )
            return
        }

        scheduleLunchReminderSilently(
            at: returnMinute,
            dayKey: day.today,
            automatic: true
        )
    }

    private func scheduleLunchReminderSilently(
        at minutes: Int,
        dayKey: String,
        automatic: Bool
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.scheduleLunchReminder(
                at: minutes,
                dayKey: dayKey,
                automatic: automatic,
                showDeniedFeedback: false
            )
        }
    }

    /// Delivers immediately (1 s trigger is the reliable "now" form) and records
    /// the optional once-a-day gate. The gate is written even if delivery fails.
    private func post(
        identifier: String,
        content: UNMutableNotificationContent,
        gateKey: String? = nil,
        defaults: UserDefaults = .standard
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
        if let gateKey {
            defaults.set(Date(), forKey: gateKey)
        }
        logLine("[notif] posted \(identifier)")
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

    // MARK: - Logout

    /// Ends the ADP session on demand: drops every `.adp.com` cookie from the
    /// shared `HTTPCookieStorage` and from WebKit's default data store, then
    /// resets the published state to the exact shape a failed probe leaves, so
    /// the popover falls back to its "Se connecter" state.
    ///
    /// Deliberately non-destructive: the Keychain item and the settings are
    /// untouched (auto sign-in keeps working) and no login window is opened —
    /// the popover's own "Se connecter" button handles that.
    func logout() {
        cancelLunchReminder()
        lunchReminderSuppressedAt = nil
        Task {
            // Off the main thread: `HTTPCookieStorage` syncs on a default-QoS
            // queue (priority inversion otherwise). Same domain filter as the
            // login flow's cookie hand-off.
            let deleted = await Task.detached {
                let storage = HTTPCookieStorage.shared
                let adpCookies = (storage.cookies ?? [])
                    .filter { $0.domain.lowercased().hasSuffix("adp.com") }
                adpCookies.forEach(storage.deleteCookie)
                return adpCookies.count
            }.value

            // The next login window reuses WebKit's default store, which mirrors
            // the cookies independently: purge it too, otherwise it could
            // resurrect the session we just ended. The state reset waits for it
            // so the UI only flips once the session is gone.
            await WKWebsiteDataStore.default().removeData(
                ofTypes: [WKWebsiteDataTypeCookies],
                modifiedSince: .distantPast
            )
            resetSessionAfterLogout(sharedCookiesDeleted: deleted)
        }
    }

    /// Mirrors the invalid branch of `apply(_:)`: same fields, so a sign-out is
    /// indistinguishable from an expired session.
    private func resetSessionAfterLogout(sharedCookiesDeleted: Int) {
        status = StatusResult(entries: [], valid: false, httpStatus: 0)
        day = nil
        logLine("[app] logged out — \(sharedCookiesDeleted) .adp.com cookie(s) deleted, session reset")
    }

    // MARK: - Login

    /// Presents the transient login window (or brings it back to front).
    ///
    /// The flow starts hidden when the user chose headless auto sign-in; it is
    /// then only revealed (by `bringToFront`, or by a fallback inside the flow)
    /// when the user asks for it or the automatic attempt needs help.
    func presentLogin(saveCredential: Bool = false) {
        if saveCredential { saveCredentialOnSuccess = true }
        if let loginFlow {
            loginFlow.bringToFront()
            return
        }
        guard !isLoggingIn else { return }

        isLoggingIn = true
        let flow = LoginFlowController(
            strings: strings,
            keychain: keychain,
            autoLoginEnabled: settings.autoLoginEnabled,
            headlessLogin: settings.headlessLogin
        ) { [weak self] success, credential in
            Task { @MainActor in
                self?.loginDidFinish(success: success, capturedCredential: credential)
            }
        }
        loginFlow = flow
        flow.show()
    }

    private func loginDidFinish(success: Bool, capturedCredential: StoredCredential?) {
        loginFlow = nil
        isLoggingIn = false
        let autoSave = saveCredentialOnSuccess
        saveCredentialOnSuccess = false
        logLine("[app] login finished success=\(success)")
        guard success else { return }

        // The manual capture only knows the password. The account id comes from
        // the identity call the first status refresh performs, so the offer is
        // made after it — a first run has nothing cached yet.
        let capturedPassword = capturedCredential.flatMap { $0.password.isEmpty ? nil : $0.password }

        Task { @MainActor in
            await refreshStatus()
            // Also covers the case where the refresh above was dropped because
            // another probe was already in flight.
            refreshAssociateOIDFromStorage()
            if sessionState == .expired {
                lastError = strings.noSession
            }

            guard let capturedPassword else {
                if autoSave { logLine("[app] save requested but no credential was captured") }
                return
            }
            let resolved = client.storedAssociateOID()
            guard !resolved.isEmpty else {
                logLine("[app] credential captured but account id unresolved")
                return
            }
            // Offer to store the pair. Nothing is saved until the user confirms.
            // No `hasStoredCredential` gate: a stale saved password that failed
            // the automatic attempt is exactly what a manual login replaces.
            saveCredentialOffer = StoredCredential(login: resolved, password: capturedPassword)
            if autoSave { saveOfferedCredential() }
        }
    }

    // MARK: - Saved credentials (zero-input auto sign-in)

    /// Re-reads the item's existence (metadata only). Call it when the popover
    /// appears: the Keychain can change outside the app (Keychain Access).
    func refreshCredentialPresence() {
        hasStoredCredential = keychain.hasStoredCredential()
    }

    /// Stores the offered pair, dismisses the banner, and turns auto sign-in on:
    /// saving a password is what makes the feature usable, so the first save
    /// enables it. Only the outcome is logged, never the values.
    func saveOfferedCredential() {
        guard let credential = saveCredentialOffer else { return }
        saveCredentialOffer = nil
        do {
            try keychain.save(login: credential.login, password: credential.password)
            hasStoredCredential = true
            settings.autoLoginEnabled = true
            logLine("[app] credential saved — auto sign-in on")
        } catch {
            logLine("[app] credential save failed: \(error)")
        }
    }

    /// Drops the offer without storing anything.
    func dismissCredentialOffer() {
        saveCredentialOffer = nil
    }

    /// Removes the Keychain item and turns the dependent settings off, so the
    /// UI never claims an auto sign-in it cannot perform.
    func forgetCredentials() {
        keychain.delete()
        hasStoredCredential = false
        settings.autoLoginEnabled = false
        settings.headlessLogin = false
        logLine("[app] stored credential deleted")
    }
}
