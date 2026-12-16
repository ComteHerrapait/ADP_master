# MCP

## Overview

ADP Master includes an optional MCP server. It lets a local MCP client read status, refresh ADP, punch, and change settings.

- Off by default. Enable it in Settings → General → MCP access.
- The proxy answers `initialize`, `ping`, and `tools/list` locally. These static methods work even if the GUI app is closed or MCP access is off. `tools/call` requires the GUI app running with MCP access enabled. `--mcp` starts only a stdio proxy. It does not launch the GUI app.
- Local only. The app listens on an `AF_UNIX` socket. There is no TCP port or network listener.
- Protocol: MCP JSON-RPC 2.0 over stdio. Messages are newline-delimited. Tools only.
- Supported protocol versions: `2024-11-05`, `2025-03-26`, `2025-06-18`. Latest: `2025-06-18`.
- `initialize` echoes a supported requested version. Other values fall back to `2025-06-18`.
- Server name: `adp-master`. Capabilities: `tools` with `listChanged: false`.

## Endpoint

- Transport: MCP stdio. Newline-delimited JSON-RPC 2.0 on stdin and stdout.
- URL: none. There is no HTTP/SSE URL, TCP port, or browser-openable endpoint. The MCP client starts the proxy command and speaks JSON-RPC over stdin and stdout.
- Installed command: `/Applications/ADP Master.app/Contents/MacOS/ADP Master --mcp`
- Dev command: `/path/to/adp_master/native-app/build/DerivedData/Build/Products/Debug/ADP Master.app/Contents/MacOS/ADP Master --mcp`
- Internal local socket path (app to proxy, not a client URL): `~/Library/Application Support/ADPMaster/mcp.sock` (mode `0600`; parent `0700`).
- Requirements: an updated app build is installed. The proxy answers static methods locally, so MCP client initialization succeeds while the GUI app is closed. The GUI app must be running with MCP access enabled in Settings → General → MCP access for `tools/call` only. Repo root `.mcp.json` uses the installed path. Use the dev path until the new build is deployed. After you open the app or enable the toggle, the next `tools/call` works without restarting the client or proxy. No `/mcp reconnect` is needed.

## Setup

1. Open ADP Master from the menu bar.
2. Open Settings → General.
3. Turn on MCP access.
4. Add the server config to your MCP client.

When MCP access is off, the app creates no socket, listener, queue, timer, or background work. Turning the toggle off stops the server, closes active connections, and removes the socket file. Turning it on starts the server. The toggle does not affect day computation.

`initialize`, `ping`, and `tools/list` are answered directly by the proxy and work even if the GUI app is closed or MCP access is off. When the app is unavailable, `tools/call` returns a normal MCP tool result with `isError: true` and a message to open ADP Master and enable MCP access. After you open the app or enable the toggle, the next `tools/call` works without restarting the client or proxy. No `/mcp reconnect` is needed.

Default socket path: `~/Library/Application Support/ADPMaster/mcp.sock`. The parent directory is mode `0700`. The server checks that the parent directory is owned by the current user and applies mode `0700` to it. The socket is mode `0600`.

## Client config

Installed app (root `.mcp.json`):

```json
{
  "mcpServers": {
    "adp-master": {
      "command": "/Applications/ADP Master.app/Contents/MacOS/ADP Master",
      "args": ["--mcp"]
    }
  }
}
```

The path contains spaces. Keep the JSON string exact. The proxy speaks MCP over stdin and stdout. It exits on EOF. It prints no logs. Match this config in your MCP client: use the same `command` and `args` entries.

- The proxy binary still requires the updated app build.
- The GUI app must be running with MCP access enabled for `tools/call` only. Static methods (`initialize`, `ping`, `tools/list`) are answered locally and initialize the client even when the GUI app is closed.
- After the app starts or MCP access is enabled, the next `tools/call` uses the same proxy process. No `/mcp reconnect` is needed.

## Quick check

Use the installed path, or the dev path for an undeployed build. Quick check does not require the GUI app to be running: the proxy answers `initialize` locally. The GUI app must be running with MCP access enabled only for `tools/call`:

```bash
printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}' | "/Applications/ADP Master.app/Contents/MacOS/ADP Master" --mcp
```

Expected response: one newline-terminated JSON-RPC line. The `result` contains `protocolVersion`, `capabilities.tools`, and `serverInfo`:

```json
{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-06-18","capabilities":{"tools":{"listChanged":false}},"serverInfo":{"name":"adp-master","title":"ADP Master","version":"<app version>"},"instructions":"..."}}
```

## Dev config

Use the dev app binary. Replace `/path/to/adp_master` with the repository path. Use `Debug` or `Release` to match the built app.

```json
{
  "mcpServers": {
    "adp-master-dev": {
      "command": "/path/to/adp_master/native-app/build/DerivedData/Build/Products/Debug/ADP Master.app/Contents/MacOS/ADP Master",
      "args": ["--mcp"]
    }
  }
}
```

- The dev proxy answers `initialize`, `ping`, and `tools/list` without the GUI app. Rebuild the app for the updated proxy binary. The dev GUI app must already be running with MCP access enabled for `tools/call`. Rebuild and run it from Xcode (⌘R). Opening the app later works without restarting the MCP client or proxy; no `/mcp reconnect` is needed.
- `ADP_MASTER_MCP_SOCKET` overrides the socket path for dev and tests. Its parent directory must be a dedicated user-owned directory: the server enforces ownership and chmods it to `0700`. Set the same value for the GUI app and the proxy.
- The socket path limit is 103 UTF-8 bytes. Use the override in a short dedicated user-owned directory when the default path is too long.

## Tools

`initialize`, `ping`, and `tools/list` are answered directly by the proxy and work even if the GUI app is closed or MCP access is off. The table lists `tools/call` requests. `tools/call` requires the GUI app running with MCP access enabled. When unavailable, the proxy returns a normal tool result with `isError: true` and a model-readable message to open ADP Master and enable MCP access. After the app opens, the next `tools/call` works without restarting the client or proxy.

All tools set `destructiveHint: false`. No-argument tools reject unexpected arguments with JSON-RPC `-32602`.

| Tool | Annotations | Arguments | Action |
|---|---|---|---|
| `get_status` | read-only, idempotent | none | Returns the cached session state, day summary, pay period, balance, and lunch reminder time. Does not contact ADP. |
| `refresh` | idempotent, open-world | none | Fetches fresh ADP data silently, updates the local cache, and may post local notifications. Waits for an in-flight refresh. Returns an error if the refresh is still busy. Never opens the login window. Reports session state. Does not modify ADP. |
| `punch` | open-world, non-idempotent | optional `direction`, optional `time` | Writes one punch to ADP. Requires a valid session. Times earlier than the last punch return a warning. Reuses app uncertain-punch reconciliation. Never opens the login window. Never auto-retries the POST. |
| `get_settings` | read-only, idempotent | none | Returns local workday, reminder, and language settings. |
| `update_settings` | idempotent | any of `targetHours`, `targetMinutes`, `lunchMinutes`, `lang`, `notifyEnabled`, `lunchReminderEnabled` | Updates the given settings. Requires at least one key. Applies immediately. |
| `schedule_lunch_reminder` | idempotent | none | Schedules the local lunch return notification when applicable and in the future. Never punches. |
| `cancel_lunch_reminder` | idempotent | none | Dismisses and cancels the current lunch return reminder. |

### Argument details

- `punch.direction`: optional `"in"` or `"out"`. Must match the app next action when supplied. ADP infers the direction.
- `punch.time`: optional `H:MM` or `HH:MM`, ASCII digits only, `00:00` to `23:59`. Local time for today. Defaults to now. Times earlier than the last punch return a warning.
- `update_settings.targetHours`: integer `0` to `23`.
- `update_settings.targetMinutes`: integer `0` to `59`.
- `update_settings.lunchMinutes`: integer `0` to `600`.
- `update_settings.lang`: `"fr"`, `"en"`, or `"system"`.
- `update_settings.notifyEnabled`: boolean. Enables end-of-day notifications.
- `update_settings.lunchReminderEnabled`: boolean. Enables the automatic lunch return reminder.
- `schedule_lunch_reminder`: requires a lunch clock-out in the lunch window and a return time in the future. It never punches.

### Results

- Success: `content` contains one pretty-printed JSON text block, `structuredContent` contains the same object, and `isError` is `false`.
- Tool failure: `content` contains a message and `isError` is `true`. This covers bad ranges, bad enums, bad time format, an empty settings patch, invalid punch direction, precondition failures, and backend errors.
- Status payload fields: `session`, `valid`, `httpStatus`, `lastSyncAt`, `lastError`, `isRefreshing`, `isPunching`, `day`, `payPeriod`, `balance`, `lunchReminderAt`.
- `day` fields include worked, target, remaining and overtime durations and minutes, `nextAction`, `entries`, `endOfDay`, `suggestedClockOut`, lunch fields, and `startedBeforeLunch`.
- `refresh` and `punch` return the refreshed status. `punch` also returns `direction`, `time`, `message`, and optional `warning`.
- `update_settings` returns the updated settings. Reminder tools return `status` and `message`.
- JSON-RPC errors: `-32700` parse error, `-32600` invalid request, `-32601` unknown method, `-32602` invalid initialize params, unknown argument, or type mismatch. The proxy answers parse errors, invalid requests, unknown methods, and invalid initialize params locally without an app socket.
- `tools/call` failures return a normal MCP tool result with `isError: true` and a readable text message under `result.content[0].text`. The id is preserved; the response has no JSON-RPC `error`.
  - App unavailable or MCP access off: "ADP Master is not running or MCP access is disabled. Open ADP Master, enable Settings → General → MCP access, then retry."
  - Read timeout (60 seconds): "ADP Master did not answer in time. The request may still be running. Call get_status before retrying."
  - Connection closed, partial response, write failure, or oversized response: "ADP Master closed the connection before the request completed. The request may have been received. Call get_status before retrying."
- Never blindly retry `punch` after a timeout or closed-connection tool error. Call `get_status` first to check whether the punch was recorded.
- Notifications get no response on any path and do not connect to the app socket. `ping` returns `{}` locally.

## Security and privacy

- MCP access is opt-in and off by default. No socket, listener, queue, timer, or background work exists while it is off.
- The transport is a local same-user `AF_UNIX` socket. The server checks that the parent directory is owned by the user and sets it to mode `0700`. The socket is mode `0600`.
- `ADP_MASTER_MCP_SOCKET` must point inside a dedicated user-owned directory because the server chmods the parent directory to `0700`.
- There is no TCP listener and no network port.
- No password, cookie, or keychain value is exposed through MCP. Logs carry no secrets.
- Login, logout, saved credentials, and launch at login are UI-only. MCP has no tools for them.
- `refresh`, `punch`, and the reminder tools never open login UI. `refresh` reports an expired session in status. `punch` and the reminder tools return a tool error. Sign in through the app UI first.
- `punch` is the only ADP write through MCP. It requires a valid session and never retries an uncertain POST automatically.
- `refresh` and `punch` make ADP requests. `get_status` and `get_settings` are local only.
- One server runs per socket. The server refuses an active socket. It removes a stale socket only when it is owned by the same user and is not active.

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `tools/call` returns `isError: true` with "ADP Master is not running or MCP access is disabled" | The GUI app is not running, or MCP access is off. Open ADP Master and enable Settings → General → MCP access. The next `tools/call` works without restarting the client or proxy; no `/mcp reconnect` is needed. |
| `tools/call` returns `isError: true` with "ADP Master did not answer in time" | The app socket accepted the request but did not return a complete response in time. The request may still be running. Check status with `get_status` before retrying. Never blindly retry `punch`. |
| `tools/call` returns `isError: true` with "ADP Master closed the connection before the request completed" | The app socket closed or failed before a complete response arrived. The request may have been received. Check status with `get_status` before retrying. Never blindly retry `punch`. |
| Client initializes while the GUI app is closed | Expected. `initialize`, `ping`, and `tools/list` are answered locally by the proxy. Start the GUI app and enable MCP access before calling tools. |
| JSON-RPC `-32601` unknown method | The proxy supports only `initialize`, `ping`, `tools/list`, and `tools/call`. Check the method name. |
| JSON-RPC `-32602` on `initialize` | Send `params` as an object and `protocolVersion` as a string. |
| Server fails to start | The socket parent is not a user-owned directory, the path exists and is not a socket, or another server is active on the path. Fix the path or stop the other server. |
| Socket path too long | Unix socket paths are limited to 103 UTF-8 bytes. Set `ADP_MASTER_MCP_SOCKET` to a short path in a dedicated user-owned directory. |
| Session expired or invalid | The status payload reports session state. MCP cannot log in. Sign in through the app UI, then call `refresh`. |
| `punch` tool error | Check the session, the `direction` against `nextAction`, and `time` format and range. |
| `update_settings` tool error | Pass at least one valid key. Check the documented ranges and values. |
| Punch result says "non confirmé" | ADP did not confirm the punch and reconciliation did not find it. Check ADP before another punch. |
| Overlong line or connection close | One line is limited to 1 MiB. An overlong line returns a `-32700` parse error and closes the connection. Each connection queues at most 8 pending lines. Keep one JSON-RPC message per line. |
| `--mcp` shows no output | The proxy waits for newline-delimited JSON-RPC on stdin. It never shows UI. Static requests answer locally. `tools/call` failures return a tool result with `isError: true`; notifications produce no output. |

## Testing

```bash
cd native-app/ADPCore
swift test
```

- 233 tests: 168 existing + 32 dispatcher + 33 transport.
- Covers protocol negotiation, shared static proxy responses, tool schemas and annotations, argument validation, error split, tool results for unavailable/timeout/closed app calls, retry after app start, socket start/stop, stale socket cleanup, permissions, and framing limits.

Build the app:

```bash
cd native-app
xcodebuild -project ADPMaster.xcodeproj -scheme ADPMaster -destination 'platform=macOS' build
```

For the proxy smoke test command and expected `initialize` response, see [Quick check](#quick-check).
