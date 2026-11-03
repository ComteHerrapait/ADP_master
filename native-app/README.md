# ADP Master — native macOS app (M4 + P1/P2: widget)

Xcode project `ADPMaster.xcodeproj` (targets `ADPMaster` + `ADPMasterWidgetExtension`,
shared scheme `ADPMaster`, automatic signing), with `ADPCore` kept as a **local
Swift package** so `swift build` / `swift test` still exercise the core alone.
macOS 14+. The app is a **menu-bar-only app** (`LSUIElement`, no Dock icon): the
whole UI is a popover opened from the menu bar (settings live inline in it).

M1 (login PoC) and M2 (`ADPCore`: port of the validated day-computation logic — see `docs/BUSINESS-RULES.md` — + API client) are
done; M3 added the real UX: menu-bar remaining time, one-click punch, today's
punches, lunch info, FR/EN settings (FR default). M4 adds the two UserNotifications
alerts (same rules as the Chrome extension; no action buttons, a banner click
opens ADP) and launch at login. Punching goes through the popover's inline editor with
an editable HH:MM, so a forgotten/early/late punch can be corrected. P1 adds the
popover visualizations (progress bar + day timeline) and refresh tuning (30 s
while clocked in, refresh on wake from sleep). P2 adds the macOS **widget**
(small + medium): a display-only **derived view** of the app's snapshot — a tap
opens the app; the widget never punches and never talks to ADP.

**Roadmap:** milestones M1–M4, P1 and P2 are done. Open ideas (not committed):
Developer ID signing/notarization, data freshness for a widget while the app is
quit (today it relies on the app's refresh ticks).

## Run

```bash
cd native-app
```

**Xcode (GUI):** open `ADPMaster.xcodeproj`, scheme **ADPMaster**, destination
**My Mac**, then ⌘R. The build configuration decides the behaviour: **Debug** is
the windowed debug app (see **Debug mode**), **Release** is the menu-bar app
(Edit Scheme → Run → Build Configuration → Release).

**Script (wrapper over `xcodebuild`, Release only):**

```bash
./deploy.sh              # Release → /Applications/ADP Master.app (menu-bar app)
```

The script builds through the project (DerivedData in `build/DerivedData`),
quits the running app, replaces `/Applications/ADP Master.app` with the build
product and relaunches it. There is no debug argument: the windowed debug app is
Xcode ⌘R with the **Debug** configuration.

Quit from the popover footer (power button) — closing the login window does not
quit the app.

`open` detaches stdout, and the app logs to **stdout**, so the diagnostic logs
only reach a terminal when you run the binary directly (quit the app first):

```bash
"/Applications/ADP Master.app/Contents/MacOS/adp-master"
```

> **Run from the `.app` bundle for M4 features.** With Xcode automatic signing
> the bundle always has an identifier, so UserNotifications and `SMAppService`
> (launch at login) work as soon as the app is run from its bundle — including
> the `Contents/MacOS/adp-master` line above, which is the log-capture path.
> Running a binary that lives outside any `.app` bundle is what loses both
> (`[notif] skipped: no bundle identifier`).

### Signing and the keychain vault

Signing is **Xcode automatic signing** (`DEVELOPMENT_TEAM = Y5M72SD82P` in the
project): Xcode picks the Apple Development identity, creates and renews the Mac
Team Provisioning Profile, embeds it as `Contents/embedded.provisionprofile` and
injects `keychain-access-groups` / `application-identifier`. `deploy.sh` passes
`-allowProvisioningUpdates`, so a fresh checkout builds with no manual profile
handling. One-time prerequisite: your Apple ID must be added in
**Xcode → Settings → Accounts** (a Personal Team is enough).

The saved-password vault needs those restricted entitlements: without the
embedded profile AMFI kills the binary and `SecItemAdd` returns `-34018`
(`errSecMissingEntitlement`). Since the profile comes from Xcode, that failure
mode is gone unless signing itself breaks (no account, team mismatch) — in which
case the build fails loudly instead of producing a bundle without the vault.

## Debug mode (Debug configuration only)

`DEBUG_MODE` is a compilation flag set by the Xcode project for the `ADPMaster`
target in the **Debug** configuration (`SWIFT_ACTIVE_COMPILATION_CONDITIONS =
DEBUG_MODE`). Every debug file and seam is wrapped in `#if DEBUG_MODE`, so
**Release builds contain none of it**.

Run it from Xcode only (`deploy.sh` builds Release): open `ADPMaster.xcodeproj`,
scheme **ADPMaster** → Edit Scheme → Run → Build Configuration → **Debug**, then
⌘R (debug bundle: `LSUIElement` = false, normal window).

What it enables, fully offline (no ADP network, no login window, fake valid
session):

- The app opens a **normal window** (Dock icon, closable) instead of the
  menu-bar popover: the real `PopoverView` on the right, a debug sidebar on the
  left.
- **Simulated clock**: pick a date + time, step it (−30 / −1 / +1 / +30 min) or
  reset to real time. The clock is *frozen* while a simulated time is active, so
  any state of the day can be inspected without waiting.
- **Simulated punches**: list (HH:MM + the in/out parity that results from the
  sorted position), add, edit the time of, delete, clear, or load a realistic
  sample day (09:02 / 12:31 / 13:28 / 18:07). Editing or adding re-sorts, so the
  in/out labels always show what `DayCore.computeDay` will pair.
- The popover's own punch button still works: it records the punch locally
  instead of POSTing to ADP. Notifications, refresh ticks and the widget
  snapshot are disabled in debug mode.

The **Release** configuration is unchanged: menu-bar-only app
(`App/Info-Release.plist` → `LSUIElement` true), no debug code.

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

## Widget (P2)

The widget is built and embedded by the Xcode project: the
`ADPMasterWidgetExtension` target is added to the app (Build Phases → Embed
ExtensionKit Extensions), so `./deploy.sh` yields
`Contents/PlugIns/ADPMasterWidgetExtension.appex` inside the bundle.

**Signing (required for the widget to appear).** The `.appex` is a real signed,
**sandboxed** extension: macOS refuses to register a widget extension that is
unsigned, ad-hoc signed, or unsandboxed (`pluginkit` silently ignores it).
Signing is **Xcode automatic signing** (`DEVELOPMENT_TEAM` in the project), so the
extension and the app get the same identity and team — no manual identity
detection, no ad-hoc fallback (an ad-hoc signature cannot carry the sandbox +
App Group entitlements). One-time setup: **Xcode → Settings → Accounts → + (Apple
ID)** — a Personal Team is enough.

**Add it:** right-click the Desktop → **Modifier les widgets / Edit Widgets** →
search **ADP Master** → drag the small or medium size. macOS only lists widgets
from an app it has seen: launch `/Applications/ADP Master.app` once
(`./deploy.sh` does, and keeps that one path across rebuilds). After a
rebuild with a *different* identity, run `pluginkit -m -i com.legallais.adpmaster.widget`
to confirm the extension is still registered.

**What it shows**

| Size | Content |
|---|---|
| Small | `Restant` + a dark progress ring (34 pt) whose center carries the signed figure (`-7h 24m` / `+0h 10m`), and the last punch (`→ 12:45`). |
| Medium | An Entrée/Sortie direction chip in the header, the same ring (44 pt, `Cible 7h 24m` caption under it) on the left, plus `Travaillé 4h 12m / cible 7h 24m` and the last punch. |

**The widget is display-only.** It has no punch button; clicking anywhere opens
the app (`adpmaster://open`, which `AppDelegate` answers by activating the app).
Punching happens only from the popover. When the snapshot says the session is
not valid, it shows a **Se connecter** link (same `adpmaster://open` → the app
presents its login window).

**Data flow (direct container path; no App Group needed for this)**

1. After every successful refresh (`AppState.apply`), and on a settings change,
   the app writes the snapshot atomically (times/ints/language only — no cookie,
   token or password).
2. It then calls `WidgetCenter.shared.reloadAllTimelines()`.
3. The widget's timeline provider reads that file (policy: reload after 15 min as
   a safety net) and renders it; a missing/unreadable file means "not signed in".

**Where the file lives:** the extension is sandboxed, so *its* Application
Support resolves inside its own container, not in `~/Library/Application Support`.
The app (unsandboxed) writes there explicitly, creating the container
directories on first write:

```
~/Library/Containers/com.legallais.adpmaster.widget/Data/Library/Application Support/ADPMaster/snapshot.json
```

Both processes run as the same user, so the snapshot needs no App Group to be
shared (the app is signed with the `application-groups` entitlement anyway — the
keychain vault's access group rides on it — but the widget only reads this
direct path). Handy check:
`cat "$HOME/Library/Containers/com.legallais.adpmaster.widget/Data/Library/Application Support/ADPMaster/snapshot.json"`.

The widget has **no network code, no cookie access and no ADP auth**: it is a
view of the snapshot, nothing more.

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
  settings toggle (the attempt is then completely invisible); any failure clears
  the fields and falls back to a plain manual login page for that window. The
  capture listener logs `[login][diag]` lines (element tags/ids only, never
  values) on every click/Enter to diagnose matching failures live.
- **Settings** now live **inline in the popover** (collapsed "Réglages"
  disclosure above the footer — there is no separate Settings window): daily
  target (h + min, shows `7h 24m`), minimum lunch, lunch window (`HH:MM`,
  rejected when the end is not after the start), language FR/EN, notifications
  (both live since M4), launch at login, and the saved-credential controls:
  *Connexion automatique* (enabled only while a password is stored), *Sans
  fenêtre (headless)*, *Oublier les identifiants*, *Enregistrer le mot de passe
  maintenant* (opens the login window on demand) and *Se déconnecter*. After a
  successful manual login a banner offers *Enregistrer le mot de passe ?*;
  saving switches auto sign-in on.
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

- The ADP password is stored **only** in the app's own Keychain item
  (`ADPMaster.ADP`): a **data-protection** item (`kSecUseDataProtectionKeychain`)
  bound to the app's signed **access group**
  `Y5M72SD82P.com.legallais.adpmaster` (`kSecAttrAccessGroup`),
  `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, **not** iCloud-synchronizable,
  read only at auto-login injection time and held in memory just for that one JS
  call. **Zero-input design:** there is no biometric prompt and no
  LocalAuthentication — the access group *is* the access control, and macOS
  refuses the read to any binary that does not carry that group in its signed
  entitlements. Signing is **Xcode automatic signing**: the Mac Team Provisioning
  Profile that authorizes `keychain-access-groups` / `application-identifier` is
  created and renewed automatically (`-allowProvisioningUpdates`) and embedded in
  the bundle, so there is no manual profile to manage. Note what this does and
  does not protect: it stops *other* apps (and unsigned copies) from reading the
  item, but it cannot protect against malware already running with your approval
  or a compromise of your login session. Saving is optional (offered
  after a successful manual login); a "Forget" action deletes it. Never logged.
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
- The **widget never talks to ADP.** It reads one local JSON snapshot
  (`worked`, `remaining`, `target`, `nextAction`, `lastPunchTime`,
  `lang` — times and integers only) and its only link is `adpmaster://open`. No cookie, token or password is ever written to that file.

## Structure

| File | Role |
|---|---|
| `ADPMaster.xcodeproj` | Xcode project: `ADPMaster` app target + `ADPMasterWidgetExtension` extension target + `ADPCoreTests` unit-test bundle (⌘U runs the suite), shared scheme `ADPMaster`, automatic signing (team `Y5M72SD82P`), Debug/Release build configurations. |
| `App/` | `Info-Debug.plist` (`LSUIElement` false) / `Info-Release.plist` (`LSUIElement` true) and the app's entitlements (`ADP Master.entitlements`). |
| `WidgetExtension/` | Extension `Info.plist` (WidgetKit extension point) + sandbox/App Group entitlements (`ADP Master Widget.entitlements`). |
| `Sources/ADPCore/` | Local Swift package library: `DayCore` (port of `core.js`), `AdpClient` (URLSession + cookie store), models; plus what the app and widget share: `Strings` (all FR/EN text), `Theme` (`Palette` + `Ring`), `WidgetSnapshot` (schema + file path). |
| `Sources/ADPMaster/ADPMasterApp.swift` | `@main` SwiftUI app: `MenuBarExtra` + `Settings` scenes, accessory activation policy, notification permission and banner-click handling (opens ADP). |
| `Sources/ADPMaster/AppState.swift` | `@MainActor ObservableObject`: status/day/settings, adaptive tick (30 s clocked in, 60 s idle) + wake-from-sleep refresh, punch + timeout reconciliation, login presentation, `evaluateNotifications` (port of `background.js`). |
| `Sources/ADPMaster/LoginFlow.swift` | Transient login window (`WKWebView`, 900×680), detection, cookie check, web-view destruction, zero-input auto-fill (two-screen and remember-me password-only flows), manual credential capture + `[login][diag]` diagnostics. |
| `Sources/ADPMaster/PopoverView.swift` | Popover UI: fixed dark palette (docs/designs/punch-assist-revised-popover.html), 112 pt signed ring + worked hero, day timeline, punch list, punch button + inline time editor, inline settings. |
| `Sources/ADPMaster/AppSettings.swift` | Codable settings (legacy-compatible decode) + `SettingsStore` (UserDefaults). |
| `Sources/ADPMaster/Logging.swift` | Single stdout diagnostic sink (never receives cookie values). |
| `Sources/ADPMaster/WidgetSnapshot.swift` | `WidgetSnapshotStore` (atomic JSON written into the widget extension's sandbox container) and `AppState.publishWidgetSnapshot()` (write + `reloadAllTimelines`). |
| `Sources/ADPMasterWidget/ADPMasterWidget.swift` | WidgetKit extension (`@main` `WidgetBundle`): small/medium views, 15 min timeline, display-only (tap → `adpmaster://open`, no ADP access). |
| `artwork/` | `clock-fill.svg` (Phosphor source) + committed `AppIcon.icns`. See **Artwork**. |
| `scripts/make-icon.swift` | Offline icon generator (`swift scripts/make-icon.swift`): SwiftUI render → `.iconset` → `iconutil`. Not part of the build. |
| `deploy.sh` | `xcodebuild` wrapper: builds Release, quits the running app, replaces `/Applications/ADP Master.app` with the product and relaunches it. Signing is Xcode's, not the script's (manual check: `codesign -d --entitlements - "/Applications/ADP Master.app"`). |

## Verify

```bash
cd native-app
swift build            # ADPCore only: 0 warnings
swift test             # 137 / 137 green
xcodebuild -project ADPMaster.xcodeproj -scheme ADPMaster \
    -destination 'platform=macOS' test                # same 137 via Xcode (or ⌘U)
./deploy.sh            # Release bundle (menu-bar app) → /Applications, relaunched
```

Debug bundle (windowed debug app): Xcode ⌘R, Debug configuration.
