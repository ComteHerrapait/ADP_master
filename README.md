# ADP Master

Menu-bar app for **mon.adp.com**: punch in/out in one click, see worked and remaining time, get one reminder when your day is done.

> Unofficial client — not affiliated with or endorsed by ADP. Use at your own risk.

## Install

- macOS 14 or later, Apple Silicon.
- Download the `.dmg` from the [latest release](https://github.com/ComteHerrapait/ADP_master/releases/latest), open it, drag **ADP Master.app** to `/Applications`.
- First launch only — the app is ad-hoc signed and not notarized:

  ```bash
  xattr -dr com.apple.quarantine "/Applications/ADP Master.app"
  ```

- Later versions install themselves: Réglages → À propos → Vérifier (Settings → About → Check).

## Features

- **Menu bar** — remaining time, a glyph that follows your progress, and when ADP was last contacted.
- **Popover** — ring (`3h45` + Restant/Supplémentaire), end-of-day time as the headline with worked/target below, a timeline of the day (worked periods, lunch gap, automatic lunch; hovering a segment shows its length), a split punch button, and the days left in the pay period next to the débit/crédit balance.
- **Punching** — the main button punches at now immediately; the clock segment opens the HH:MM editor, ✕ cancels. A lost response is reconciled against ADP before reporting, so there are no double punches.
- **Reminder** — one end-of-day banner with a short chime, at most once a day; clicking only dismisses it.
- **MCP (opt-in)** — local control server for MCP clients, off by default. Enable Settings → General → MCP access. Clients start a stdio command (`"/Applications/ADP Master.app/Contents/MacOS/ADP Master" --mcp`) and speak JSON-RPC 2.0 over stdin/stdout. The proxy answers `initialize`, `ping` and `tools/list` locally, so the MCP handshake works before the app opens. `tools/call` requires the GUI app running with MCP access enabled and returns a clear `isError` tool result until then. There is no HTTP URL, TCP port, or network endpoint. Exposes status, refresh, punch, settings and lunch reminder tools. Endpoint, client config and tools: [docs/MCP.md#endpoint](docs/MCP.md#endpoint).
- **Settings** — drill-in pages inside the popover (Main → Settings → ADP account), always dark: grouped sections for target and minimum lunch, reminders, language (FR by default, EN or system default), MCP access (off by default), launch at login, an ADP account drill-in row (account id, saved credentials, log out and forget), and an About section (version, self-update check hidden when updates are unavailable). No separate window and no Quit button; the footer has the `Ouvrir mon.adp.com` link and an ellipsis menu with Settings (⌘,) and Quit (⌘Q). Esc or ⌘[ goes back one level.

## Login and privacy

- Sign-in happens on the real ADP page in a `WKWebView`; the window closes itself once the session is established, and the webview is destroyed to keep memory low.
- Saving the password is optional. When saved, it lives only in a login-keychain item (`ADPMaster.ADP`), never synced, never logged, and read only while filling the form.
- Auto-login needs no Touch ID; any failure (wrong password, bot challenge) falls back to a clean manual page.
- Nothing is written to ADP without an explicit click, or an explicit MCP `punch` call while MCP access is enabled. MCP is off by default and exposes no secrets. See [docs/MCP.md](docs/MCP.md).

## Build

```bash
cd native-app
(cd ADPCore && swift test)   # day logic, client, keychain, injection, MCP
./deploy.sh                  # Release build, ad-hoc sign, install to /Applications, relaunch
```

Bump `native-app/App/Info-Release.plist` (`CFBundleVersion`, plus `CFBundleShortVersionString` for a feature) with any app change. Releases are cut by pushing a `v*` tag.

## Documentation

| Doc | Contents |
|---|---|
| [docs/PROTOCOL.md](docs/PROTOCOL.md) | Reverse-engineered ADP API: endpoints, headers, punch payload |
| [docs/BUSINESS-RULES.md](docs/BUSINESS-RULES.md) | Day computation and notification rules — the spec the code follows |
| [docs/MCP.md](docs/MCP.md) | Opt-in MCP server: setup, client config, tools, security, troubleshooting |
| [native-app/README.md](native-app/README.md) | App architecture, file map, testing notes |

## License

MIT — see [LICENSE](LICENSE).
