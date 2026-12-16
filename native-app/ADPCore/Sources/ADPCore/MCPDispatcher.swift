// MCPDispatcher.swift — pure MCP stdio JSON-RPC dispatcher.
//
// The dispatcher parses one newline-delimited JSON-RPC message and returns one
// response. Static protocol methods and tool schemas live in MCPProtocol.swift.
// This file owns tools/call argument validation and backend calls. The backend
// owns AppState effects and preconditions.
//
// Error split:
// - JSON-RPC errors: parse, invalid request, method not found, bad params shape.
// - Tool results with isError: bad ranges, enums, time format, empty patches
//   and backend MCPToolError failures.

import Foundation

@MainActor
public final class MCPDispatcher {

    public nonisolated static let latestProtocolVersion = MCPStaticProtocol.latestProtocolVersion
    public nonisolated static let supportedProtocolVersions = MCPStaticProtocol.supportedProtocolVersions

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
            } catch let error as MCPProtocolError {
                return MCPJSONRPC.errorData(id: id, code: error.code, message: error.message)
            } catch {
                let internalError = MCPProtocolError.internalError
                return MCPJSONRPC.errorData(
                    id: id,
                    code: internalError.code,
                    message: internalError.message
                )
            }
        }
    }

    // MARK: - Protocol methods

    private func dispatch(method: String, params: Any?) async throws -> [String: Any] {
        if let staticResult = try MCPStaticProtocol.result(
            for: method,
            params: params,
            version: backend.serverVersion
        ) {
            return staticResult
        }
        switch method {
        case "tools/call":
            return try await callTool(params: params)
        default:
            throw MCPProtocolError.methodNotFound
        }
    }

    // MARK: - tools/call

    private func callTool(params: Any?) async throws -> [String: Any] {
        guard let dictionary = params as? [String: Any] else {
            throw MCPProtocolError.invalidParams("Invalid params: expected an object.")
        }
        guard let name = dictionary["name"] as? String else {
            throw MCPProtocolError.invalidParams("Invalid params: tool name is required.")
        }
        let arguments: [String: Any]
        if let rawArguments = dictionary["arguments"] {
            guard let parsed = rawArguments as? [String: Any] else {
                throw MCPProtocolError.invalidParams("Invalid params: arguments must be an object.")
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
            throw MCPProtocolError.invalidParams("Unknown tool: \(name)")
        }
    }

    /// Runs a throwing backend call. Backend errors become tool results.
    /// Encoding runs outside the catch, so MCPProtocolError propagates to `handle`.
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
        throw MCPProtocolError.invalidParams("Unknown argument \"\(unexpected)\".")
    }

    private func validateAllowedKeys(_ arguments: [String: Any], allowed: Set<String>) throws {
        if let unexpected = arguments.keys.sorted().first(where: { !allowed.contains($0) }) {
            throw MCPProtocolError.invalidParams("Unknown argument \"\(unexpected)\".")
        }
    }

    private func optionalString(_ arguments: [String: Any], _ key: String) throws -> String? {
        guard let raw = arguments[key] else { return nil }
        guard let value = raw as? String else {
            throw MCPProtocolError.invalidParams("Invalid type for \"\(key)\": expected a string.")
        }
        return value
    }

    private func optionalInt(_ arguments: [String: Any], _ key: String) throws -> Int? {
        guard let raw = arguments[key] else { return nil }
        guard let number = raw as? NSNumber, MCPJSONRPC.isBoolean(number) == false,
              let value = Self.integerValue(number) else {
            throw MCPProtocolError.invalidParams("Invalid type for \"\(key)\": expected an integer.")
        }
        return value
    }

    private func optionalBool(_ arguments: [String: Any], _ key: String) throws -> Bool? {
        guard let raw = arguments[key] else { return nil }
        guard let number = raw as? NSNumber, MCPJSONRPC.isBoolean(number) else {
            throw MCPProtocolError.invalidParams("Invalid type for \"\(key)\": expected a boolean.")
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
            throw MCPProtocolError.internalError
        }
        guard let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              let dictionary = object as? [String: Any] else {
            throw MCPProtocolError.internalError
        }
        let pretty: Data
        do {
            pretty = try JSONSerialization.data(
                withJSONObject: dictionary,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
        } catch {
            throw MCPProtocolError.internalError
        }
        let text = String(decoding: pretty, as: UTF8.self)
        return [
            "content": [["type": "text", "text": text]],
            "structuredContent": dictionary,
            "isError": false
        ]
    }

    private func toolError(_ message: String) -> [String: Any] {
        MCPStaticProtocol.toolErrorResult(message)
    }

    private static func safeMessage(for error: Error) -> String {
        let text = error.localizedDescription
        return text.isEmpty ? "Tool call failed." : text
    }
}
