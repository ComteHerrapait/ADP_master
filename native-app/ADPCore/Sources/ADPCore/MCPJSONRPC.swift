// MCPJSONRPC.swift — shared JSON-RPC validation, id rules and error encoding.
//
// The dispatcher and the stdio proxy classify incoming lines through this
// helper. Both sides return the same error codes, messages and id values.

import CoreFoundation
import Foundation

enum MCPJSONRPC {

    enum ClassifiedMessage {
        case parseError
        case invalidRequest(id: Any, message: String)
        case notification
        case request(id: Any, method: String, params: Any?)
    }

    static let invalidRequestMessage = "Invalid Request"
    static let parseErrorMessage = "Parse error"
    static let notificationWithIDMessage = "Notification methods must not include an id."

    /// Classifies one JSON-RPC line without executing anything.
    static func classify(_ line: Data) -> ClassifiedMessage {
        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: line, options: [.fragmentsAllowed])
        } catch {
            return .parseError
        }
        guard let object = parsed as? [String: Any] else {
            return .invalidRequest(id: NSNull(), message: invalidRequestMessage)
        }

        let hasID = object.keys.contains("id")
        let rawID = object["id"]
        if hasID && !isValidID(rawID) {
            return .invalidRequest(id: NSNull(), message: invalidRequestMessage)
        }
        let id = responseID(hasID: hasID, rawID: rawID)

        guard let jsonrpc = object["jsonrpc"] as? String, jsonrpc == "2.0",
              let method = object["method"] as? String, !method.isEmpty else {
            return .invalidRequest(id: id, message: invalidRequestMessage)
        }

        if method.hasPrefix("notifications/") {
            if hasID {
                return .invalidRequest(id: id, message: notificationWithIDMessage)
            }
            return .notification
        }
        if !hasID {
            return .notification
        }
        return .request(id: id, method: method, params: object["params"])
    }

    /// True for a JSON boolean number. `NSNumber` bridges booleans to integers.
    static func isBoolean(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    /// Valid JSON-RPC id types: string, number or null.
    static func isValidID(_ value: Any?) -> Bool {
        guard let value else { return false }
        if value is NSNull || value is String { return true }
        if let number = value as? NSNumber, !isBoolean(number) { return true }
        return false
    }

    /// Response id. Invalid or missing ids become null.
    static func responseID(hasID: Bool, rawID: Any?) -> Any {
        guard hasID, isValidID(rawID), let rawID else { return NSNull() }
        return rawID
    }

    static func encode(_ object: [String: Any]) -> Data {
        if let data = try? JSONSerialization.data(
            withJSONObject: object,
            options: [.sortedKeys, .withoutEscapingSlashes]
        ) {
            return data
        }
        return Data("{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32603,\"message\":\"Internal error\"}}".utf8)
    }

    static func responseData(id: Any, result: [String: Any]) -> Data {
        encode([
            "jsonrpc": "2.0",
            "id": id,
            "result": result
        ])
    }

    static func errorData(id: Any, code: Int, message: String) -> Data {
        encode([
            "jsonrpc": "2.0",
            "id": id,
            "error": [
                "code": code,
                "message": message
            ]
        ])
    }

    static func errorLine(id: Any, code: Int, message: String) -> Data {
        var data = errorData(id: id, code: code, message: message)
        data.append(0x0A)
        return data
    }
}
