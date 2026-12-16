// MCPProtocol.swift — static MCP protocol definitions shared by dispatcher and proxy.
//
// The dispatcher and the stdio proxy answer initialize, ping and tools/list
// from this file. Proxy static responses work even when the GUI app is closed.

import Foundation

/// App version read from the main bundle. Falls back to "dev" outside a bundle.
public enum MCPAppInfo {
    public static var version: String {
        let bundle = Bundle.main
        let short = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let build = (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !short.isEmpty, !build.isEmpty else { return "dev" }
        return "\(short) (\(build))"
    }
}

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

/// JSON-RPC protocol error shared by the dispatcher and stdio proxy.
struct MCPProtocolError: Error, Equatable, Sendable {
    let code: Int
    let message: String

    static let methodNotFound = MCPProtocolError(code: -32601, message: "Method not found")
    static let internalError = MCPProtocolError(code: -32603, message: "Internal error")

    static func invalidParams(_ message: String) -> MCPProtocolError {
        MCPProtocolError(code: -32602, message: message)
    }
}

/// Static MCP methods and tool schemas. No app state is needed.
enum MCPStaticProtocol {
    static let latestProtocolVersion = "2025-06-18"
    static let supportedProtocolVersions = [
        "2024-11-05",
        "2025-03-26",
        "2025-06-18"
    ]
    static let instructions = "ADP Master must be running on this Mac with MCP access enabled in Settings. Read tools report local ADP status and settings. Punching writes to ADP. Setting changes apply immediately."

    /// Returns the result for a static method, or nil for tools/call and unknown methods.
    static func result(for method: String, params: Any?, version: String) throws -> [String: Any]? {
        switch method {
        case "initialize":
            return try initializeResult(params: params, version: version)
        case "ping":
            return pingResult()
        case "tools/list":
            return toolsListResult()
        default:
            return nil
        }
    }

    static func initializeResult(params: Any?, version: String) throws -> [String: Any] {
        var requested: String?
        if let params {
            guard let dictionary = params as? [String: Any] else {
                throw MCPProtocolError.invalidParams("Invalid params: expected an object.")
            }
            if let rawVersion = dictionary["protocolVersion"] {
                guard let string = rawVersion as? String else {
                    throw MCPProtocolError.invalidParams("Invalid params: protocolVersion must be a string.")
                }
                requested = string
            }
        }
        let negotiated: String
        if let requested, supportedProtocolVersions.contains(requested) {
            negotiated = requested
        } else {
            negotiated = latestProtocolVersion
        }
        return [
            "protocolVersion": negotiated,
            "capabilities": [
                "tools": ["listChanged": false]
            ],
            "serverInfo": [
                "name": "adp-master",
                "title": "ADP Master",
                "version": version
            ],
            "instructions": instructions
        ]
    }

    static func pingResult() -> [String: Any] {
        [:]
    }

    static func toolsListResult() -> [String: Any] {
        ["tools": toolDefinitions()]
    }

    static func toolErrorResult(_ message: String) -> [String: Any] {
        [
            "content": [["type": "text", "text": message]],
            "isError": true
        ]
    }

    static func annotations(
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

    static func emptySchema() -> [String: Any] {
        [
            "type": "object",
            "properties": [:],
            "additionalProperties": false
        ]
    }

    static func toolDefinitions() -> [[String: Any]] {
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
