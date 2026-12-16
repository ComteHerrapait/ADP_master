// MCPAppServer.swift — app-side adapter for the local MCP control server.
//
// The backend maps live AppState into the core payloads. It never recomputes
// day rules. It delegates punches, refreshes, settings and reminders to
// AppState. The host owns the Unix-socket server and stays inert while MCP
// access is disabled.

import ADPCore
import Foundation

// MARK: - AppState backend

@MainActor
final class MCPAppBackendImpl: MCPAppBackend {

    // AppState does not retain the host or the backend, so there is no cycle.
    private let state: AppState

    init(state: AppState) {
        self.state = state
    }

    // MARK: Version

    var serverVersion: String {
        AppVersion.display
    }

    // MARK: Status

    func currentStatus() -> MCPStatusPayload {
        let status = state.status
        let session: String
        switch state.sessionState {
        case .unknown: session = "unknown"
        case .valid: session = "valid"
        case .expired: session = "expired"
        case .unavailable: session = "unavailable"
        }

        return MCPStatusPayload(
            session: session,
            valid: status?.valid == true,
            httpStatus: status?.httpStatus,
            lastSyncAt: state.lastSyncAt.map(Self.iso8601String),
            lastError: state.lastError,
            isRefreshing: state.isRefreshing,
            isPunching: state.isPunching,
            day: state.day.map(dayPayload),
            payPeriod: payPeriodPayload(),
            balance: state.debitCredit.map(balancePayload),
            lunchReminderAt: state.lunchReminderAt.map(DayCore.formatTime)
        )
    }

    /// Silent refresh. It never opens the login window.
    func refresh() async throws -> MCPStatusPayload {
        let finished = await state.refreshStatusWaiting()
        guard finished else {
            throw MCPToolError("A refresh is already in progress. Try again.")
        }
        return currentStatus()
    }

    private static func iso8601String(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    /// Maps the computed day to the payload. Only display values are derived.
    private func dayPayload(_ day: DayResult) -> MCPDay {
        let settings = state.settings
        let overtimeMinutes = max(0, day.worked - day.target)
        let lunchReturnMinute = DayCore.lunchReturnMinutes(
            day,
            lunchMinutes: settings.lunchMinutes
        )
        return MCPDay(
            date: day.today,
            open: day.open,
            entries: day.entries.map { MCPEntry(time: $0.time, iso: $0.iso) },
            count: day.count,
            workedMinutes: day.worked,
            worked: DayCore.formatDuration(day.worked),
            targetMinutes: day.target,
            target: DayCore.formatDuration(day.target),
            remainingMinutes: day.remaining,
            remaining: DayCore.formatDuration(day.remaining),
            overtimeMinutes: overtimeMinutes,
            overtime: DayCore.formatDuration(overtimeMinutes),
            nextAction: day.nextAction,
            endOfDay: DayCore.endOfDayMinutes(day).map(DayCore.formatTime),
            suggestedClockOut: day.suggestedClockOut.map(DayCore.formatTime),
            lunchDetectedMinutes: day.lunchDetected,
            lunchAdjustMinutes: day.lunchAdjust,
            lunchReturnAt: lunchReturnMinute.map(DayCore.formatTime),
            startedBeforeLunch: day.startedBeforeLunch
        )
    }

    private func payPeriodPayload() -> MCPPayPeriod {
        let now = Date()
        let calendar = Calendar.current
        let end = PayPeriod.endDate(now: now, calendar: calendar)
        let endKey = DayCore.localDateKey(end, calendar: calendar, timeZone: .current)
        return MCPPayPeriod(
            daysRemaining: PayPeriod.daysRemaining(now: now, calendar: calendar),
            endDate: endKey
        )
    }

    private func balancePayload(_ balance: DebitCredit) -> MCPBalance {
        let tone: String
        switch balance.tone {
        case .deficit: tone = "deficit"
        case .balanced: tone = "balanced"
        case .surplus: tone = "surplus"
        }
        return MCPBalance(minutes: balance.minutes, text: balance.text, tone: tone)
    }

    // MARK: Punch

    func punch(direction: String?, time: String?) async throws -> MCPPunchResult {
        try requireValidSession()
        guard !state.isPunching else {
            throw MCPToolError("A punch is already in progress.")
        }
        guard let day = state.day else {
            throw MCPToolError("Today's status is not available. Call refresh first.")
        }
        if let direction, direction != day.nextAction {
            throw MCPToolError(
                "Direction mismatch: requested \"\(direction)\" but the next punch is \"\(day.nextAction)\"."
            )
        }

        let date: Date
        if let time {
            guard let minutes = DayCore.parseStrictHHMM(time) else {
                throw MCPToolError(
                    "Invalid time \"\(time)\". Use H:MM or HH:MM from 00:00 to 23:59."
                )
            }
            guard let composed = DayCore.composeDate(minutes: minutes) else {
                throw MCPToolError(
                    "The time \(DayCore.formatTime(minutes)) does not exist on this date."
                )
            }
            date = composed
        } else {
            date = Date()
        }

        var warning: String?
        if time != nil,
           let lastISO = day.entries.last?.iso,
           let last = DayCore.parseISO(lastISO),
           date < last {
            warning = "The chosen time is earlier than the last punch of the day."
        }

        let outcome = await state.punch(
            at: date,
            nextAction: day.nextAction,
            presentLoginOnAuthFailure: false
        )
        switch outcome {
        case let .success(message):
            return MCPPunchResult(
                status: currentStatus(),
                direction: day.nextAction,
                time: DayCore.formatTime(DayCore.minutesSinceMidnight(date)),
                message: message,
                warning: warning
            )
        case let .failure(message):
            throw MCPToolError(message)
        case .sessionExpired:
            throw MCPToolError("The ADP session is expired. Sign in from ADP Master, then retry.")
        case .alreadyPunching:
            throw MCPToolError("A punch is already in progress.")
        }
    }

    // MARK: Settings

    func currentSettings() -> MCPSettingsPayload {
        let settings = state.settings
        return MCPSettingsPayload(
            targetHours: settings.targetHours,
            targetMinutes: settings.targetMinutes,
            lunchMinutes: settings.lunchMinutes,
            lang: settings.lang,
            notifyEnabled: settings.notifyEnabled,
            lunchReminderEnabled: settings.lunchReminderEnabled
        )
    }

    /// Applies the non-nil patch fields and returns the stored settings.
    /// The dispatcher validates ranges and enums.
    func updateSettings(_ patch: MCPSettingsPatch) throws -> MCPSettingsPayload {
        var updated = state.settings
        if let value = patch.targetHours { updated.targetHours = value }
        if let value = patch.targetMinutes { updated.targetMinutes = value }
        if let value = patch.lunchMinutes { updated.lunchMinutes = value }
        if let value = patch.lang { updated.lang = value }
        if let value = patch.notifyEnabled { updated.notifyEnabled = value }
        if let value = patch.lunchReminderEnabled { updated.lunchReminderEnabled = value }
        updated = updated.normalized
        state.settings = updated
        return currentSettings()
    }

    // MARK: Lunch reminder

    func scheduleLunchReminder() async throws -> MCPReminderResult {
        try requireValidSession()
        guard let day = state.day else {
            throw MCPToolError("Today's status is not available. Call refresh first.")
        }
        guard let returnMinute = DayCore.lunchReturnMinutes(
            day,
            lunchMinutes: state.settings.lunchMinutes
        ) else {
            throw MCPToolError("A lunch return reminder does not apply right now.")
        }
        let nowMinute = DayCore.minutesSinceMidnight(Date())
        guard returnMinute > nowMinute else {
            throw MCPToolError("The lunch return time has already passed.")
        }

        let time = DayCore.formatTime(returnMinute)
        if state.lunchReminderAt == returnMinute {
            return MCPReminderResult(
                status: currentStatus(),
                message: "Lunch return reminder scheduled for \(time)."
            )
        }

        let outcome = await state.scheduleLunchReminder(
            at: returnMinute,
            dayKey: day.today,
            automatic: false,
            showDeniedFeedback: true
        )
        switch outcome {
        case .scheduled:
            return MCPReminderResult(
                status: currentStatus(),
                message: "Lunch return reminder scheduled for \(time)."
            )
        case .denied:
            throw MCPToolError(state.strings.reminderDenied)
        case .unavailable:
            throw MCPToolError("Local notifications are unavailable.")
        case .failed:
            throw MCPToolError("Lunch return reminder could not be scheduled.")
        }
    }

    func cancelLunchReminder() throws -> MCPReminderResult {
        state.dismissLunchReminder()
        return MCPReminderResult(
            status: currentStatus(),
            message: "Lunch return reminder cancelled."
        )
    }

    // MARK: Preconditions

    /// Never opens a login window. The error tells the caller what to do.
    private func requireValidSession() throws {
        switch state.sessionState {
        case .valid:
            return
        case .unknown:
            throw MCPToolError("ADP status is not ready. Call refresh first.")
        case .expired:
            throw MCPToolError("The ADP session is expired. Sign in from ADP Master, then retry.")
        case .unavailable:
            throw MCPToolError("ADP is unavailable. Try again later.")
        }
    }
}

// MARK: - Server host

/// Owns the MCP control server for one AppState.
/// It does no work until `setEnabled(true)`.
@MainActor
final class MCPServerHost {

    private let state: AppState
    private var server: MCPControlServer?

    init(state: AppState) {
        self.state = state
    }

    /// Starts or stops the local control server. Idempotent.
    func setEnabled(_ enabled: Bool) {
        if enabled {
            guard server == nil else { return }
            let backend = MCPAppBackendImpl(state: state)
            let dispatcher = MCPDispatcher(backend: backend)
            let controlServer = MCPControlServer(
                socketPath: MCPConfiguration.defaultSocketPath(),
                handler: { line in
                    await dispatcher.handle(line: line)
                }
            )
            do {
                try controlServer.start()
                server = controlServer
                logLine("[mcp] control server started")
            } catch {
                logLine("[mcp] control server failed: \(error.localizedDescription)")
            }
        } else {
            guard let server else { return }
            server.stop()
            self.server = nil
            logLine("[mcp] control server stopped")
        }
    }

    func stop() {
        setEnabled(false)
    }
}
