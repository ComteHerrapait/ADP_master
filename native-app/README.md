# ADP Master — native macOS app

Menu-bar-only app: no Dock icon, all UI in a popover opened from the menu bar.
macOS 14+. Install: root `README.md`.

## Architecture

- Shell: AppKit `NSStatusItem` with a borderless `PopoverPanel` (no arrow) hosting the SwiftUI popover in an `NSHostingController`. Settings are drill-in pages inside the same popover: Main → Settings → ADP account. The popover width is fixed at 340 pt. Settings uses the always-dark popover palette.
- Motion: forward navigation slides the new page from the trailing edge; the old page slides toward the leading edge and fades. Back navigation reverses both. The slide is clipped to the popover. Reduce Motion uses a short cross-fade. SwiftUI page heights are bridged to the panel frame height with `NSAnimationContext` and the same `.smooth(duration: 0.35)` duration, without `preferredContentSize` automatic sizing. The top edge stays fixed below the menu bar.
- Logic: local `ADPCore/` Swift package with `DayCore`, `AdpClient`, models, FR/EN strings and theme. Unit-tested.
- MCP: opt-in local control server, off by default. Settings → General → MCP access starts an `AF_UNIX` server at `~/Library/Application Support/ADPMaster/mcp.sock` (socket mode `0600`, directory `0700`). Clients connect by starting the stdio command `"/Applications/ADP Master.app/Contents/MacOS/ADP Master" --mcp`; there is no HTTP/SSE URL or TCP port. `--mcp` runs a newline-delimited JSON-RPC stdio proxy only; it never launches the GUI app. The proxy answers `initialize`, `ping` and `tools/list` locally, so the MCP handshake works before the app opens. `tools/call` requires the GUI app running with MCP access enabled; until then the proxy returns a normal tool result with `isError: true` and a model-readable message. No client reconnect is needed after the app opens. `ADP_MASTER_MCP_SOCKET` overrides the socket path for dev and tests in a user-owned directory. MCP tools never open login UI; punch and reminder calls return typed outcomes. Details: `docs/MCP.md` (`docs/MCP.md#endpoint` for connection details).
- Updates: Sparkle 2 with an EdDSA-signed appcast hosted on GitHub Releases.
- Signing: local ad-hoc, no team, provisioning profile, Apple ID or entitlements. Rebuilds never expire.

## File map

| Path | Role |
|---|---|
| `ADPMaster.xcodeproj` | One target `ADPMaster`, shared scheme (⌘U runs `ADPCoreTests`), Debug/Release, ad-hoc signing. |
| `App/Info-Release.plist` | `LSUIElement`, version, Sparkle keys. Used by Debug and Release. No entitlements file, no sandbox. |
| `ADPCore/` | `Sources/ADPCore/`: `DayCore`, `PayPeriod`, `AdpClient`, models, `Strings`, `Theme`. `Tests/ADPCoreTests/`: 233 unit tests. |
| `ADPCore/Sources/ADPCore/MCPModels.swift` | MCP payload structs and the `MCPAppBackend` protocol. |
| `ADPCore/Sources/ADPCore/MCPProtocol.swift` | Shared static MCP protocol: `initialize`/`ping`/`tools/list` results, 7 tool schemas and annotations, protocol version negotiation (`2024-11-05` to `2025-06-18`), and `MCPAppInfo.version` (`<short> (<build>)`, or `dev`). |
| `ADPCore/Sources/ADPCore/MCPJSONRPC.swift` | Shared JSON-RPC 2.0 line classifier, id rules and error encoding. |
| `ADPCore/Sources/ADPCore/MCPDispatcher.swift` | `tools/call` argument validation, tool result encoding and backend calls; static methods come from `MCPProtocol.swift`. |
| `ADPCore/Sources/ADPCore/MCPTransport.swift` | Exclusive `AF_UNIX` control server, newline framing limits, `ADP_MASTER_MCP_SOCKET` config, and stdio proxy that answers static methods locally and forwards `tools/call` to the app socket (unavailable, timeout and closed-connection failures return `isError: true` tool results). |
| `Sources/ADPMaster/ADPMasterApp.swift` | `@main` `ADPMasterMain` with the `--mcp` stdio proxy branch before AppKit, `ADPMasterApp` SwiftUI app, shared `AppVersion` display helper (delegates to core `MCPAppInfo.version`), and `AppDelegate` owning `AppState`, the `NSStatusItem`, the borderless key-capable `PopoverPanel` and the page router; accessory activation policy, notification delegate, measured menu-bar label, right-click Settings/Quit menu, key monitor (⌘, Settings, ⌘[ and Esc back, Esc close on Main, ⌘W close popover, ⌘Q quit), outside-click close via local and global mouse-down monitors (plus close on app deactivation), panel frame height bridge with `NSAnimationContext`. |
| `Sources/ADPMaster/AppState.swift` | `@MainActor` state: status, day, settings, 30/60 s tick, wake refresh, punch + reconcile, notification rules. |
| `Sources/ADPMaster/LoginFlow.swift` | Transient login window (900×680), cookie hand-off, web-view teardown, auto-fill, manual capture, `[login][diag]` logs. |
| `Sources/ADPMaster/DayTimelineView.swift` | Day timeline (first punch → end of day while open, first → last punch when closed): track geometry, solid/orange/hatched segments, faded projection, clamped captions, hover length capsule, times above (clock-in, break starts, last punch at its position while open / trailing when closed) and durations below, fixed-clock previews. `now` is injected. |
| `Sources/ADPMaster/PopoverHostView.swift` | Popover root: `PopoverPage` routing (`PopoverRouter`), explicit outgoing/incoming slide and fade layers, Reduce Motion cross-fade, page height measurement, `PopoverMotion` tuning (`.smooth(duration: 0.35)`). |
| `Sources/ADPMaster/PopoverView.swift` | Main popover page: status header, save banner, ring hero, day timeline, punch button and inline editor, lunch return row, balance, footer (`Ouvrir mon.adp.com` link + ellipsis menu with Settings and Quit). |
| `Sources/ADPMaster/MCPAppServer.swift` | `MCPAppBackend` adapter over `AppState` (status, refresh, punch, settings, lunch reminder) with typed punch and reminder outcomes, and opt-in control-server lifecycle (`MCPServerHost`). |
| `Sources/ADPMaster/SettingsView.swift` | In-popover Settings page (`SettingsView`: back header, grouped dark sections Work day, Reminders, General with launch at login, language and MCP access toggle, ADP account drill-in row, About with version and update check) and ADP account subpage (`AccountSettingsView`: username, credentials, log out and forget, confirmation alert). |
| `Sources/ADPMaster/AppSettings.swift` | Codable settings with legacy-compatible decode (`mcpEnabled` defaults to false), plus `SettingsStore` (UserDefaults). |
| `Sources/ADPMaster/UpdateController.swift` | Sparkle wrapper and status cases. Inert in DEBUG and keyless builds. |
| `Sources/ADPMaster/Logging.swift` | Single stdout sink. Never receives cookie values. |
| `Resources/EndOfDayChime.caf` | Bundled notification sound. Copied into the app bundle. |
| `artwork/` | `clock-fill.svg` (Phosphor, MIT) and committed `AppIcon.icns`. |
| `scripts/make-icon.swift` | Offline icon generator. Not part of the build. |
| `deploy.sh` | Release build, replace `/Applications/ADP Master.app`, re-register and relaunch. |

## Login flow

- A `WKWebView` loads the real ADP sign-in page, so Akamai BMP sees real WebKit.
- Success means landing at `mon.adp.com/static/redbox` with `EMEASMSESSION`. The window then closes and the web view is destroyed, so the ~1 GB SPA process is gone.
- `URLSession` reuses the shared cookie store. No browser is needed while the app runs.
- The window is visible by default. The *Connexion en arrière-plan* / *Sign in in the background* setting hides it.
- Background sign-in uses a zero-alpha, click-through window and does not activate the app. The window must stay on screen: WebKit suspends rAF and hydration when the page is hidden.
- Auto-login, when a password is stored, fills the form with no user interaction and no biometric prompt, using native value setters, realistic input events and an ~800 ms pre-submit delay. There are no retries.
- The form uses design-system web components (`SDF-INPUT`, `SDF-BUTTON`) with inner inputs in shadow DOM. Scripts target the hosts by id/testid and set `.value`.
- Two page shapes are handled.
  - Username + Next, then an XHR identify, then password + Sign in. The SPA re-renders in place, so the app polls between steps.
  - Password only, when ADP's `adp_user_id` cookie remembers the user. The login then comes from the cached associateOID.
- Any failure reveals the same window, fields cleared, on a plain manual page. `[login][diag]` logs element tags and ids on clicks and Enter, never values.

## Punch flow

- The punch is the only write to ADP. It only runs on a click. Notifications never punch.
- The wide **Pointer** segment punches immediately at now.
- The clock segment opens a one-row editor with an editable HH:MM field, defaulting to now. Invalid input keeps confirm disabled.
- A time earlier than the last punch of the day shows an orange, non-blocking warning. Confirm or Return punches; ✕ or Esc cancels. The editor closes before the punch runs. Esc cancels this editor before it closes the popover or goes back.
- The date is always today, seconds zeroed. No "yesterday" guessing. ADP truncates `entryDateTime` to the minute.
- Success shows a transient `Pointage OK — Entrée à 09:01` and then refreshes.
- On a timeout, the app reconciles against `clock-entries` before reporting. A punch that landed is not retried, so no double punch.

## Day computation

All day math lives in `ADPCore/DayCore` and is unit-tested. Rules, defaults and edge cases: `docs/BUSINESS-RULES.md`. The app only derives views from the same `DayResult`, with no rule changes in the UI.

## Notifications

- UserNotifications. Permission is asked once at launch; denied means a silent no-op for automatic reminders. A manual "Me rappeler" click shows denied feedback.
- End-of-day reminder rules in `docs/BUSINESS-RULES.md` §4. The path never touches cookies, and logs carry no session data.
- Fires when `notifyEnabled` is on, the day is open and `remaining <= 0`.
- Content: 🎯 Objectif atteint — `7h24 travaillées — pointez pour sortir.` Sound: the bundled `EndOfDayChime.caf`.
- Lunch return reminder: optional per lunch clock-out from "Me rappeler" or the `Rappel de reprise` setting. Sound: the bundled `LunchChime.caf`. Settings changes reschedule or cancel it; punch, open day and logout cancel it.
- Evaluated after every successful refresh, at most once per local day for the end-of-day reminder.
- The gate is `notify.target.<YYYY-MM-DD>` in `UserDefaults`. Delete it to retest: `defaults delete dev.delcroix.adpmaster "notify.target.<date>"`.
- No action buttons. A banner click only dismisses it: it never opens ADP and never punches. Banners also show while the app is frontmost.

## Updates

- Sparkle 2 reads `SUFeedURL`: `https://github.com/ComteHerrapait/ADP_master/releases/latest/download/appcast.xml`.
- "Latest" drives that feed. `release.yml` marks a release Latest only when its version is the highest published one, so an out-of-order tag cannot take the feed backwards. A feed that serves an older build reads as "up to date".
- `SUPublicEDKey` verifies the appcast and the download. Automatic checks are on, every 86400 s.
- Installing is always user-confirmed. `SUAutomaticallyUpdate` and `SUAllowsAutomaticUpdates` are deliberately absent.
- The standard Sparkle user driver is used. As `LSUIElement` has no Dock badge, a scheduled check surfaces through Sparkle's own alert.
- The controller is inert in DEBUG builds and when `SUPublicEDKey` is missing or empty. A check from `/Volumes/...` is refused: Sparkle cannot replace a bundle on a read-only volume.
- The About section of the Settings page shows up to date, update available, failed, or "move to Applications". The update row is hidden when the updater is unavailable (DEBUG or keyless builds).
- Installing writes to `/Applications`, so macOS may ask for admin authorization. Sparkle swaps the bundle, then relaunches.
- Ad-hoc signing gives each build a new signature. After a rebuild or an update, macOS may ask for keychain access once: click **Always Allow**.

## Menu bar and popover

- Label: `3h12` or `45m` while time remains, `+6m` / `+1h05` overtime once past target, `OK` at the exact target. Label and glyph keep the adaptive system menu-bar color (white in a dark menu bar), with no custom tint. Debug builds prefix it with `DEV`.
- Glyphs: `clock.fill` while working. `checkmark.circle.fill` within ±15 min of target. `clock.badge.exclamationmark` when overrun by ≥ 15 min. `clock.fill` with `!` on an invalid session.
- Click: a left click toggles the popover; reopening always starts on Main. An outside click closes it. Right-click (or control-click) opens a menu with Settings (⌘,) and Quit (⌘Q). ⌘, opens the popover on Settings. Esc and ⌘[ go back one level. Esc on Main closes the popover (unless the inline punch editor is open). ⌘W closes the popover; the login window keeps system ⌘W. A subpage header is clickable on the whole row and goes back one level.
- Status item width is measured on every update: glyph width + 5 pt gap + attributed title width + 8 pt horizontal padding, rounded up. The image scales proportionally and hugs the title.
- Refresh: 30 s while clocked in, 60 s otherwise, plus on popover open and on wake from sleep.
- Popover: borderless rounded panel (no arrow, 12 pt continuous corners, subtle shadow), fixed 340 pt, always dark. Palette from `docs/designs/punch-assist-revised-popover.html`: card `#1d1d20`, text `#f2f2f4` and `#a9a9b2`, blue `#4f9bff`, green `#34c759`, orange `#f5a524`.
- Contents: status dot, 112 pt ring (`3h45` + Restant, green `Supplémentaire` once done, `Atteint` within ±10 min of the target), end-of-day time as the 22 pt headline with worked/target below.
- Timeline, 8 pt: blue worked pairs and open period to now, faded blue projection from now to the end of day, orange lunch gap with duration, gray other breaks, hatched orange auto-lunch block (the deducted 12:00–`lunchMinutes` slot, anticipated past 12:00 while open, or the minutes missing from a short punched lunch, right after it; "Pause auto" caption only in the no-lunch case); times above the track (clock-in, each break start, last punch at its position while open / trailing once closed), durations below (lunch in orange). Hovering a segment shows its length in a capsule; hovering a top-row time shows the punch direction, its times and the duration when available.
- A full-width 32 pt split button: the wide segment names the next direction (`Pointer · Entrée` or `Pointer · Sortie`) and punches now, the clock segment opens the editor.
- Footer: `Ouvrir mon.adp.com` / `Open mon.adp.com` link with an external-link glyph on the left; ellipsis menu on the right with Settings (⌘,) and Quit (⌘Q). The old footer version and gear are removed.
- Settings page (drill-in inside the popover, always dark, 340 pt, opened from the footer ellipsis menu, right-click menu or ⌘,): grouped sections with small semibold headers — work day (daily target, minimum lunch), reminders, general (launch at login, language FR/EN/system default, MCP access off by default), an ADP account drill-in row, and About (version line `Version <short> (<build>)`, update status and Check button; the update row is hidden when Sparkle is unavailable). Changes apply live. There is no Quit button in Settings.
- ADP account subpage (second drill-in): username, credentials, log out and forget on one row, and the native forget-confirmation alert.
- Credential controls: *Connexion automatique* / *Sign in automatically* (needs a stored password), *Connexion en arrière-plan* / *Sign in in the background* (subtitle: no browser window is shown), *Oublier les identifiants…* / *Forget Saved Credentials…* (native confirmation alert), *Enregistrer le mot de passe maintenant*, *Se déconnecter* / *Log Out*.
- Settings persist as one JSON blob in `UserDefaults` and apply live. Older blobs still load; `mcpEnabled` defaults to `false`. Launch at login uses `SMAppService`, not the settings blob.

## Privacy and security

- The password lives only in a login-keychain item: `kSecClassGenericPassword`, service `ADPMaster.ADP`, account = the ADP login, `kSecAttrSynchronizable = false`.
- It is read only at auto-login injection time and held in memory for one JS call. Never logged.
- No `kSecAttrAccessControl`, no entitlements, no LocalAuthentication. The Login Keychain ACL is the access control.
- Saving is optional and offered after a manual login; *Oublier les identifiants…* deletes the item after a confirmation alert. It is not in Passwords.app, which exposes no read API to third parties.
- Limit: this blocks silent reads by untrusted binaries, not malware already running with your approval.
- Cookie names only are logged after login. The `XSRF-TOKEN` value only fills the `x-xsrf-token` header on POSTs.
- MCP is opt-in and off by default. While disabled there is no socket, listener, queue, timer or background work.
- MCP uses a local same-user `AF_UNIX` socket only (directory `0700`, socket `0600`), with no TCP listener. No password, cookie or keychain value is exposed through MCP.
- Login, logout, saved credentials and launch at login stay UI-only. `punch` is the only ADP write through MCP.
- Nothing is written to ADP except through the popover button and its inline editor, or through the MCP `punch` tool while MCP access is enabled.

## Artwork

- Icon and menu-bar label share one motif: the clock. The menu bar uses the SF Symbol because it must stay template-adaptive; a white-on-blue raster cannot invert.
- `artwork/clock-fill.svg` is Phosphor `clock-fill` (256×256, MIT, phosphoricons.com).
- `scripts/make-icon.swift` renders a blue continuous-corner tile (`cornerRadius = size * 0.225`) and a white glyph at 62%.
- It writes an `.iconset` through SwiftUI `ImageRenderer`, then `iconutil -c icns`. Regenerate with `swift scripts/make-icon.swift`.
- `artwork/AppIcon.icns` is committed with 16 to 1024 px variants. Xcode copies it to `Contents/Resources` and sets `CFBundleIconFile`. The icon only shows from the bundle.
- The script prints `glyph: phosphor-svg` when CoreSVG renders the SVG, or `glyph: sf-symbol` on fallback to `clock.fill`.
- A missing or empty render falls back, so the icon rebuilds offline. The `.iconset` is deleted.

## Build, test, run

```bash
cd native-app
open ADPMaster.xcodeproj       # scheme ADPMaster, destination My Mac, ⌘R
./deploy.sh                    # Release → /Applications/ADP Master.app, relaunched
(cd ADPCore && swift build && swift test)   # 0 warnings, 233 / 233 green
xcodebuild -project ADPMaster.xcodeproj -scheme ADPMaster -destination 'platform=macOS' test   # same 233, or ⌘U
```

- `deploy.sh` builds with DerivedData in `build/DerivedData`.
- It quits the app, replaces the bundle, re-registers it with `lsregister`, then relaunches.
- Check the signature with `codesign -dv "/Applications/ADP Master.app"`: `Signature=adhoc`.
- Quit from the popover footer ellipsis menu (⌘Q) or the menu bar item's right-click menu (Quit). Closing the login window does not quit the app. `open` detaches stdout, so for logs quit the app and run the binary: `"/Applications/ADP Master.app/Contents/MacOS/ADP Master"`.
- The `#Preview` blocks in `PopoverView.swift` and `SettingsView.swift` (Settings and ADP account) use an offline fake `AppState` (`previewState`) and a `PopoverRouter`. Show the canvas with ⌥⌘↩.

## Gotchas

- `[notif] skipped: no bundle identifier`: the binary runs outside a `.app`. Run from the bundle; the `Contents/MacOS/...` path keeps logs. The icon and chime also come from the bundle only.
- Launch at login toggle disabled: `SMAppService.mainApp` needs a bundle id. Install to `/Applications/ADP Master.app` first.
- Approve it in Réglages Système → Général → Ouverture à la connexion if asked. The General section of Settings shows a red line until then.
- The registration survives rebuilds at the same path.
- Keychain prompt after a rebuild: the ad-hoc signature changed. Click **Always Allow** once; the ACL records the new signature.
- Notification not reposted: once-per-day gate. Delete `notify.target.<date>` in `dev.delcroix.adpmaster` defaults.
- App does not start: deployment target is macOS 14.0. Built and tested on arm64.
- `Menu bar icon without a popover`: it is Xcode's SwiftUI previews host, not a Run; the app skips the status item in previews. Use ⌘R.
- `Kill a stuck dev instance`: `pkill -f "DerivedData.*Debug/ADP Master.app"` (the installed Release app is not matched).
- `MCP tools/call` returns `isError: true` with "ADP Master is not running or MCP access is disabled": the GUI app is not running or MCP access is off. Open ADP Master, enable Settings → General → MCP access, then retry. No client reconnect is needed. `--mcp` is a stdio proxy only and never starts the app. Static methods (`initialize`, `ping`, `tools/list`) still work locally while the app is closed.
