# MCP

## Overview

ADP Master includes an optional MCP server. It lets a local MCP client read status, refresh ADP, punch, and change settings.

- Off by default. Enable it in Settings → General → MCP access.
- The GUI app must be running with MCP access enabled. `--mcp` starts only a stdio proxy. It does not launch the GUI app.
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
- Requirements: the GUI app is running, MCP access is enabled in Settings → General → MCP access, and an updated app build is installed and running. Repo root `.mcp.json` uses the installed path. Use the dev path until the new build is deployed.

## Setup

1. Open ADP Master from the menu bar.
2. Open Settings → General.
3. Turn on MCP access.
4. Add the server config to your MCP client.

When MCP access is off, the app creates no socket, listener, queue, timer, or background work. Turning the toggle off stops the server, closes active connections, and removes the socket file. Turning it on starts the server. The toggle does not affect day computation.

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

## Quick check

Use the installed path, or the dev path for an undeployed build. The GUI app must be running with MCP access enabled:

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

- The dev GUI app must already be running with MCP access enabled. Rebuild and run it from Xcode (⌘R).
- `ADP_MASTER_MCP_SOCKET` overrides the socket path for dev and tests. Its parent directory must be a dedicated user-owned directory: the server enforces ownership and chmods it to `0700`. Set the same value for the GUI app and the proxy.
- The socket path limit is 103 UTF-8 bytes. Use the override in a short dedicated user-owned directory when the default path is too long.

## Tools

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
- JSON-RPC errors: `-32700` parse error, `-32600` invalid request, `-32601` method not found, `-32602` invalid params, unknown argument, or type mismatch.
- Proxy failure codes after a valid request:
  - `-32002`: the proxy cannot connect to the app socket. The app is not running or MCP access is off. Used only for socket connect failure.
  - `-32003`: the app socket connected, but no complete response arrived before the proxy read deadline (60 seconds). The request may still be running. Check status before retrying.
  - `-32004`: the app socket connected, but the connection closed without a complete newline-terminated response, or the proxy hit a write failure, read error, or oversized response. The request may have been received. Check status before retrying.
- Never blindly retry `punch` after `-32003` or `-32004`. Call `get_status` first to check whether the punch was recorded.
- Malformed JSON and invalid requests still return `-32700` and `-32600` on proxy failure paths. Notifications get no response on any proxy failure path.
- Notifications get no response. `ping` returns `{}`.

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
| `-32002` with "ADP Master is not available" | The proxy cannot connect to the app socket. The GUI app is not running, or MCP access is off. Open ADP Master, enable Settings → General → MCP access, then retry. |
| `-32002` while the app is running | The proxy socket connect failed because the socket path differs between app and proxy. Check `ADP_MASTER_MCP_SOCKET` on both sides. |
| `-32003` timeout | The app socket connected but did not return a complete response in time. The request may still be running. Check status with `get_status` before retrying. Never blindly retry `punch`. |
| `-32004` connection closed or partial response | The app socket connected but closed or failed before a complete newline-terminated response. The request may have been received. Check status with `get_status` before retrying. Never blindly retry `punch`. |
| Server fails to start | The socket parent is not a user-owned directory, the path exists and is not a socket, or another server is active on the path. Fix the path or stop the other server. |
| Socket path too long | Unix socket paths are limited to 103 UTF-8 bytes. Set `ADP_MASTER_MCP_SOCKET` to a short path in a user-owned directory. |
| Session expired or invalid | The status payload reports session state. MCP cannot log in. Sign in through the app UI, then call `refresh`. |
| `punch` tool error | Check the session, the `direction` against `nextAction`, and `time` format and range. |
| `update_settings` tool error | Pass at least one valid key. Check the documented ranges and values. |
| Punch result says "non confirmé" | ADP did not confirm the punch and reconciliation did not find it. Check ADP before another punch. |
| Overlong line or connection close | One line is limited to 1 MiB. An overlong line returns a `-32700` parse error and closes the connection. Each connection queues at most 8 pending lines. Keep one JSON-RPC message per line. |
| `--mcp` shows no output | The proxy waits for newline-delimited JSON-RPC on stdin. It never shows UI. It returns `-32002`, `-32003`, or `-32004` for requests when the app socket fails. Notifications produce no output. |

## Testing

```bash
cd native-app/ADPCore
swift test
```

- 232 tests: 168 existing + 32 dispatcher + 32 transport.
- Covers protocol negotiation, tool schemas and annotations, argument validation, error split, socket start/stop, stale socket cleanup, permissions, framing limits, and proxy failure codes (`-32002`, `-32003`, `-32004`).

Build the app:

```bash
cd native-app
xcodebuild -project ADPMaster.xcodeproj -scheme ADPMaster -destination 'platform=macOS' build
```

For the proxy smoke test command and expected `initialize` response, see [Quick check](#quick-check).
