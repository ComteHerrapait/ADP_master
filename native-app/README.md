# ADP Master — native macOS app

Xcode project `ADPMaster.xcodeproj` (one target `ADPMaster`, shared scheme
`ADPMaster`, local ad-hoc signing), with `ADPCore` kept as a **local Swift
package** in `ADPCore/` that owns the unit tests (`cd ADPCore && swift test`,
or ⌘U on scheme `ADPMaster`).
macOS 14+. The app is a **menu-bar-only app** (`LSUIElement`, no Dock icon): the
whole UI is a popover opened from the menu bar (settings live inline in it).

M1 (login PoC) and M2 (`ADPCore`: port of the validated day-computation logic — see `docs/BUSINESS-RULES.md` — + API client) are
done; M3 added the real UX: menu-bar remaining time, one-click punch, today's
punches, lunch info, FR/EN settings (FR default). M4 adds the two UserNotifications
alerts (same rules as the Chrome extension; no action buttons, a banner click
opens ADP) and launch at login. Punching goes through the popover's inline editor with
an editable HH:MM, so a forgotten/early/late punch can be corrected. P1 adds the
popover visualizations (progress bar + day timeline) and refresh tuning (30 s
while clocked in, refresh on wake from sleep).

**Roadmap:** milestones M1–M4 and P1 are done. Open ideas (not committed):
Developer ID signing/notarization.

## Run

```bash
cd native-app
```

**Xcode (GUI):** open `ADPMaster.xcodeproj`, scheme **ADPMaster**, destination
**My Mac**, then ⌘R. Debug and Release both build the menu-bar app (see
**Previews** for offline UI work).

**Script (wrapper over `xcodebuild`, Release only):**

```bash
./deploy.sh              # Release → /Applications/ADP Master.app (menu-bar app)
```

The script builds through the project (DerivedData in `build/DerivedData`),
quits the running app, replaces `/Applications/ADP Master.app` with the build
product and relaunches it.

Quit from the popover footer (power button) — closing the login window does not
quit the app.

`open` detaches stdout, and the app logs to **stdout**, so the diagnostic logs
only reach a terminal when you run the binary directly (quit the app first):

```bash
"/Applications/ADP Master.app/Contents/MacOS/adp-master"
```

> **Run from the `.app` bundle for M4 features.** The bundle identifier comes from
> the `.app` bundle (`CFBundleIdentifier`), so UserNotifications and `SMAppService`
> (launch at login) work as soon as the app is run from its bundle — including
> the `Contents/MacOS/adp-master` line above, which is the log-capture path.
> Running a binary that lives outside any `.app` bundle is what loses both
> (`[notif] skipped: no bundle identifier`).

### Signing and the keychain vault

Signing is **local ad-hoc signing** ("Sign to Run Locally"): `CODE_SIGN_IDENTITY =
"-"`, `CODE_SIGN_STYLE = Manual`, no `DEVELOPMENT_TEAM`, no provisioning profile
and no Apple ID. There is no `Contents/embedded.provisionprofile`, and the bundle
never expires — rebuilds keep working indefinitely. `./deploy.sh` just builds
Release and installs the product to `/Applications/ADP Master.app`.

This is enough because the app carries **no restricted entitlements** (no App
Group, no keychain access group, no extension target): the menu bar item,
`WKWebView` login, UserNotifications and `SMAppService` all work from an ad-hoc
signed bundle in `/Applications`.

The saved-password vault is a **standard macOS login-keychain item**
(`kSecClassGenericPassword`, service `ADPMaster.ADP`, account = the ADP login):
no entitlements involved, so there is no `errSecMissingEntitlement` failure mode.
It is marked `kSecAttrSynchronizable = false` (never iCloud-synced),
has no `kSecAttrAccessControl` and no LocalAuthentication — the zero-input design
is unchanged. The **Login Keychain ACL is the access control**: after a rebuild
the ad-hoc signature changes, so macOS may show its standard *"… wants to use your
confidential information"* prompt once — click **Always Allow**. The previous
data-protection item is not readable under the new signing, so the first run after
this change starts with an empty vault: save the password once again (Réglages →
*Enregistrer le mot de passe maintenant*).

## Previews

Open `PopoverView.swift` or `ADPMasterApp.swift` in Xcode and show the canvas
(⌥⌘↩). The `#Preview` blocks use a fake offline `AppState` (`previewState`).

## Testing M4

```bash
cd native-app
./deploy.sh && osascript -e 'quit app "ADP Master"' && "/Applications/ADP Master.app/Contents/MacOS/adp-master"
```

macOS shows the notification permission prompt on first launch (logs:
`[notif] authorization granted: true|false`).

- **Target reached (🎯)** — fires when the day is *open* and `remaining <= 0`.
  Fastest check: Settings → daily target = `0h 00m` while clocked in; the next
  60 s tick (or the popover opening) posts the notification once. Click
  **Pointer** to punch out from the banner — the popover's status then updates
  on the following tick, and the log shows `[notif] action: PUNCH` then
  `[app] punch → ok: true`. The notification is not repeated that day (key
  `notify.target.<YYYY-MM-DD>`, delete it with
  `defaults delete com.legallais.adpmaster "notify.target.<date>"` to retest).
- **Lunch reminder (🍽️)** — fires only 30 min after the lunch window end
  (default 14:15 → 14:45), and only if the day is still clocked in with *no*
  detected break, having started before the window. Fastest check: set the lunch
  window to a range that ended more than 30 min ago (e.g. `08:00–08:30` while
  clocked in since before 08:00) and wait for a tick; gate key
  `notify.lunch.<YYYY-MM-DD>`.
- **Launch at login** — run from the bundle, Settings → "Lancer au démarrage".
  First activation may require approval in Réglages Système → Général →
  Ouverture à la connexion; Settings shows a red line until it is granted.
  Unchecking removes the item (`SMAppService.mainApp.unregister()`).

## Artwork

The app's branding is a single motif, the **clock**: the app icon (Phosphor
"clock-fill" on a blue rounded-rect tile) and the menu bar label's SF Symbol
`clock.fill` are the same shape. The app name is unchanged ("ADP Master").

| Path | Role |
|---|---|
| `artwork/clock-fill.svg` | Phosphor `clock-fill` source (256×256), from `https://raw.githubusercontent.com/phosphor-icons/core/main/assets/fill/clock-fill.svg`. **Phosphor Icons, MIT License — https://phosphoricons.com**. |
| `scripts/make-icon.swift` | Regenerates the icon: blue continuous-corner tile (`cornerRadius = size * 0.225`) + white glyph at 62% of the tile, rendered with SwiftUI `ImageRenderer` into an `.iconset`, then `iconutil -c icns`. |
| `artwork/AppIcon.icns` | Committed output (16 → 1024 px variants). The Xcode project copies it into `Contents/Resources/AppIcon.icns` and declares `CFBundleIconFile` — the icon only shows from the `.app` bundle. |

```bash
cd native-app
swift scripts/make-icon.swift   # rewrite artwork/AppIcon.icns, prints glyph source + sizes
```

The script prints `glyph: phosphor-svg` when the SVG rendered through CoreSVG
(macOS 11+ `NSImage(contentsOf:)`) and `glyph: sf-symbol` when it fell back to
`clock.fill` — the fallback covers a missing/unreadable SVG or a render with no
visible pixels, so the icon can always be rebuilt offline. The `.iconset` is an
intermediate and is deleted at the end; only the `.icns` and the `.svg` are
committed.

The menu bar item uses the SF Symbol rather than the bitmap on purpose: menu bar
images must be template-adaptive (light/dark menu bar, highlighted state), which
a fixed white-on-blue raster cannot do.

## What it does

- **Menu bar label** mirrors the Chrome extension badge next to a small
  status glyph (first-text-baseline aligned): `clock.fill` while grinding,
  `checkmark.circle.fill` within ±15 min of the target, `clock.badge.exclamationmark`
  once the target is overrun by ≥ 15 min, `clock.fill` with `!` when the session is
  invalid; the text is `3h12` / `45m` while time remains, `OK` when the target is reached.
  It refreshes every 30 s while clocked in (60 s otherwise) and whenever the
  popover opens or the Mac wakes from sleep.
- **Popover** (~340 pt, **always dark** — fixed palette from
  `docs/designs/punch-assist-revised-popover.html`, card `#1d1d20`, text
  `#f2f2f4`/`#a9a9b2`, blue `#4f9bff`, green `#34c759`, orange `#f5a524`):
  status dot (Prêt / Session expirée) + Synchro, a **112 pt ring** whose center
  carries the signed figure (`-7h 24m` while work remains, green `+0h 10m`
  over-time once done) next to the worked-time hero (`7h 34m`, `sur 7h 24m de
  cible`, `Fin de journée : 18:08`), a thin **day timeline** (8 pt: blue worked
  pairs/open period, orange detected lunch gap with its duration, gray other
  breaks, hatched indigo "Pause auto" auto-lunch block, `HH:MM · maintenant` at
  the right end), today's punches (open by default, in/out arrows, per-row pair
  or break durations), a full-width 44 pt **Pointer / Punch** button with the
  `Prochain pointage : Entrée` direction line under it, the lunch line and the
  **Débit crédit** balance row. The settings section and punch-time editor are
  unchanged. All visualizations are derived views of the same `DayResult` — no
  business rule changes.
- **Inline punch editor** (in the popover, the only manual punch path):
  clicking **Pointer** no longer punches immediately — it swaps the button for a
  one-row editor with an editable **HH:MM** field defaulting to now (local).
  Invalid input keeps the confirm button disabled; a time earlier than the last
  punch of the day shows an orange, non-blocking warning glyph (`Horaire
  antérieur au dernier pointage.` as its tooltip). **Pointer** (or Return)
  confirms, ✕ (or Esc) cancels. The editor closes *before* the punch runs. The
  date is always today (seconds zeroed) — no "yesterday" guessing; ADP stores
  the sent `entryDateTime` truncated to the minute.
- **Punch** is the only write to ADP and only runs on click (the popover button,
  via the inline editor; notifications never punch). Success shows a
  transient `Pointage OK — Entrée à 09:01` then refreshes. On a lost response
  (timeout) it reconciles against `clock-entries` before reporting anything, so a
  punch that landed anyway is not retried (double-punch protection, same rule as
  `background.js`).
- **Login window is transient.** A `WKWebView` loads the real ADP sign-in page
  (Akamai BMP runs in real WebKit); on landing at `mon.adp.com/static/redbox`
  with `EMEASMSESSION` present, the window closes and the web view is destroyed —
  its WebContent process (the ~1 GB SPA) is gone. `URLSession` then uses the
  shared cookie store: no browser needed while the app runs. If a credential is
  saved in the app's Keychain vault, the page is auto-filled **with no user
  interaction at all** (zero-input: no biometric prompt). The form controls are
  design-system **web components** (`SDF-INPUT` / `SDF-BUTTON`, inner inputs in
  shadow DOM), so the scripts target the hosts by id/testid and read/write their
  `.value`. Two page shapes are handled: the two-screen flow (username + Next,
  XHR identify, then password + Sign in — SPA state, no navigation, so the app
  polls between steps) and the **password-only first screen** when ADP's
  `adp_user_id` "remember user ID" cookie skips the username step (the login then
  comes from the app's cached associateOID). Visible by default, headless via a
  settings toggle; background mode orders a zero-alpha, click-through window
  **without activating the app** — WebKit suspends rAF and web-component
  hydration while the page is not visible, so the window must be on screen. Any
  failure reveals that same window, fields cleared, on a plain manual page. The
  capture listener logs `[login][diag]` lines (element tags/ids only, never
  values) on every click/Enter to diagnose matching failures live.
- **Settings** now live **inline in the popover** (collapsed "Réglages"
  disclosure above the footer — there is no separate Settings window): daily
  target (h + min, shows `7h 24m`), minimum lunch, lunch window (`HH:MM`,
  rejected when the end is not after the start), language FR/EN, notifications
  (both live since M4), launch at login, and the saved-credential controls:
  *Connexion automatique* (enabled only while a password is stored), *Sans
  fenêtre (headless)*, *Oublier les identifiants*, *Enregistrer le mot de passe
  maintenant* (opens the login window on demand) and *Se déconnecter*. The app
  version (`Version 1.0 (build)`, read from the bundle) is the last line of the
  section. After a successful manual login a banner offers *Enregistrer le mot
  de passe ?*; saving switches auto sign-in on.
  Stored as one JSON blob in `UserDefaults` and applied live (a blob written by an
  older version still loads: `launchAtLogin` defaults to `false`).
- **Notifications** (UserNotifications, permission asked once at launch; denied =
  silent no-op). Same rules as the validated extension v1 (`docs/BUSINESS-RULES.md` §4),
  evaluated after every successful refresh, **max once per day** per kind
  (`notify.target.<date>` / `notify.lunch.<date>` in `UserDefaults`):

  | Kind | Condition | Content | Actions |
  |---|---|---|---|
  | Target reached | `notifyEnabled` && clocked in (`day.open`) && `remaining <= 0` | 🎯 Objectif atteint — `7h 24m travaillées — pointez pour sortir.` | — |
  | Lunch reminder | `lunchReminderEnabled` && no break detected (`lunchDetected == nil`) && clocked in since before the window (`startedBeforeLunch`) && now ≥ window end + 30 min | 🍽️ Pause déjeuner — `Toujours pointé(e) en entrée — pensez à pointer la pause.` | — |

  Notifications have no action buttons and never punch: clicking the banner
  opens `mon.adp.com` in the default browser.
- **Launch at login** (`SMAppService.mainApp`, macOS 13+): Settings → "Lancer au
  démarrage". Only works from the `.app` bundle — a binary run outside a bundle
  shows the toggle disabled with a note, because `SMAppService` needs an app with
  a `CFBundleIdentifier`. If macOS asks for approval, the item is registered but
  must be allowed in **Réglages Système → Général → Ouverture à la connexion**;
  Settings shows a red line in that case (and if registration throws, the toggle
  reverts). The login item survives rebuilds because `deploy.sh` always installs
  to the same `/Applications/ADP Master.app` path.

## Privacy / security

- The ADP password is stored **only** in the app's own **login-keychain** item
  (`kSecClassGenericPassword`, service `ADPMaster.ADP`, account = the ADP login,
  `kSecAttrSynchronizable = false` so it is never iCloud-synced),
  read only at auto-login injection time and held in memory just for that one JS
  call. **Zero-input design:** there is no biometric prompt and no
  LocalAuthentication. The item has **no `kSecAttrAccessControl`** and the app
  carries **no entitlements** (no access group): the macOS **Login Keychain ACL**
  is the access control, so macOS itself prompts for access. Because ad-hoc
  signing gives each rebuild a new signature, expect the standard *"wants to use
  your confidential information"* prompt after a rebuild — **click Always Allow**
  once and the ACL records the new signature. Note what this does and does not
  protect: it stops untrusted binaries from reading the item silently, but it
  cannot protect against malware already running with your approval or a
  compromise of your login session. Saving is optional (offered after a
  successful manual login); a "Forget" action deletes it. Never logged.
  The item is **not** in the Passwords app: Passwords.app exposes no read API to
  third-party apps (it is Safari's vault), which is exactly why the app keeps its
  own vault. Verify through the app: the *Connexion automatique* toggle is
  enabled only while the item exists, and *Oublier les identifiants* deletes it.
- Auto-login is JS-injected form filling on the real sign-in page — a bot
  protection *warning*, not a hard rule: real WKWebView navigation, native
  value setters + input events, ~800 ms pre-submit delay, no auto-submit
  retries, and any failure falls back to a clean manual page.
- Cookie **names** only (never values) are logged once after login, to prove the
  session exists. `XSRF-TOKEN`'s value is used solely to fill the `x-xsrf-token`
  header on POSTs.
- Nothing is written to ADP without a click on the popover button (inline editor).
- The notification path never touches cookies: it only reads the already-computed
  day result, and logs `[notif] ...` lines that contain no session data.

## Structure

| File | Role |
|---|---|
| `ADPMaster.xcodeproj` | Xcode project: one app target `ADPMaster` consuming the local package `ADPCore/`, shared scheme `ADPMaster` (its Test action runs the package's `ADPCoreTests`, so ⌘U runs the suite), **local ad-hoc signing** (`CODE_SIGN_IDENTITY = "-"`, manual style — no team, no provisioning profile), Debug/Release build configurations. |
| `App/` | `Info-Release.plist` (`LSUIElement` true, used by Debug and Release). No entitlements file: the app is not sandboxed and needs none. |
| `ADPCore/` | Local Swift package (`Package.swift`, `Sources/ADPCore/`, `Tests/ADPCoreTests/` — 113 unit tests). Library: `DayCore` (port of `core.js`), `AdpClient` (URLSession + cookie store), models; plus what the app shares: `Strings` (all FR/EN text), `Theme` (`Palette` + `Ring`). |
| `Sources/ADPMaster/ADPMasterApp.swift` | `@main` SwiftUI app: `MenuBarExtra` menu-bar scene (settings live inline, no separate Settings scene), accessory activation policy, notification permission and banner-click handling (opens ADP). |
| `Sources/ADPMaster/AppState.swift` | `@MainActor ObservableObject`: status/day/settings, adaptive tick (30 s clocked in, 60 s idle) + wake-from-sleep refresh, punch + timeout reconciliation, login presentation, `evaluateNotifications` (port of `background.js`). |
| `Sources/ADPMaster/LoginFlow.swift` | Transient login window (`WKWebView`, 900×680), detection, cookie check, web-view destruction, zero-input auto-fill (two-screen and remember-me password-only flows), manual credential capture + `[login][diag]` diagnostics. |
| `Sources/ADPMaster/PopoverView.swift` | Popover UI: fixed dark palette (docs/designs/punch-assist-revised-popover.html), 112 pt signed ring + worked hero, day timeline, punch list, punch button + inline time editor, inline settings. |
| `Sources/ADPMaster/AppSettings.swift` | Codable settings (legacy-compatible decode) + `SettingsStore` (UserDefaults). |
| `Sources/ADPMaster/Logging.swift` | Single stdout diagnostic sink (never receives cookie values). |
| `artwork/` | `clock-fill.svg` (Phosphor source) + committed `AppIcon.icns`. See **Artwork**. |
| `scripts/make-icon.swift` | Offline icon generator (`swift scripts/make-icon.swift`): SwiftUI render → `.iconset` → `iconutil`. Not part of the build. |
| `deploy.sh` | `xcodebuild` wrapper: builds Release (ad-hoc signed), quits the running app, replaces `/Applications/ADP Master.app` with the product and relaunches it. Manual check: `codesign -dv "/Applications/ADP Master.app"` (shows `Signature=adhoc`). |

## Verify

```bash
cd native-app
(cd ADPCore && swift build)   # ADPCore only: 0 warnings
(cd ADPCore && swift test)    # 113 / 113 green
xcodebuild -project ADPMaster.xcodeproj -scheme ADPMaster \
    -destination 'platform=macOS' test                # same 113 via Xcode (or ⌘U)
./deploy.sh            # Release bundle (menu-bar app) → /Applications, relaunched
```
