// MCPModels.swift — payloads and the app backend contract for the MCP core.
//
// The app target maps AppState to `MCPAppBackend`. The dispatcher owns the
// MCP protocol and argument validation. The backend owns AppState effects.

import Foundation

/// A tool-level failure. The dispatcher returns the message as a tool result.
public struct MCPToolError: Error, Equatable, Sendable, LocalizedError {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

/// One punch on the day timeline. `time` is local "HH:MM". `iso` is raw ADP ISO.
public struct MCPEntry: Codable, Equatable, Sendable {
    public let time: String
    public let iso: String

    public init(time: String, iso: String) {
        self.time = time
        self.iso = iso
    }
}

/// Today's computed state for the MCP status payload.
public struct MCPDay: Codable, Equatable, Sendable {
    public let date: String
    public let open: Bool
    public let entries: [MCPEntry]
    public let count: Int
    public let workedMinutes: Int
    public let worked: String
    public let targetMinutes: Int
    public let target: String
    public let remainingMinutes: Int
    public let remaining: String
    public let overtimeMinutes: Int
    public let overtime: String
    public let nextAction: String
    public let endOfDay: String?
    public let suggestedClockOut: String?
    public let lunchDetectedMinutes: Int?
    public let lunchAdjustMinutes: Int
    public let lunchReturnAt: String?
    public let startedBeforeLunch: Bool

    public init(
        date: String,
        open: Bool,
        entries: [MCPEntry],
        count: Int,
        workedMinutes: Int,
        worked: String,
        targetMinutes: Int,
        target: String,
        remainingMinutes: Int,
        remaining: String,
        overtimeMinutes: Int,
        overtime: String,
        nextAction: String,
        endOfDay: String? = nil,
        suggestedClockOut: String? = nil,
        lunchDetectedMinutes: Int? = nil,
        lunchAdjustMinutes: Int,
        lunchReturnAt: String? = nil,
        startedBeforeLunch: Bool
    ) {
        self.date = date
        self.open = open
        self.entries = entries
        self.count = count
        self.workedMinutes = workedMinutes
        self.worked = worked
        self.targetMinutes = targetMinutes
        self.target = target
        self.remainingMinutes = remainingMinutes
        self.remaining = remaining
        self.overtimeMinutes = overtimeMinutes
        self.overtime = overtime
        self.nextAction = nextAction
        self.endOfDay = endOfDay
        self.suggestedClockOut = suggestedClockOut
        self.lunchDetectedMinutes = lunchDetectedMinutes
        self.lunchAdjustMinutes = lunchAdjustMinutes
        self.lunchReturnAt = lunchReturnAt
        self.startedBeforeLunch = startedBeforeLunch
    }
}

/// Current pay period summary. `endDate` is local "YYYY-MM-DD".
public struct MCPPayPeriod: Codable, Equatable, Sendable {
    public let daysRemaining: Int
    public let endDate: String

    public init(daysRemaining: Int, endDate: String) {
        self.daysRemaining = daysRemaining
        self.endDate = endDate
    }
}

/// Signed debit/credit balance. `tone` is "deficit", "balanced" or "surplus".
public struct MCPBalance: Codable, Equatable, Sendable {
    public let minutes: Int
    public let text: String
    public let tone: String

    public init(minutes: Int, text: String, tone: String) {
        self.minutes = minutes
        self.text = text
        self.tone = tone
    }
}

/// Full status snapshot returned by read tools.
public struct MCPStatusPayload: Codable, Equatable, Sendable {
    public let session: String
    public let valid: Bool
    public let httpStatus: Int?
    public let lastSyncAt: String?
    public let lastError: String?
    public let isRefreshing: Bool
    public let isPunching: Bool
    public let day: MCPDay?
    public let payPeriod: MCPPayPeriod?
    public let balance: MCPBalance?
    public let lunchReminderAt: String?

    public init(
        session: String,
        valid: Bool,
        httpStatus: Int? = nil,
        lastSyncAt: String? = nil,
        lastError: String? = nil,
        isRefreshing: Bool,
        isPunching: Bool,
        day: MCPDay? = nil,
        payPeriod: MCPPayPeriod? = nil,
        balance: MCPBalance? = nil,
        lunchReminderAt: String? = nil
    ) {
        self.session = session
        self.valid = valid
        self.httpStatus = httpStatus
        self.lastSyncAt = lastSyncAt
        self.lastError = lastError
        self.isRefreshing = isRefreshing
        self.isPunching = isPunching
        self.day = day
        self.payPeriod = payPeriod
        self.balance = balance
        self.lunchReminderAt = lunchReminderAt
    }
}

/// Result of a successful punch call.
public struct MCPPunchResult: Codable, Equatable, Sendable {
    public let status: MCPStatusPayload
    public let direction: String
    public let time: String
    public let message: String
    public let warning: String?

    public init(
        status: MCPStatusPayload,
        direction: String,
        time: String,
        message: String,
        warning: String? = nil
    ) {
        self.status = status
        self.direction = direction
        self.time = time
        self.message = message
        self.warning = warning
    }
}

/// Current local settings.
public struct MCPSettingsPayload: Codable, Equatable, Sendable {
    public let targetHours: Int
    public let targetMinutes: Int
    public let lunchMinutes: Int
    public let lang: String
    public let notifyEnabled: Bool
    public let lunchReminderEnabled: Bool

    public init(
        targetHours: Int,
        targetMinutes: Int,
        lunchMinutes: Int,
        lang: String,
        notifyEnabled: Bool,
        lunchReminderEnabled: Bool
    ) {
        self.targetHours = targetHours
        self.targetMinutes = targetMinutes
        self.lunchMinutes = lunchMinutes
        self.lang = lang
        self.notifyEnabled = notifyEnabled
        self.lunchReminderEnabled = lunchReminderEnabled
    }
}

/// Partial settings update. A nil field leaves the setting unchanged.
public struct MCPSettingsPatch: Codable, Equatable, Sendable {
    public let targetHours: Int?
    public let targetMinutes: Int?
    public let lunchMinutes: Int?
    public let lang: String?
    public let notifyEnabled: Bool?
    public let lunchReminderEnabled: Bool?

    public init(
        targetHours: Int? = nil,
        targetMinutes: Int? = nil,
        lunchMinutes: Int? = nil,
        lang: String? = nil,
        notifyEnabled: Bool? = nil,
        lunchReminderEnabled: Bool? = nil
    ) {
        self.targetHours = targetHours
        self.targetMinutes = targetMinutes
        self.lunchMinutes = lunchMinutes
        self.lang = lang
        self.notifyEnabled = notifyEnabled
        self.lunchReminderEnabled = lunchReminderEnabled
    }

    /// True when the patch changes at least one setting.
    var hasAnyValue: Bool {
        targetHours != nil || targetMinutes != nil || lunchMinutes != nil || lang != nil
            || notifyEnabled != nil || lunchReminderEnabled != nil
    }
}

/// Result of a lunch reminder schedule or cancel call.
public struct MCPReminderResult: Codable, Equatable, Sendable {
    public let status: MCPStatusPayload
    public let message: String

    public init(status: MCPStatusPayload, message: String) {
        self.status = status
        self.message = message
    }
}

/// App-side adapter for MCP tools. The backend owns preconditions and AppState effects.
@MainActor
public protocol MCPAppBackend: AnyObject {
    var serverVersion: String { get }
    func currentStatus() -> MCPStatusPayload
    func refresh() async throws -> MCPStatusPayload
    func punch(direction: String?, time: String?) async throws -> MCPPunchResult
    func currentSettings() -> MCPSettingsPayload
    func updateSettings(_ patch: MCPSettingsPatch) throws -> MCPSettingsPayload
    func scheduleLunchReminder() async throws -> MCPReminderResult
    func cancelLunchReminder() throws -> MCPReminderResult
}
