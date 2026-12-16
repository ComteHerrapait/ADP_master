// MCPDispatcher.swift — pure MCP stdio JSON-RPC dispatcher.
//
// The dispatcher parses one newline-delimited JSON-RPC message and returns one
// response. It owns protocol negotiation, tool schemas, JSON argument types and
// pure value validation. The backend owns AppState effects and preconditions.
//
// Error split:
// - JSON-RPC errors: parse, invalid request, method not found, bad params shape.
// - Tool results with isError: bad ranges, enums, time format, empty patches
//   and backend MCPToolError failures.

import Foundation

/// Tool argument constraints shared by schemas and validators.
enum MCPToolConstraints {
    static let directionValues = ["in", "out"]
    static let languageValues = ["fr", "en", "system"]
    static let hourRange = 0...23
    static let minuteRange = 0...59
    static let targetHoursRange = hourRange
    static let targetMinutesRange = minuteRange
    static let lunchMinutesRange = 0...600
    static let timePattern = "^([01]?[0-9]|2[0-3]):[0-5][0-9]$"

    /// Parses strict ASCII `H:MM` or `HH:MM` from 00:00 to 23:59.
    /// Rejects whitespace, signs and non-ASCII digits.
    static func parseTime(_ text: String) -> Int? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let hoursPart = parts[0]
        let minutesPart = parts[1]
        guard (1...2).contains(hoursPart.count), minutesPart.count == 2,
              hoursPart.allSatisfy(isASCIIDigit), minutesPart.allSatisfy(isASCIIDigit),
              let hours = Int(hoursPart), let minutes = Int(minutesPart),
              hourRange.contains(hours), minuteRange.contains(minutes) else {
            return nil
        }
        return hours * 60 + minutes
    }

    private static func isASCIIDigit(_ character: Character) -> Bool {
        guard let value = character.asciiValue else { return false }
        return value >= 48 && value <= 57
    }
}

@MainActor
public final class MCPDispatcher {

    public nonisolated static let latestProtocolVersion = "2025-06-18"
    public nonisolated static let supportedProtocolVersions = [
        "2024-11-05",
        "2025-03-26",
        "2025-06-18"
    ]

    private let backend: MCPAppBackend

    public init(backend: MCPAppBackend) {
        self.backend = backend
    }

    // MARK: - Public entry

    /// Handles one JSON-RPC message. Returns response bytes without a newline.
    /// Returns nil for notifications.
    public func handle(line: Data) async -> Data? {
        switch MCPJSONRPC.classify(line) {
        case .parseError:
            return MCPJSONRPC.errorData(
                id: NSNull(),
                code: -32700,
                message: MCPJSONRPC.parseErrorMessage
            )
        case let .invalidRequest(id, message):
            return MCPJSONRPC.errorData(id: id, code: -32600, message: message)
        case .notification:
            return nil
        case let .request(id, method, params):
            do {
                let result = try await dispatch(method: method, params: params)
                return MCPJSONRPC.responseData(id: id, result: result)
            } catch let error as RPCError {
                return MCPJSONRPC.errorData(id: id, code: error.code, message: error.message)
            } catch {
                return MCPJSONRPC.errorData(id: id, code: -32603, message: "Internal error")
            }
        }
    }

    // MARK: - Protocol methods

    private struct RPCError: Error {
        let code: Int
        let message: String
    }

    private func dispatch(method: String, params: Any?) async throws -> [String: Any] {
        switch method {
        case "initialize":
            return try initializeResult(params: params)
        case "ping":
            return [:]
        case "tools/list":
            return ["tools": Self.toolDefinitions()]
        case "tools/call":
            return try await callTool(params: params)
        default:
            throw RPCError(code: -32601, message: "Method not found")
        }
    }

    private func initializeResult(params: Any?) throws -> [String: Any] {
        var requested: String?
        if let params {
            guard let dictionary = params as? [String: Any] else {
                throw RPCError(code: -32602, message: "Invalid params: expected an object.")
            }
            if let rawVersion = dictionary["protocolVersion"] {
                guard let version = rawVersion as? String else {
                    throw RPCError(code: -32602, message: "Invalid params: protocolVersion must be a string.")
                }
                requested = version
            }
        }
        let negotiated: String
        if let requested, Self.supportedProtocolVersions.contains(requested) {
            negotiated = requested
        } else {
            negotiated = Self.latestProtocolVersion
        }
        return [
            "protocolVersion": negotiated,
            "capabilities": [
                "tools": ["listChanged": false]
            ],
            "serverInfo": [
                "name": "adp-master",
                "title": "ADP Master",
                "version": backend.serverVersion
            ],
            "instructions": "ADP Master must be running on this Mac with MCP access enabled in Settings. Read tools report local ADP status and settings. Punching writes to ADP. Setting changes apply immediately."
        ]
    }

    // MARK: - tools/call

    private func callTool(params: Any?) async throws -> [String: Any] {
        guard let dictionary = params as? [String: Any] else {
            throw RPCError(code: -32602, message: "Invalid params: expected an object.")
        }
        guard let name = dictionary["name"] as? String else {
            throw RPCError(code: -32602, message: "Invalid params: tool name is required.")
        }
        let arguments: [String: Any]
        if let rawArguments = dictionary["arguments"] {
            guard let parsed = rawArguments as? [String: Any] else {
                throw RPCError(code: -32602, message: "Invalid params: arguments must be an object.")
            }
            arguments = parsed
        } else {
            arguments = [:]
        }

        switch name {
        case "get_status":
            try validateNoArguments(arguments)
            return try encodeToolSuccess(backend.currentStatus())
        case "refresh":
            try validateNoArguments(arguments)
            return try await performTool {
                try await backend.refresh()
            }
        case "punch":
            return try await callPunch(arguments)
        case "get_settings":
            try validateNoArguments(arguments)
            return try encodeToolSuccess(backend.currentSettings())
        case "update_settings":
            return try await callUpdateSettings(arguments)
        case "schedule_lunch_reminder":
            try validateNoArguments(arguments)
            return try await callScheduleLunchReminder()
        case "cancel_lunch_reminder":
            try validateNoArguments(arguments)
            return try await callCancelLunchReminder()
        default:
            throw RPCError(code: -32602, message: "Unknown tool: \(name)")
        }
    }

    /// Runs a throwing backend call. Backend errors become tool results.
    /// Encoding runs outside the catch, so RPCError propagates to `handle`.
    private func performTool<T: Encodable>(_ operation: () async throws -> T) async throws -> [String: Any] {
        let payload: T
        do {
            payload = try await operation()
        } catch let error as MCPToolError {
            return toolError(error.message)
        } catch {
            return toolError(Self.safeMessage(for: error))
        }
        return try encodeToolSuccess(payload)
    }

    private func callPunch(_ arguments: [String: Any]) async throws -> [String: Any] {
        try validateAllowedKeys(arguments, allowed: ["direction", "time"])
        let direction: String? = try optionalString(arguments, "direction")
        let time: String? = try optionalString(arguments, "time")

        if let direction, !MCPToolConstraints.directionValues.contains(direction) {
            let allowed = MCPToolConstraints.directionValues
                .map { "\"\($0)\"" }
                .joined(separator: " or ")
            return toolError("Invalid direction \"\(direction)\". Use \(allowed).")
        }
        if let time, MCPToolConstraints.parseTime(time) == nil {
            return toolError("Invalid time \"\(time)\". Use H:MM or HH:MM from 00:00 to 23:59.")
        }

        return try await performTool {
            try await backend.punch(direction: direction, time: time)
        }
    }

    private func callUpdateSettings(_ arguments: [String: Any]) async throws -> [String: Any] {
        try validateAllowedKeys(arguments, allowed: [
            "targetHours", "targetMinutes", "lunchMinutes", "lang", "notifyEnabled", "lunchReminderEnabled"
        ])
        let targetHours: Int? = try optionalInt(arguments, "targetHours")
        let targetMinutes: Int? = try optionalInt(arguments, "targetMinutes")
        let lunchMinutes: Int? = try optionalInt(arguments, "lunchMinutes")
        let lang: String? = try optionalString(arguments, "lang")
        let notifyEnabled: Bool? = try optionalBool(arguments, "notifyEnabled")
        let lunchReminderEnabled: Bool? = try optionalBool(arguments, "lunchReminderEnabled")

        if let targetHours, !MCPToolConstraints.targetHoursRange.contains(targetHours) {
            let range = MCPToolConstraints.targetHoursRange
            return toolError("targetHours must be between \(range.lowerBound) and \(range.upperBound).")
        }
        if let targetMinutes, !MCPToolConstraints.targetMinutesRange.contains(targetMinutes) {
            let range = MCPToolConstraints.targetMinutesRange
            return toolError("targetMinutes must be between \(range.lowerBound) and \(range.upperBound).")
        }
        if let lunchMinutes, !MCPToolConstraints.lunchMinutesRange.contains(lunchMinutes) {
            let range = MCPToolConstraints.lunchMinutesRange
            return toolError("lunchMinutes must be between \(range.lowerBound) and \(range.upperBound).")
        }
        if let lang, !MCPToolConstraints.languageValues.contains(lang) {
            let allowed = MCPToolConstraints.languageValues.joined(separator: ", ")
            return toolError("lang must be one of: \(allowed).")
        }

        let patch = MCPSettingsPatch(
            targetHours: targetHours,
            targetMinutes: targetMinutes,
            lunchMinutes: lunchMinutes,
            lang: lang,
            notifyEnabled: notifyEnabled,
            lunchReminderEnabled: lunchReminderEnabled
        )
        guard patch.hasAnyValue else {
            return toolError("At least one setting is required.")
        }

        return try await performTool {
            try backend.updateSettings(patch)
        }
    }

    private func callScheduleLunchReminder() async throws -> [String: Any] {
        try await performTool {
            try await backend.scheduleLunchReminder()
        }
    }

    private func callCancelLunchReminder() async throws -> [String: Any] {
        try await performTool {
            try backend.cancelLunchReminder()
        }
    }

    // MARK: - Argument helpers

    private func validateNoArguments(_ arguments: [String: Any]) throws {
        guard let unexpected = arguments.keys.sorted().first else { return }
        throw RPCError(code: -32602, message: "Unknown argument \"\(unexpected)\".")
    }

    private func validateAllowedKeys(_ arguments: [String: Any], allowed: Set<String>) throws {
        if let unexpected = arguments.keys.sorted().first(where: { !allowed.contains($0) }) {
            throw RPCError(code: -32602, message: "Unknown argument \"\(unexpected)\".")
        }
    }

    private func optionalString(_ arguments: [String: Any], _ key: String) throws -> String? {
        guard let raw = arguments[key] else { return nil }
        guard let value = raw as? String else {
            throw RPCError(code: -32602, message: "Invalid type for \"\(key)\": expected a string.")
        }
        return value
    }

    private func optionalInt(_ arguments: [String: Any], _ key: String) throws -> Int? {
        guard let raw = arguments[key] else { return nil }
        guard let number = raw as? NSNumber, MCPJSONRPC.isBoolean(number) == false,
              let value = Self.integerValue(number) else {
            throw RPCError(code: -32602, message: "Invalid type for \"\(key)\": expected an integer.")
        }
        return value
    }

    private func optionalBool(_ arguments: [String: Any], _ key: String) throws -> Bool? {
        guard let raw = arguments[key] else { return nil }
        guard let number = raw as? NSNumber, MCPJSONRPC.isBoolean(number) else {
            throw RPCError(code: -32602, message: "Invalid type for \"\(key)\": expected a boolean.")
        }
        return number.boolValue
    }

    private static func integerValue(_ number: NSNumber) -> Int? {
        let double = number.doubleValue
        guard double.isFinite, double == double.rounded(.towardZero),
              double >= -9_007_199_254_740_992, double <= 9_007_199_254_740_992 else {
            return nil
        }
        return Int(double)
    }

    // MARK: - Encoding

    private func encodeToolSuccess<T: Encodable>(_ payload: T) throws -> [String: Any] {
        let data: Data
        do {
            data = try JSONEncoder().encode(payload)
        } catch {
            throw RPCError(code: -32603, message: "Internal error")
        }
        guard let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              let dictionary = object as? [String: Any] else {
            throw RPCError(code: -32603, message: "Internal error")
        }
        let pretty: Data
        do {
            pretty = try JSONSerialization.data(
                withJSONObject: dictionary,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
        } catch {
            throw RPCError(code: -32603, message: "Internal error")
        }
        let text = String(decoding: pretty, as: UTF8.self)
        return [
            "content": [["type": "text", "text": text]],
            "structuredContent": dictionary,
            "isError": false
        ]
    }

    private func toolError(_ message: String) -> [String: Any] {
        [
            "content": [["type": "text", "text": message]],
            "isError": true
        ]
    }

    private static func safeMessage(for error: Error) -> String {
        let text = error.localizedDescription
        return text.isEmpty ? "Tool call failed." : text
    }

    // MARK: - Tool definitions

    private static func annotations(
        readOnly: Bool,
        destructive: Bool,
        idempotent: Bool,
        openWorld: Bool
    ) -> [String: Any] {
        [
            "readOnlyHint": readOnly,
            "destructiveHint": destructive,
            "idempotentHint": idempotent,
            "openWorldHint": openWorld
        ]
    }

    private static func emptySchema() -> [String: Any] {
        [
            "type": "object",
            "properties": [:],
            "additionalProperties": false
        ]
    }

    private static func toolDefinitions() -> [[String: Any]] {
        let targetHoursRange = MCPToolConstraints.targetHoursRange
        let targetMinutesRange = MCPToolConstraints.targetMinutesRange
        let lunchMinutesRange = MCPToolConstraints.lunchMinutesRange

        let punchSchema: [String: Any] = [
            "type": "object",
            "properties": [
                "direction": [
                    "type": "string",
                    "enum": MCPToolConstraints.directionValues,
                    "description": "Optional punch direction. \"in\" is a clock-in and \"out\" is a clock-out. ADP infers the direction."
                ],
                "time": [
                    "type": "string",
                    "pattern": MCPToolConstraints.timePattern,
                    "description": "Optional local time for today from 00:00 to 23:59. Accepts H:MM or HH:MM with ASCII digits only. Times earlier than the last punch return a warning. Defaults to the current time."
                ]
            ],
            "additionalProperties": false
        ]

        let updateSettingsSchema: [String: Any] = [
            "type": "object",
            "minProperties": 1,
            "properties": [
                "targetHours": [
                    "type": "integer",
                    "minimum": targetHoursRange.lowerBound,
                    "maximum": targetHoursRange.upperBound,
                    "description": "Daily target hours, from \(targetHoursRange.lowerBound) to \(targetHoursRange.upperBound)."
                ],
                "targetMinutes": [
                    "type": "integer",
                    "minimum": targetMinutesRange.lowerBound,
                    "maximum": targetMinutesRange.upperBound,
                    "description": "Daily target minutes, from \(targetMinutesRange.lowerBound) to \(targetMinutesRange.upperBound)."
                ],
                "lunchMinutes": [
                    "type": "integer",
                    "minimum": lunchMinutesRange.lowerBound,
                    "maximum": lunchMinutesRange.upperBound,
                    "description": "Minimum lunch break in minutes, from \(lunchMinutesRange.lowerBound) to \(lunchMinutesRange.upperBound)."
                ],
                "lang": [
                    "type": "string",
                    "enum": MCPToolConstraints.languageValues,
                    "description": "Interface language: \"fr\", \"en\" or \"system\"."
                ],
                "notifyEnabled": [
                    "type": "boolean",
                    "description": "Enable or disable end-of-day notifications."
                ],
                "lunchReminderEnabled": [
                    "type": "boolean",
                    "description": "Enable or disable the automatic lunch return reminder."
                ]
            ],
            "additionalProperties": false
        ]

        return [
            [
                "name": "get_status",
                "title": "Get ADP status",
                "description": "Read the current ADP session state, today's punches and time summary, pay period, balance and lunch reminder time. This tool does not modify ADP or local settings.",
                "inputSchema": emptySchema(),
                "annotations": annotations(readOnly: true, destructive: false, idempotent: true, openWorld: false)
            ],
            [
                "name": "refresh",
                "title": "Refresh ADP status",
                "description": "Fetch fresh data from ADP, update the local cache and return the current status. This may post local notifications. This tool does not modify ADP.",
                "inputSchema": emptySchema(),
                "annotations": annotations(readOnly: false, destructive: false, idempotent: true, openWorld: true)
            ],
            [
                "name": "punch",
                "title": "Punch ADP clock",
                "description": "Punch in or out on ADP now or at a chosen local time today. Times earlier than the last punch return a warning. The call reconciles uncertain results and never retries automatically. This tool writes to ADP.",
                "inputSchema": punchSchema,
                "annotations": annotations(readOnly: false, destructive: false, idempotent: false, openWorld: true)
            ],
            [
                "name": "get_settings",
                "title": "Get ADP Master settings",
                "description": "Read the local ADP Master settings: daily target, lunch duration, language and reminders. This tool does not modify anything.",
                "inputSchema": emptySchema(),
                "annotations": annotations(readOnly: true, destructive: false, idempotent: true, openWorld: false)
            ],
            [
                "name": "update_settings",
                "title": "Update ADP Master settings",
                "description": "Update one or more local ADP Master settings. Changes apply immediately. This tool does not write to ADP.",
                "inputSchema": updateSettingsSchema,
                "annotations": annotations(readOnly: false, destructive: false, idempotent: true, openWorld: false)
            ],
            [
                "name": "schedule_lunch_reminder",
                "title": "Schedule lunch return reminder",
                "description": "Schedule the lunch return reminder for the current lunch clock-out. The app must be clocked out in the lunch window.",
                "inputSchema": emptySchema(),
                "annotations": annotations(readOnly: false, destructive: false, idempotent: true, openWorld: false)
            ],
            [
                "name": "cancel_lunch_reminder",
                "title": "Cancel lunch return reminder",
                "description": "Cancel the pending lunch return reminder.",
                "inputSchema": emptySchema(),
                "annotations": annotations(readOnly: false, destructive: false, idempotent: true, openWorld: false)
            ]
        ]
    }
}
