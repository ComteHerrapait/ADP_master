// MCPDispatcherTests — protocol, schemas, tool dispatch and validation.

import Foundation
import XCTest
@testable import ADPCore

@MainActor
private final class FakeMCPBackend: MCPAppBackend {
    var serverVersion = "9.9 (42)"

    var status: MCPStatusPayload
    var refreshedStatus: MCPStatusPayload
    var settings: MCPSettingsPayload
    var punchResult: MCPPunchResult
    var reminderResult: MCPReminderResult

    var refreshError: Error?
    var punchError: Error?
    var updateSettingsError: Error?
    var scheduleError: Error?
    var cancelError: Error?

    private(set) var punchCalls: [(direction: String?, time: String?)] = []
    private(set) var updateCalls: [MCPSettingsPatch] = []
    private(set) var refreshCalls = 0
    private(set) var scheduleCalls = 0
    private(set) var cancelCalls = 0

    init(
        status: MCPStatusPayload,
        refreshedStatus: MCPStatusPayload,
        settings: MCPSettingsPayload,
        punchResult: MCPPunchResult,
        reminderResult: MCPReminderResult
    ) {
        self.status = status
        self.refreshedStatus = refreshedStatus
        self.settings = settings
        self.punchResult = punchResult
        self.reminderResult = reminderResult
    }

    func currentStatus() -> MCPStatusPayload {
        status
    }

    func refresh() async throws -> MCPStatusPayload {
        refreshCalls += 1
        if let refreshError { throw refreshError }
        status = refreshedStatus
        return refreshedStatus
    }

    func punch(direction: String?, time: String?) async throws -> MCPPunchResult {
        punchCalls.append((direction: direction, time: time))
        if let punchError { throw punchError }
        return punchResult
    }

    func currentSettings() -> MCPSettingsPayload {
        settings
    }

    func updateSettings(_ patch: MCPSettingsPatch) throws -> MCPSettingsPayload {
        updateCalls.append(patch)
        if let updateSettingsError { throw updateSettingsError }
        settings = MCPSettingsPayload(
            targetHours: patch.targetHours ?? settings.targetHours,
            targetMinutes: patch.targetMinutes ?? settings.targetMinutes,
            lunchMinutes: patch.lunchMinutes ?? settings.lunchMinutes,
            lang: patch.lang ?? settings.lang,
            notifyEnabled: patch.notifyEnabled ?? settings.notifyEnabled,
            lunchReminderEnabled: patch.lunchReminderEnabled ?? settings.lunchReminderEnabled
        )
        return settings
    }

    func scheduleLunchReminder() async throws -> MCPReminderResult {
        scheduleCalls += 1
        if let scheduleError { throw scheduleError }
        return reminderResult
    }

    func cancelLunchReminder() throws -> MCPReminderResult {
        cancelCalls += 1
        if let cancelError { throw cancelError }
        return reminderResult
    }
}

@MainActor
final class MCPDispatcherTests: XCTestCase {

    // MARK: - Fixtures

    private func sampleStatus(session: String = "valid") -> MCPStatusPayload {
        let day = MCPDay(
            date: "2026-12-16",
            open: true,
            entries: [
                MCPEntry(time: "09:00", iso: "2026-12-16T09:00:00+01:00"),
                MCPEntry(time: "12:00", iso: "2026-12-16T12:00:00+01:00")
            ],
            count: 2,
            workedMinutes: 135,
            worked: "2h15",
            targetMinutes: 444,
            target: "7h24",
            remainingMinutes: 309,
            remaining: "5h09",
            overtimeMinutes: 0,
            overtime: "0m",
            nextAction: "in",
            endOfDay: "17:09",
            suggestedClockOut: "17:09",
            lunchDetectedMinutes: 45,
            lunchAdjustMinutes: 0,
            lunchReturnAt: "12:45",
            startedBeforeLunch: true
        )
        return MCPStatusPayload(
            session: session,
            valid: session == "valid",
            httpStatus: 200,
            lastSyncAt: "2026-12-16T12:45:00+01:00",
            lastError: nil,
            isRefreshing: false,
            isPunching: false,
            day: day,
            payPeriod: MCPPayPeriod(daysRemaining: 2, endDate: "2026-12-18"),
            balance: MCPBalance(minutes: 45, text: "+45m", tone: "surplus"),
            lunchReminderAt: "12:45"
        )
    }

    private func sampleSettings() -> MCPSettingsPayload {
        MCPSettingsPayload(
            targetHours: 7,
            targetMinutes: 24,
            lunchMinutes: 45,
            lang: "fr",
            notifyEnabled: true,
            lunchReminderEnabled: false
        )
    }

    private func makeBackend() -> FakeMCPBackend {
        let status = sampleStatus()
        let punchResult = MCPPunchResult(
            status: status,
            direction: "in",
            time: "09:30",
            message: "Clocked in at 09:30.",
            warning: "This time is earlier than the last punch."
        )
        let reminderResult = MCPReminderResult(status: status, message: "Lunch reminder cancelled.")
        return FakeMCPBackend(
            status: status,
            refreshedStatus: sampleStatus(session: "valid"),
            settings: sampleSettings(),
            punchResult: punchResult,
            reminderResult: reminderResult
        )
    }

    // MARK: - JSON helpers

    private func encodeObject(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private func rawRequest(id: Any, method: String, params: Any? = nil) throws -> Data {
        var object: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
        if let params { object["params"] = params }
        return try encodeObject(object)
    }

    private func notification(_ method: String, params: Any? = nil) throws -> Data {
        var object: [String: Any] = ["jsonrpc": "2.0", "method": method]
        if let params { object["params"] = params }
        return try encodeObject(object)
    }

    private func decodeObject(_ data: Data?) throws -> [String: Any] {
        let data = try XCTUnwrap(data)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func decodeDictionary(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func decodePayload<T: Decodable>(_ type: T.Type, from value: Any) throws -> T {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
        return try JSONDecoder().decode(type, from: data)
    }

    private func callTool(
        _ dispatcher: MCPDispatcher,
        _ name: String,
        arguments: Any? = nil,
        id: Any = 1
    ) async throws -> [String: Any] {
        var params: [String: Any] = ["name": name]
        if let arguments {
            params["arguments"] = arguments
        }
        let data = try rawRequest(id: id, method: "tools/call", params: params)
        let response = await dispatcher.handle(line: data)
        return try decodeObject(response)
    }

    private func toolResult(_ response: [String: Any]) throws -> [String: Any] {
        XCTAssertNil(response["error"], "Unexpected JSON-RPC error: \(response)")
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        return result
    }

    private func errorResponse(_ response: [String: Any]) throws -> (code: Int, message: String) {
        XCTAssertNil(response["result"], "Unexpected result: \(response)")
        let error = try XCTUnwrap(response["error"] as? [String: Any])
        let code = try XCTUnwrap(error["code"] as? Int)
        let message = try XCTUnwrap(error["message"] as? String)
        return (code, message)
    }

    private func resultText(_ result: [String: Any]) throws -> String {
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        XCTAssertEqual(content.count, 1)
        XCTAssertEqual(content.first?["type"] as? String, "text")
        return try XCTUnwrap(content.first?["text"] as? String)
    }

    // MARK: - initialize / ping

    func testInitializeEchoesSupportedProtocolVersions() async throws {
        let backend = makeBackend()
        let dispatcher = MCPDispatcher(backend: backend)

        for version in ["2024-11-05", "2025-03-26", "2025-06-18"] {
            let request = try rawRequest(
                id: 1,
                method: "initialize",
                params: [
                    "protocolVersion": version,
                    "capabilities": [:],
                    "clientInfo": ["name": "test", "version": "1"]
                ]
            )
            let response = try decodeObject(await dispatcher.handle(line: request))
            XCTAssertEqual(response["jsonrpc"] as? String, "2.0")
            XCTAssertEqual(response["id"] as? Int, 1)
            let result = try XCTUnwrap(response["result"] as? [String: Any])
            XCTAssertEqual(result["protocolVersion"] as? String, version)

            let capabilities = try XCTUnwrap(result["capabilities"] as? [String: Any])
            let tools = try XCTUnwrap(capabilities["tools"] as? [String: Any])
            XCTAssertEqual(tools["listChanged"] as? Bool, false)

            let serverInfo = try XCTUnwrap(result["serverInfo"] as? [String: Any])
            XCTAssertEqual(serverInfo["name"] as? String, "adp-master")
            XCTAssertEqual(serverInfo["title"] as? String, "ADP Master")
            XCTAssertEqual(serverInfo["version"] as? String, "9.9 (42)")

            let instructions = try XCTUnwrap(result["instructions"] as? String)
            XCTAssertTrue(instructions.contains("ADP Master"))
            XCTAssertTrue(instructions.contains("MCP access enabled"))
            XCTAssertTrue(instructions.contains("Punching writes to ADP"))
        }
    }

    func testInitializeFallsBackToLatestProtocolVersion() async throws {
        let dispatcher = MCPDispatcher(backend: makeBackend())

        let unknown = try rawRequest(
            id: "init",
            method: "initialize",
            params: ["protocolVersion": "1999-01-01"]
        )
        let unknownResponse = try decodeObject(await dispatcher.handle(line: unknown))
        let unknownResult = try XCTUnwrap(unknownResponse["result"] as? [String: Any])
        XCTAssertEqual(unknownResult["protocolVersion"] as? String, MCPDispatcher.latestProtocolVersion)
        XCTAssertEqual(MCPDispatcher.latestProtocolVersion, "2025-06-18")
        XCTAssertEqual(unknownResponse["id"] as? String, "init")

        let missing = try rawRequest(id: 2, method: "initialize", params: [:])
        let missingResponse = try decodeObject(await dispatcher.handle(line: missing))
        let missingResult = try XCTUnwrap(missingResponse["result"] as? [String: Any])
        XCTAssertEqual(missingResult["protocolVersion"] as? String, "2025-06-18")
    }

    func testInitializeRejectsNonStringProtocolVersion() async throws {
        let dispatcher = MCPDispatcher(backend: makeBackend())
        let request = try rawRequest(id: 3, method: "initialize", params: ["protocolVersion": 2025])
        let response = try decodeObject(await dispatcher.handle(line: request))
        let error = try errorResponse(response)
        XCTAssertEqual(error.code, -32602)
        XCTAssertEqual(response["id"] as? Int, 3)
    }

    func testPingReturnsEmptyResult() async throws {
        let dispatcher = MCPDispatcher(backend: makeBackend())
        let request = try rawRequest(id: 7, method: "ping")
        let maybeData = await dispatcher.handle(line: request)
        let data = try XCTUnwrap(maybeData)
        XCTAssertNotEqual(data.last, 0x0A)
        let response = try decodeObject(data)
        XCTAssertEqual(response["jsonrpc"] as? String, "2.0")
        XCTAssertEqual(response["id"] as? Int, 7)
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        XCTAssertTrue(result.isEmpty)
    }

    // MARK: - Notifications

    func testNotificationsReturnNilWithoutCallingBackend() async throws {
        let backend = makeBackend()
        let dispatcher = MCPDispatcher(backend: backend)

        let initialized = try notification("notifications/initialized")
        let cancelled = try notification(
            "notifications/cancelled",
            params: ["requestId": 1, "reason": "test"]
        )
        let notificationPunch = try notification(
            "tools/call",
            params: ["name": "punch", "arguments": ["direction": "in"]]
        )
        let notificationSettings = try notification(
            "tools/call",
            params: ["name": "update_settings", "arguments": ["lang": "en"]]
        )
        let unknownNotification = try notification("some/unknown")

        for line in [initialized, cancelled, notificationPunch, notificationSettings, unknownNotification] {
            let response = await dispatcher.handle(line: line)
            XCTAssertNil(response)
        }

        XCTAssertTrue(backend.punchCalls.isEmpty)
        XCTAssertTrue(backend.updateCalls.isEmpty)
        XCTAssertEqual(backend.refreshCalls, 0)
        XCTAssertEqual(backend.scheduleCalls, 0)
        XCTAssertEqual(backend.cancelCalls, 0)
    }

    func testNotificationMethodWithIDReturnsInvalidRequest() async throws {
        let backend = makeBackend()
        let dispatcher = MCPDispatcher(backend: backend)

        let request = try rawRequest(id: 5, method: "notifications/initialized")
        let response = try decodeObject(await dispatcher.handle(line: request))
        let error = try errorResponse(response)
        XCTAssertEqual(error.code, -32600)
        XCTAssertEqual(error.message, "Notification methods must not include an id.")
        XCTAssertEqual(response["id"] as? Int, 5)

        let nullIDRequest = try encodeObject([
            "jsonrpc": "2.0",
            "id": NSNull(),
            "method": "notifications/cancelled"
        ])
        let nullIDResponse = try decodeObject(await dispatcher.handle(line: nullIDRequest))
        let nullIDError = try errorResponse(nullIDResponse)
        XCTAssertEqual(nullIDError.code, -32600)
        XCTAssertEqual(nullIDError.message, "Notification methods must not include an id.")
        XCTAssertTrue(nullIDResponse["id"] is NSNull)

        XCTAssertTrue(backend.punchCalls.isEmpty)
        XCTAssertEqual(backend.refreshCalls, 0)
    }

    // MARK: - tools/list

    func testToolsListExposesSevenToolsWithSchemasAndAnnotations() async throws {
        let dispatcher = MCPDispatcher(backend: makeBackend())
        let request = try rawRequest(id: 2, method: "tools/list")
        let response = try decodeObject(await dispatcher.handle(line: request))
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        let tools = try XCTUnwrap(result["tools"] as? [[String: Any]])

        XCTAssertEqual(
            tools.compactMap { $0["name"] as? String },
            [
                "get_status",
                "refresh",
                "punch",
                "get_settings",
                "update_settings",
                "schedule_lunch_reminder",
                "cancel_lunch_reminder"
            ]
        )

        var byName: [String: [String: Any]] = [:]
        for tool in tools {
            let name = try XCTUnwrap(tool["name"] as? String)
            byName[name] = tool
            XCTAssertNotNil(tool["title"] as? String, "\(name) title")
            XCTAssertNotNil(tool["description"] as? String, "\(name) description")
            let schema = try XCTUnwrap(tool["inputSchema"] as? [String: Any])
            XCTAssertEqual(schema["type"] as? String, "object")
            XCTAssertNotNil(schema["properties"] as? [String: Any])
            XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
            let annotations = try XCTUnwrap(tool["annotations"] as? [String: Any])
            XCTAssertNotNil(annotations["readOnlyHint"] as? Bool)
            XCTAssertNotNil(annotations["destructiveHint"] as? Bool)
            XCTAssertNotNil(annotations["idempotentHint"] as? Bool)
            XCTAssertNotNil(annotations["openWorldHint"] as? Bool)
        }

        func annotations(_ name: String) throws -> [String: Any] {
            try XCTUnwrap(try XCTUnwrap(byName[name])["annotations"] as? [String: Any])
        }

        XCTAssertEqual(try annotations("get_status")["readOnlyHint"] as? Bool, true)
        XCTAssertEqual(try annotations("get_status")["destructiveHint"] as? Bool, false)
        XCTAssertEqual(try annotations("get_status")["idempotentHint"] as? Bool, true)
        XCTAssertEqual(try annotations("get_status")["openWorldHint"] as? Bool, false)

        XCTAssertEqual(try annotations("refresh")["readOnlyHint"] as? Bool, false)
        XCTAssertEqual(try annotations("refresh")["destructiveHint"] as? Bool, false)
        XCTAssertEqual(try annotations("refresh")["idempotentHint"] as? Bool, true)
        XCTAssertEqual(try annotations("refresh")["openWorldHint"] as? Bool, true)
        let refreshDescription = try XCTUnwrap(byName["refresh"]?["description"] as? String)
        XCTAssertTrue(refreshDescription.contains("local cache"))
        XCTAssertTrue(refreshDescription.contains("notifications"))

        XCTAssertEqual(try annotations("punch")["readOnlyHint"] as? Bool, false)
        XCTAssertEqual(try annotations("punch")["destructiveHint"] as? Bool, false)
        XCTAssertEqual(try annotations("punch")["idempotentHint"] as? Bool, false)
        XCTAssertEqual(try annotations("punch")["openWorldHint"] as? Bool, true)

        XCTAssertEqual(try annotations("get_settings")["readOnlyHint"] as? Bool, true)
        XCTAssertEqual(try annotations("get_settings")["openWorldHint"] as? Bool, false)

        XCTAssertEqual(try annotations("update_settings")["readOnlyHint"] as? Bool, false)
        XCTAssertEqual(try annotations("update_settings")["idempotentHint"] as? Bool, true)
        XCTAssertEqual(try annotations("update_settings")["openWorldHint"] as? Bool, false)

        for name in ["schedule_lunch_reminder", "cancel_lunch_reminder"] {
            XCTAssertEqual(try annotations(name)["readOnlyHint"] as? Bool, false)
            XCTAssertEqual(try annotations(name)["destructiveHint"] as? Bool, false)
            XCTAssertEqual(try annotations(name)["idempotentHint"] as? Bool, true)
            XCTAssertEqual(try annotations(name)["openWorldHint"] as? Bool, false)
        }

        // punch schema.
        let punchSchema = try XCTUnwrap(byName["punch"]?["inputSchema"] as? [String: Any])
        let punchProps = try XCTUnwrap(punchSchema["properties"] as? [String: Any])
        let directionSchema = try XCTUnwrap(punchProps["direction"] as? [String: Any])
        XCTAssertEqual(directionSchema["type"] as? String, "string")
        XCTAssertEqual(directionSchema["enum"] as? [String], ["in", "out"])
        XCTAssertNotNil(directionSchema["description"] as? String)
        let timeSchema = try XCTUnwrap(punchProps["time"] as? [String: Any])
        XCTAssertEqual(timeSchema["type"] as? String, "string")
        XCTAssertNotNil(timeSchema["pattern"] as? String)
        let punchDescription = try XCTUnwrap(byName["punch"]?["description"] as? String)
        XCTAssertTrue(punchDescription.contains("Times earlier than the last punch return a warning."))
        let timeDescription = try XCTUnwrap(timeSchema["description"] as? String)
        XCTAssertTrue(timeDescription.contains("Times earlier than the last punch return a warning."))
        XCTAssertEqual(punchSchema["additionalProperties"] as? Bool, false)

        // update_settings schema.
        let updateSchema = try XCTUnwrap(byName["update_settings"]?["inputSchema"] as? [String: Any])
        XCTAssertEqual(updateSchema["minProperties"] as? Int, 1)
        let updateProps = try XCTUnwrap(updateSchema["properties"] as? [String: Any])
        let targetHours = try XCTUnwrap(updateProps["targetHours"] as? [String: Any])
        XCTAssertEqual(targetHours["type"] as? String, "integer")
        XCTAssertEqual(targetHours["minimum"] as? Int, 0)
        XCTAssertEqual(targetHours["maximum"] as? Int, 23)
        XCTAssertNotNil(targetHours["description"] as? String)
        let targetMinutes = try XCTUnwrap(updateProps["targetMinutes"] as? [String: Any])
        XCTAssertEqual(targetMinutes["minimum"] as? Int, 0)
        XCTAssertEqual(targetMinutes["maximum"] as? Int, 59)
        let lunchMinutes = try XCTUnwrap(updateProps["lunchMinutes"] as? [String: Any])
        XCTAssertEqual(lunchMinutes["minimum"] as? Int, 0)
        XCTAssertEqual(lunchMinutes["maximum"] as? Int, 600)
        let lang = try XCTUnwrap(updateProps["lang"] as? [String: Any])
        XCTAssertEqual(lang["type"] as? String, "string")
        XCTAssertEqual(lang["enum"] as? [String], ["fr", "en", "system"])
        let notifyEnabled = try XCTUnwrap(updateProps["notifyEnabled"] as? [String: Any])
        XCTAssertEqual(notifyEnabled["type"] as? String, "boolean")
        let lunchReminderEnabled = try XCTUnwrap(updateProps["lunchReminderEnabled"] as? [String: Any])
        XCTAssertEqual(lunchReminderEnabled["type"] as? String, "boolean")
        XCTAssertEqual(updateSchema["additionalProperties"] as? Bool, false)
    }

    // MARK: - Read tools

    func testGetStatusReturnsStructuredContentAndSortedPrettyText() async throws {
        let backend = makeBackend()
        let dispatcher = MCPDispatcher(backend: backend)

        let response = try await callTool(dispatcher, "get_status", id: 10)
        let result = try toolResult(response)
        XCTAssertEqual(result["isError"] as? Bool, false)

        let structured = try XCTUnwrap(result["structuredContent"] as? [String: Any])
        let decoded = try decodePayload(MCPStatusPayload.self, from: structured)
        XCTAssertEqual(decoded, backend.status)

        let text = try resultText(result)
        XCTAssertTrue(text.contains("\n"), "text must be pretty-printed")
        let parsedText = try decodeDictionary(Data(text.utf8))
        XCTAssertEqual(
            try JSONSerialization.data(withJSONObject: parsedText, options: [.sortedKeys]) as Data,
            try JSONSerialization.data(withJSONObject: structured, options: [.sortedKeys]) as Data
        )
        // Keys are sorted in the text.
        let dayRange = try XCTUnwrap(text.range(of: "\"day\""))
        let payPeriodRange = try XCTUnwrap(text.range(of: "\"payPeriod\""))
        let sessionRange = try XCTUnwrap(text.range(of: "\"session\""))
        XCTAssertLessThan(dayRange.lowerBound, payPeriodRange.lowerBound)
        XCTAssertLessThan(payPeriodRange.lowerBound, sessionRange.lowerBound)
    }

    func testRefreshCallsBackendAndReturnsRefreshedStatus() async throws {
        let backend = makeBackend()
        backend.refreshedStatus = sampleStatus(session: "expired")
        let dispatcher = MCPDispatcher(backend: backend)

        let response = try await callTool(dispatcher, "refresh")
        let result = try toolResult(response)
        XCTAssertEqual(result["isError"] as? Bool, false)
        let structured = try XCTUnwrap(result["structuredContent"] as? [String: Any])
        let decoded = try decodePayload(MCPStatusPayload.self, from: structured)
        XCTAssertEqual(decoded.session, "expired")
        XCTAssertEqual(decoded, backend.refreshedStatus)
        XCTAssertEqual(backend.refreshCalls, 1)
        XCTAssertEqual(backend.currentStatus(), backend.refreshedStatus)
    }

    func testRefreshBackendErrorBecomesToolError() async throws {
        let backend = makeBackend()
        backend.refreshError = MCPToolError("ADP refresh failed: session expired.")
        let dispatcher = MCPDispatcher(backend: backend)

        let response = try await callTool(dispatcher, "refresh")
        let result = try toolResult(response)
        XCTAssertEqual(result["isError"] as? Bool, true)
        XCTAssertEqual(try resultText(result), "ADP refresh failed: session expired.")
        XCTAssertNil(result["structuredContent"])
        XCTAssertEqual(backend.refreshCalls, 1)
    }

    func testGetSettingsReturnsBackendSettings() async throws {
        let backend = makeBackend()
        let dispatcher = MCPDispatcher(backend: backend)

        let response = try await callTool(dispatcher, "get_settings")
        let result = try toolResult(response)
        XCTAssertEqual(result["isError"] as? Bool, false)
        let structured = try XCTUnwrap(result["structuredContent"] as? [String: Any])
        let decoded = try decodePayload(MCPSettingsPayload.self, from: structured)
        XCTAssertEqual(decoded, backend.settings)
    }

    // MARK: - punch

    func testPunchSuccessForwardsArgumentsAndReturnsResult() async throws {
        let backend = makeBackend()
        let dispatcher = MCPDispatcher(backend: backend)

        let response = try await callTool(
            dispatcher,
            "punch",
            arguments: ["direction": "in", "time": "09:30"]
        )
        let result = try toolResult(response)
        XCTAssertEqual(result["isError"] as? Bool, false)
        let structured = try XCTUnwrap(result["structuredContent"] as? [String: Any])
        let decoded = try decodePayload(MCPPunchResult.self, from: structured)
        XCTAssertEqual(decoded, backend.punchResult)
        XCTAssertEqual(decoded.warning, "This time is earlier than the last punch.")
        XCTAssertEqual(backend.punchCalls.count, 1)
        XCTAssertEqual(backend.punchCalls.first?.direction, "in")
        XCTAssertEqual(backend.punchCalls.first?.time, "09:30")
        let text = try resultText(result)
        XCTAssertEqual(try decodePayload(MCPPunchResult.self, from: try decodeDictionary(Data(text.utf8))), backend.punchResult)
    }

    func testPunchAcceptsHMMAndHHMMAndRawArguments() async throws {
        let backend = makeBackend()
        let dispatcher = MCPDispatcher(backend: backend)

        _ = try await callTool(dispatcher, "punch", arguments: ["direction": "out", "time": "9:05"])
        _ = try await callTool(dispatcher, "punch", arguments: ["time": "23:59"])
        _ = try await callTool(dispatcher, "punch", arguments: ["time": "00:00"])
        _ = try await callTool(dispatcher, "punch", arguments: ["time": "0:00"])
        _ = try await callTool(dispatcher, "punch", arguments: ["direction": "in"])
        _ = try await callTool(dispatcher, "punch")

        XCTAssertEqual(backend.punchCalls.count, 6)
        XCTAssertEqual(backend.punchCalls[0].direction, "out")
        XCTAssertEqual(backend.punchCalls[0].time, "9:05")
        XCTAssertNil(backend.punchCalls[1].direction)
        XCTAssertEqual(backend.punchCalls[1].time, "23:59")
        XCTAssertEqual(backend.punchCalls[2].time, "00:00")
        XCTAssertEqual(backend.punchCalls[3].time, "0:00")
        XCTAssertEqual(backend.punchCalls[4].direction, "in")
        XCTAssertNil(backend.punchCalls[4].time)
        XCTAssertNil(backend.punchCalls[5].direction)
        XCTAssertNil(backend.punchCalls[5].time)
    }

    func testPunchValidationErrorsAreToolErrorsWithoutBackendCall() async throws {
        let backend = makeBackend()
        let dispatcher = MCPDispatcher(backend: backend)

        let cases: [[String: Any]] = [
            ["direction": "sideways"],
            ["direction": ""],
            ["time": "24:00"],
            ["time": "9:60"],
            ["time": "23:60"],
            ["time": "9:5"],
            ["time": "abc"],
            ["time": "-1:00"],
            ["time": ""],
            ["time": "009:05"],
            ["time": " 09:30"],
            ["time": "09:30 "],
            ["time": " 9:05 "],
            ["time": "+9:05"],
            ["time": "09:30\n"],
            ["time": "０９:０５"],
            ["direction": "in", "time": "25:00"]
        ]

        for arguments in cases {
            let response = try await callTool(dispatcher, "punch", arguments: arguments)
            let result = try toolResult(response)
            XCTAssertEqual(result["isError"] as? Bool, true, "arguments: \(arguments)")
            XCTAssertNil(result["structuredContent"])
            let text = try resultText(result)
            XCTAssertFalse(text.isEmpty)
            XCTAssertNil(response["error"])
        }
        XCTAssertTrue(backend.punchCalls.isEmpty)
    }

    func testTimeSchemaPatternMatchesValidator() async throws {
        let dispatcher = MCPDispatcher(backend: makeBackend())
        let request = try rawRequest(id: 1, method: "tools/list")
        let response = try decodeObject(await dispatcher.handle(line: request))
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        let tools = try XCTUnwrap(result["tools"] as? [[String: Any]])
        let punch = try XCTUnwrap(tools.first { $0["name"] as? String == "punch" })
        let schema = try XCTUnwrap(punch["inputSchema"] as? [String: Any])
        let properties = try XCTUnwrap(schema["properties"] as? [String: Any])
        let timeProperty = try XCTUnwrap(properties["time"] as? [String: Any])
        let pattern = try XCTUnwrap(timeProperty["pattern"] as? String)
        let regex = try NSRegularExpression(pattern: pattern)

        let samples = [
            "0:00", "9:05", "09:05", "23:59", "00:00", "19:30",
            "24:00", "9:60", "23:60", "9:5", "009:05", "abc", "",
            " 09:30", "09:30 ", "+9:05", "-9:05", "09:30\n", "０９:０５"
        ]
        for sample in samples {
            let range = NSRange(sample.startIndex..., in: sample)
            let schemaAccepts = regex.firstMatch(in: sample, options: [], range: range)
                .map { $0.range == range } ?? false
            XCTAssertEqual(schemaAccepts, MCPToolConstraints.parseTime(sample) != nil, "sample: \(sample)")
        }
    }

    func testPunchTypeMismatchesAndUnknownArgumentsAreInvalidParams() async throws {
        let backend = makeBackend()
        let dispatcher = MCPDispatcher(backend: backend)

        let argumentsCases: [[String: Any]] = [
            ["direction": 1],
            ["time": 930],
            ["time": true],
            ["direction": NSNull()],
            ["extra": "value"]
        ]

        for arguments in argumentsCases {
            let response = try await callTool(dispatcher, "punch", arguments: arguments)
            let error = try errorResponse(response)
            XCTAssertEqual(error.code, -32602, "arguments: \(arguments)")
            XCTAssertEqual(response["id"] as? Int, 1)
        }
        XCTAssertTrue(backend.punchCalls.isEmpty)
    }

    // MARK: - update_settings

    func testUpdateSettingsForwardsValidPartialPatchAndReturnsSettings() async throws {
        let backend = makeBackend()
        let dispatcher = MCPDispatcher(backend: backend)

        let response = try await callTool(
            dispatcher,
            "update_settings",
            arguments: ["targetHours": 8, "lang": "en", "lunchReminderEnabled": true]
        )
        let result = try toolResult(response)
        XCTAssertEqual(result["isError"] as? Bool, false)
        XCTAssertEqual(
            backend.updateCalls,
            [MCPSettingsPatch(targetHours: 8, lang: "en", lunchReminderEnabled: true)]
        )
        let structured = try XCTUnwrap(result["structuredContent"] as? [String: Any])
        let decoded = try decodePayload(MCPSettingsPayload.self, from: structured)
        XCTAssertEqual(decoded, backend.settings)
        XCTAssertEqual(decoded.targetHours, 8)
        XCTAssertEqual(decoded.targetMinutes, 24)
        XCTAssertEqual(decoded.lang, "en")
        XCTAssertEqual(decoded.lunchReminderEnabled, true)
        XCTAssertEqual(decoded.lunchMinutes, 45)
        XCTAssertEqual(decoded.notifyEnabled, true)
    }

    func testUpdateSettingsAcceptsBoundaryValues() async throws {
        let backend = makeBackend()
        let dispatcher = MCPDispatcher(backend: backend)

        let response = try await callTool(
            dispatcher,
            "update_settings",
            arguments: [
                "targetHours": 23,
                "targetMinutes": 59,
                "lunchMinutes": 600,
                "lang": "system",
                "notifyEnabled": false
            ]
        )
        _ = try toolResult(response)
        XCTAssertEqual(
            backend.updateCalls,
            [MCPSettingsPatch(
                targetHours: 23,
                targetMinutes: 59,
                lunchMinutes: 600,
                lang: "system",
                notifyEnabled: false
            )]
        )

        let zeros = try await callTool(
            dispatcher,
            "update_settings",
            arguments: [
                "targetHours": 0,
                "targetMinutes": 0,
                "lunchMinutes": 0
            ]
        )
        _ = try toolResult(zeros)
        XCTAssertEqual(
            backend.updateCalls.last,
            MCPSettingsPatch(targetHours: 0, targetMinutes: 0, lunchMinutes: 0)
        )
    }

    func testUpdateSettingsSemanticErrorsAreToolErrorsWithoutBackendCall() async throws {
        let backend = makeBackend()
        let dispatcher = MCPDispatcher(backend: backend)

        let cases: [[String: Any]] = [
            ["targetHours": -1],
            ["targetHours": 24],
            ["targetMinutes": -1],
            ["targetMinutes": 60],
            ["lunchMinutes": -1],
            ["lunchMinutes": 601],
            ["lang": "de"],
            ["lang": ""],
            ["targetHours": 24, "lang": "en"]
        ]

        for arguments in cases {
            let response = try await callTool(dispatcher, "update_settings", arguments: arguments)
            let result = try toolResult(response)
            XCTAssertEqual(result["isError"] as? Bool, true, "arguments: \(arguments)")
            XCTAssertNil(result["structuredContent"])
            let text = try resultText(result)
            XCTAssertFalse(text.isEmpty)
        }
        XCTAssertTrue(backend.updateCalls.isEmpty)

        let emptyResponse = try await callTool(dispatcher, "update_settings", arguments: [:])
        let emptyResult = try toolResult(emptyResponse)
        XCTAssertEqual(emptyResult["isError"] as? Bool, true)
        XCTAssertEqual(try resultText(emptyResult), "At least one setting is required.")
        XCTAssertTrue(backend.updateCalls.isEmpty)

        let noArgumentsResponse = try await callTool(dispatcher, "update_settings")
        let noArgumentsResult = try toolResult(noArgumentsResponse)
        XCTAssertEqual(noArgumentsResult["isError"] as? Bool, true)
        XCTAssertEqual(try resultText(noArgumentsResult), "At least one setting is required.")
        XCTAssertTrue(backend.updateCalls.isEmpty)
    }

    func testUpdateSettingsTypeMismatchesAndUnexpectedKeysAreInvalidParams() async throws {
        let backend = makeBackend()
        let dispatcher = MCPDispatcher(backend: backend)

        let cases: [[String: Any]] = [
            ["targetHours": "8"],
            ["targetHours": true],
            ["targetHours": 7.5],
            ["targetMinutes": "30"],
            ["lunchMinutes": false],
            ["lunchMinutes": 45.5],
            ["lang": 1],
            ["notifyEnabled": "true"],
            ["notifyEnabled": 1],
            ["lunchReminderEnabled": 0],
            ["targetHours": 8, "unknown": true]
        ]

        for arguments in cases {
            let response = try await callTool(dispatcher, "update_settings", arguments: arguments)
            let error = try errorResponse(response)
            XCTAssertEqual(error.code, -32602, "arguments: \(arguments)")
        }
        XCTAssertTrue(backend.updateCalls.isEmpty)
    }

    // MARK: - Lunch reminder tools

    func testScheduleAndCancelLunchReminderCallBackend() async throws {
        let backend = makeBackend()
        let dispatcher = MCPDispatcher(backend: backend)

        let scheduleResponse = try await callTool(dispatcher, "schedule_lunch_reminder")
        let scheduleResult = try toolResult(scheduleResponse)
        XCTAssertEqual(scheduleResult["isError"] as? Bool, false)
        let scheduleStructured = try XCTUnwrap(scheduleResult["structuredContent"] as? [String: Any])
        XCTAssertEqual(
            try decodePayload(MCPReminderResult.self, from: scheduleStructured),
            backend.reminderResult
        )
        XCTAssertEqual(backend.scheduleCalls, 1)
        XCTAssertEqual(backend.cancelCalls, 0)
        let scheduleText = try resultText(scheduleResult)
        XCTAssertEqual(
            try decodePayload(MCPReminderResult.self, from: try decodeDictionary(Data(scheduleText.utf8))),
            backend.reminderResult
        )

        let cancelResponse = try await callTool(dispatcher, "cancel_lunch_reminder", id: "cancel")
        let cancelResult = try toolResult(cancelResponse)
        XCTAssertEqual(cancelResult["isError"] as? Bool, false)
        let cancelStructured = try XCTUnwrap(cancelResult["structuredContent"] as? [String: Any])
        XCTAssertEqual(
            try decodePayload(MCPReminderResult.self, from: cancelStructured),
            backend.reminderResult
        )
        XCTAssertEqual(backend.scheduleCalls, 1)
        XCTAssertEqual(backend.cancelCalls, 1)
    }

    // MARK: - Backend errors

    func testBackendToolErrorBecomesToolResult() async throws {
        let backend = makeBackend()
        backend.punchError = MCPToolError("No active ADP session.")
        backend.updateSettingsError = MCPToolError("Settings are read-only right now.")
        backend.scheduleError = MCPToolError("Not clocked out for lunch.")
        backend.cancelError = MCPToolError("No lunch reminder is pending.")
        let dispatcher = MCPDispatcher(backend: backend)

        let punch = try await callTool(dispatcher, "punch", arguments: ["direction": "in"])
        let punchResult = try toolResult(punch)
        XCTAssertEqual(punchResult["isError"] as? Bool, true)
        XCTAssertEqual(try resultText(punchResult), "No active ADP session.")
        XCTAssertNil(punchResult["structuredContent"])
        XCTAssertEqual(backend.punchCalls.count, 1)

        let update = try await callTool(dispatcher, "update_settings", arguments: ["lang": "en"])
        let updateResult = try toolResult(update)
        XCTAssertEqual(updateResult["isError"] as? Bool, true)
        XCTAssertEqual(try resultText(updateResult), "Settings are read-only right now.")
        XCTAssertNil(updateResult["structuredContent"])

        let schedule = try await callTool(dispatcher, "schedule_lunch_reminder")
        let scheduleResult = try toolResult(schedule)
        XCTAssertEqual(scheduleResult["isError"] as? Bool, true)
        XCTAssertEqual(try resultText(scheduleResult), "Not clocked out for lunch.")
        XCTAssertNil(scheduleResult["structuredContent"])

        let cancel = try await callTool(dispatcher, "cancel_lunch_reminder")
        let cancelResult = try toolResult(cancel)
        XCTAssertEqual(cancelResult["isError"] as? Bool, true)
        XCTAssertEqual(try resultText(cancelResult), "No lunch reminder is pending.")
        XCTAssertNil(cancelResult["structuredContent"])
    }

    func testNonToolBackendErrorBecomesToolErrorWithLocalizedMessage() async throws {
        struct BackendFailure: LocalizedError {
            var errorDescription: String? { "Local storage is full." }
        }
        let backend = makeBackend()
        backend.punchError = BackendFailure()
        let dispatcher = MCPDispatcher(backend: backend)
        let response = try await callTool(dispatcher, "punch")
        let result = try toolResult(response)
        XCTAssertEqual(result["isError"] as? Bool, true)
        XCTAssertEqual(try resultText(result), "Local storage is full.")
    }

    // MARK: - Protocol errors

    func testParseErrorReturnsMinus32700WithNullID() async throws {
        let dispatcher = MCPDispatcher(backend: makeBackend())
        for line in [Data("{not json".utf8), Data(), Data("{\"jsonrpc\":".utf8)] {
            let response = try decodeObject(await dispatcher.handle(line: line))
            let error = try errorResponse(response)
            XCTAssertEqual(error.code, -32700)
            XCTAssertEqual(error.message, "Parse error")
            XCTAssertTrue(response["id"] is NSNull)
            XCTAssertEqual(response["jsonrpc"] as? String, "2.0")
        }
    }

    func testInvalidRequestsReturnMinus32600() async throws {
        let dispatcher = MCPDispatcher(backend: makeBackend())
        let lines: [(Data, Any?)] = [
            (Data("[]".utf8), nil),
            (Data("123".utf8), nil),
            (Data("\"text\"".utf8), nil),
            (Data("null".utf8), nil),
            (try encodeObject(["jsonrpc": "1.0", "id": 1, "method": "ping"]), 1),
            (try encodeObject(["id": 2, "method": "ping"]), 2),
            (try encodeObject(["jsonrpc": "2.0", "id": 3]), 3),
            (try encodeObject(["jsonrpc": "2.0", "id": 4, "method": ""]), 4),
            (try encodeObject(["jsonrpc": "2.0", "id": 5, "method": 12]), 5),
            (try encodeObject(["jsonrpc": "2.0", "id": true, "method": "ping"]), nil),
            (try encodeObject(["jsonrpc": "2.0", "id": ["x": 1], "method": "ping"]), nil),
            (try encodeObject(["foo": "bar"]), nil)
        ]

        for (line, expectedID) in lines {
            let response = try decodeObject(await dispatcher.handle(line: line))
            let error = try errorResponse(response)
            XCTAssertEqual(error.code, -32600, "line: \(String(decoding: line, as: UTF8.self))")
            if let expectedID {
                XCTAssertEqual(response["id"] as? Int, expectedID as? Int,
                               "line: \(String(decoding: line, as: UTF8.self))")
            } else {
                XCTAssertTrue(response["id"] is NSNull)
            }
        }

        // A valid id is preserved on an invalid request.
        let badMethod = try encodeObject(["jsonrpc": "2.0", "id": 9, "method": 12])
        let response = try decodeObject(await dispatcher.handle(line: badMethod))
        XCTAssertEqual(try errorResponse(response).code, -32600)
        XCTAssertEqual(response["id"] as? Int, 9)
    }

    func testUnknownMethodReturnsMinus32601() async throws {
        let dispatcher = MCPDispatcher(backend: makeBackend())
        let request = try rawRequest(id: "abc", method: "resources/list")
        let response = try decodeObject(await dispatcher.handle(line: request))
        let error = try errorResponse(response)
        XCTAssertEqual(error.code, -32601)
        XCTAssertEqual(response["id"] as? String, "abc")
    }

    func testToolsCallMalformedParamsReturnMinus32602() async throws {
        let backend = makeBackend()
        let dispatcher = MCPDispatcher(backend: backend)

        let malformedParams: [Any] = [
            "name",
            123,
            [],
            NSNull()
        ]
        for params in malformedParams {
            let request = try rawRequest(id: 1, method: "tools/call", params: params)
            let response = try decodeObject(await dispatcher.handle(line: request))
            XCTAssertEqual(try errorResponse(response).code, -32602, "params: \(params)")
        }

        let missingName = try rawRequest(id: 1, method: "tools/call", params: ["arguments": [:]])
        let missingNameData = await dispatcher.handle(line: missingName)
        XCTAssertEqual(try errorResponse(try decodeObject(missingNameData)).code, -32602)

        let nonStringName = try rawRequest(id: 1, method: "tools/call", params: ["name": 42, "arguments": [:]])
        let nonStringNameData = await dispatcher.handle(line: nonStringName)
        XCTAssertEqual(try errorResponse(try decodeObject(nonStringNameData)).code, -32602)

        let arrayArguments = try rawRequest(id: 1, method: "tools/call", params: ["name": "punch", "arguments": []])
        let arrayArgumentsData = await dispatcher.handle(line: arrayArguments)
        XCTAssertEqual(try errorResponse(try decodeObject(arrayArgumentsData)).code, -32602)

        let stringArguments = try rawRequest(id: 1, method: "tools/call", params: ["name": "punch", "arguments": "in"])
        let stringArgumentsData = await dispatcher.handle(line: stringArguments)
        XCTAssertEqual(try errorResponse(try decodeObject(stringArgumentsData)).code, -32602)

        let nullArguments = try rawRequest(id: 1, method: "tools/call", params: ["name": "punch", "arguments": NSNull()])
        let nullArgumentsData = await dispatcher.handle(line: nullArguments)
        XCTAssertEqual(try errorResponse(try decodeObject(nullArgumentsData)).code, -32602)

        // Missing params entirely.
        let noParams = try rawRequest(id: 1, method: "tools/call")
        let noParamsData = await dispatcher.handle(line: noParams)
        XCTAssertEqual(try errorResponse(try decodeObject(noParamsData)).code, -32602)

        XCTAssertTrue(backend.punchCalls.isEmpty)
    }

    func testUnknownToolReturnsMinus32602() async throws {
        let backend = makeBackend()
        let dispatcher = MCPDispatcher(backend: backend)
        let response = try await callTool(dispatcher, "delete_everything", arguments: [:])
        let error = try errorResponse(response)
        XCTAssertEqual(error.code, -32602)
        XCTAssertEqual(error.message, "Unknown tool: delete_everything")
        XCTAssertTrue(backend.punchCalls.isEmpty)
        XCTAssertTrue(backend.updateCalls.isEmpty)
    }

    func testNoArgumentToolsRejectUnexpectedArguments() async throws {
        let backend = makeBackend()
        let dispatcher = MCPDispatcher(backend: backend)

        for name in [
            "get_status",
            "refresh",
            "get_settings",
            "schedule_lunch_reminder",
            "cancel_lunch_reminder"
        ] {
            let response = try await callTool(dispatcher, name, arguments: ["unexpected": true])
            let error = try errorResponse(response)
            XCTAssertEqual(error.code, -32602, "tool: \(name)")
        }
        XCTAssertEqual(backend.refreshCalls, 0)
        XCTAssertEqual(backend.scheduleCalls, 0)
        XCTAssertEqual(backend.cancelCalls, 0)
    }

    // MARK: - Serialization

    func testResponsesHaveNoTrailingNewline() async throws {
        let dispatcher = MCPDispatcher(backend: makeBackend())
        let ping = try rawRequest(id: 1, method: "ping")
        let maybePingData = await dispatcher.handle(line: ping)
        let pingData = try XCTUnwrap(maybePingData)
        XCTAssertNotEqual(pingData.last, 0x0A)

        let status = try await callTool(dispatcher, "get_status")
        let statusData = try JSONSerialization.data(withJSONObject: status, options: [.sortedKeys])
        XCTAssertNotEqual(statusData.last, 0x0A)

        let bad = Data("{".utf8)
        let maybeBadData = await dispatcher.handle(line: bad)
        let badData = try XCTUnwrap(maybeBadData)
        XCTAssertNotEqual(badData.last, 0x0A)
    }

    func testToolErrorResultContainsOnlyContentAndIsError() async throws {
        let dispatcher = MCPDispatcher(backend: makeBackend())
        let response = try await callTool(dispatcher, "punch", arguments: ["direction": "bad"])
        let result = try toolResult(response)
        XCTAssertEqual(Set(result.keys), ["content", "isError"])
        XCTAssertEqual(result["isError"] as? Bool, true)
    }

    func testToolSuccessResultContainsContentStructuredContentAndIsError() async throws {
        let dispatcher = MCPDispatcher(backend: makeBackend())
        let response = try await callTool(dispatcher, "get_settings")
        let result = try toolResult(response)
        XCTAssertEqual(Set(result.keys), ["content", "structuredContent", "isError"])
        XCTAssertEqual(result["isError"] as? Bool, false)
        XCTAssertNotNil(result["structuredContent"] as? [String: Any])
    }
}
