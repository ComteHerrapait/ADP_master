// Logging.swift — single diagnostic sink for the app (stdout, so `swift run`
// shows it live and the bundled binary shows it in Console).
//
// Hard rule: never pass cookie values, tokens or passwords to this function.

import Foundation

/// Free function so it can also be called from non-main-actor callbacks
/// (UserNotifications completion handlers, network completions).
func logLine(_ message: String) {
    print(message)
    fflush(stdout)
}
