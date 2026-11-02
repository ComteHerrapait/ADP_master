# ADP Master — native macOS app (M4 + P1/P2: widget)

SwiftPM package, no Xcode project. macOS 14+. The app is a **menu-bar-only app**
(`LSUIElement`, no Dock icon): the whole UI is a popover opened from the menu bar
plus a standard Settings window.

M1 (login PoC) and M2 (`ADPCore`: port of the validated day-computation logic — see `docs/BUSINESS-RULES.md` — + API client) are
done; M3 added the real UX: menu-bar remaining time, one-click punch, today's
punches, lunch info, FR/EN settings (FR default). M4 adds the two UserNotifications
alerts (same rules as the Chrome extension), the **Pointer** notification action,
and launch at login. Punching now goes through a small confirmation window with
an editable HH:MM, so a forgotten/early/late punch can be corrected. P1 adds the
popover visualizations (progress bar + day timeline) and refresh tuning (30 s
while clocked in, refresh on wake from sleep). P2 adds the macOS **widget**
(small + medium): a **derived view** of the app's snapshot, whose Pointer button
only opens the app's confirmation window — the widget never punches and never
talks to ADP.

**Roadmap:** milestones M1–M4, P1 and P2 are done. Open ideas (not committed):
Developer ID signing/notarization, data freshness for a widget while the app is
quit (today it relies on the app's refresh ticks).

## Run

```bash
cd native-app

# 1. straight from SwiftPM — logs on the terminal
swift run adp-master

# 2. as a real .app bundle (menu-bar behaviour as shipped)
./make-app.sh            # release build → build/ADP Master.app
"./build/ADP Master.app/Contents/MacOS/adp-master"
```

Quit from the popover footer (power button) — closing the login window does not
quit the app.

To see the app like a normal user, `open "build/ADP Master.app"` (logs are then
in Console, not on the terminal).

> **Run from the bundle for M4 features.** A bare `swift run` binary has no bundle
> identifier and no `CFBundleIdentifier`, so macOS refuses both UserNotifications
> and `SMAppService`: notifications are skipped (logged as
> `[notif] skipped: no bundle identifier`) and the launch-at-login toggle is
> disabled. Punch/status/login work the same either way.

## Debug mode (debug builds only)

`DEBUG_MODE` is a compilation flag defined by `Package.swift` for the `ADPMaster`
target in the **debug** configuration only (`swiftSettings: [.define("DEBUG_MODE",
.when(configuration: .debug))]`). Every debug file and seam is wrapped in
`#if DEBUG_MODE`, so **release builds contain none of it**.

```bash
cd native-app
./make-app.sh debug        # debug bundle: LSUIElement = false (normal window)
swift run adp-master       # or straight from SwiftPM (debug configuration)
```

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

`./make-app.sh` (release) is unchanged: menu-bar-only app, `LSUIElement` = true,
no debug code.

## Testing M4

```bash
cd native-app
./make-app.sh && "./build/ADP Master.app/Contents/MacOS/adp-master"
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

The widget is bundled inside the app (`make-app.sh` builds
`Contents/PlugIns/ADPMasterWidgetExtension.appex` and signs both bundles).

**Signing (required for the widget to appear).** The `.appex` is a real signed,
**sandboxed** extension: macOS refuses to register a widget extension that is
unsigned, ad-hoc signed, or unsandboxed (`pluginkit` silently ignores it). The
script auto-detects the first `Apple Development` identity in the keychain and
signs the `.appex` (with the `com.apple.security.app-sandbox` entitlement) then
the app. One-time setup: **Xcode → Settings → Accounts → + (Apple ID)** — a
Personal Team is enough. Without such an identity the script falls back to
ad-hoc signing and prints a warning: the app still runs, the widget does not.

**Add it:** right-click the Desktop → **Modifier les widgets / Edit Widgets** →
search **ADP Master** → drag the small or medium size. macOS only lists widgets
from an app it has seen: launch `build/ADP Master.app` once (and copy it to
`/Applications` if you want it to stay registered across rebuilds). After a
rebuild with a *different* identity, run `pluginkit -m -i com.legallais.adpmaster.widget`
to confirm the extension is still registered.

**What it shows**

| Size | Content |
|---|---|
| Small | `Restant` + a dark progress ring (34 pt) whose center carries the signed figure (`-7h 24m` / `+0h 10m`), and the last punch (`→ 12:45`). |
| Medium | The same ring (44 pt, `Cible 7h 24m` caption under it) on the left, plus `Travaillé 4h 12m / cible 7h 24m`, the last punch, and on the right the **Pointer / Punch** button with an Entrée/Sortie hint. |

Clicking anywhere else on the widget opens the app (`adpmaster://open`).

**The Pointer button does not punch.** It opens `adpmaster://punch`, which the
app's `AppDelegate` routes to `AppState.handleExternalPunchRequest()` → the very
same confirmation window as the popover button (predicted direction, editable
HH:MM). The punch runs only after the user clicks **Pointer** in that window.
When the snapshot says the session is not valid, the button becomes
**Se connecter** (`adpmaster://open` → the app presents its login window).

**Data flow (no App Group, no entitlement on the app)**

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

Both processes run as the same user, so this needs no App Group — and none is
available on a free Apple Development account. Handy check:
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
| `artwork/AppIcon.icns` | Committed output (16 → 1024 px variants). `make-app.sh` copies it to `Contents/Resources/AppIcon.icns` and declares `CFBundleIconFile` — the icon only shows from the `.app` bundle, never under `swift run`. |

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
- **Punch confirmation window** (~380×200, transient): clicking **Pointer** no
  longer punches immediately — it opens a small window showing the predicted
  direction (`Pointage : Entrée` / `Sortie`) and an editable **HH:MM** field
  defaulting to now (local). Invalid input shows a red `Heure invalide (HH:MM)`
  and keeps the window open; a time earlier than the last punch of the day shows
  an orange, non-blocking `Horaire antérieur au dernier pointage.`. **Pointer**
  (or Return) confirms, **Annuler** (or Esc, or closing the window) cancels.
  The window closes *before* the punch runs. The date is always today (seconds
  zeroed) — no "yesterday" guessing; ADP stores the sent `entryDateTime`
  truncated to the minute. `PunchConfirmController` is reused by the widget's
  Pointer button (deep link → same window), so there is exactly one punch path.
- **Punch** is the only write to ADP and only runs on click (the popover button
  — via the confirmation window — or the **Pointer** action of the
  target-reached notification, which punches with `now` and no window since the
  banner click is already explicit). Success shows a
  transient `Pointage OK — Entrée à 09:01` then refreshes. On a lost response
  (timeout) it reconciles against `clock-entries` before reporting anything, so a
  punch that landed anyway is not retried (double-punch protection, same rule as
  `background.js`).
- **Login window is transient.** A `WKWebView` loads the real ADP sign-in page
  (Akamai BMP runs in real WebKit); on landing at `mon.adp.com/static/redbox`
  with `EMEASMSESSION` present, the window closes and the web view is destroyed —
  its WebContent process (the ~1 GB SPA) is gone. `URLSession` then uses the
  shared cookie store: no browser needed while the app runs.
- **Settings** now live **inline in the popover** (collapsed "Réglages"
  disclosure above the footer — there is no separate Settings window): daily
  target (h + min, shows `7h 24m`), minimum lunch, lunch window (`HH:MM`,
  rejected when the end is not after the start), language FR/EN, notifications
  (both live since M4), launch at login.
  Stored as one JSON blob in `UserDefaults` and applied live (a blob written by an
  older version still loads: `launchAtLogin` defaults to `false`).
- **Notifications** (UserNotifications, permission asked once at launch; denied =
  silent no-op). Same rules as the validated extension v1 (`docs/BUSINESS-RULES.md` §4),
  evaluated after every successful refresh, **max once per day** per kind
  (`notify.target.<date>` / `notify.lunch.<date>` in `UserDefaults`):

  | Kind | Condition | Content | Actions |
  |---|---|---|---|
  | Target reached | `notifyEnabled` && clocked in (`day.open`) && `remaining <= 0` | 🎯 Objectif atteint — `7h 24m travaillées — pointez pour sortir.` | **Pointer** (punches) · Ouvrir ADP |
  | Lunch reminder | `lunchReminderEnabled` && no break detected (`lunchDetected == nil`) && clocked in since before the window (`startedBeforeLunch`) && now ≥ window end + 30 min | 🍽️ Pause déjeuner — `Toujours pointé(e) en entrée — pensez à pointer la pause.` | — |

  **Pointer** is the *only* way the app punches without the popover being
  visible — it is still an explicit user click, exactly like the extension's
  notification button. "Ouvrir ADP" (and clicking the notification itself) opens
  `mon.adp.com` in the default browser.
- **Launch at login** (`SMAppService.mainApp`, macOS 13+): Settings → "Lancer au
  démarrage". Only works from the `.app` bundle — run through `swift run` the
  toggle is disabled with a note, because `SMAppService` needs a bundled app with
  a `CFBundleIdentifier`. If macOS asks for approval, the item is registered but
  must be allowed in **Réglages Système → Général → Ouverture à la connexion**;
  Settings shows a red line in that case (and if registration throws, the toggle
  reverts). For a login item that survives rebuilds, copy the bundle to
  `/Applications` (`make-app.sh` writes it to `build/`).

## Privacy / security

- No password is ever read, stored, or logged. The user types credentials in the
  real ADP page.
- Cookie **names** only (never values) are logged once after login, to prove the
  session exists. `XSRF-TOKEN`'s value is used solely to fill the `x-xsrf-token`
  header on POSTs.
- Nothing is written to ADP without a click (popover button or the notification's
  **Pointer** action).
- The notification path never touches cookies: it only reads the already-computed
  day result, and logs `[notif] ...` lines that contain no session data.
- The **widget never talks to ADP.** It reads one local JSON snapshot
  (`worked`, `remaining`, `target`, `open`, `nextAction`, `lastPunchTime`,
  `lang` — times and integers only) and its buttons are `adpmaster://` deep
  links. No cookie, token or password is ever written to that file.

## Structure

| File | Role |
|---|---|
| `Sources/ADPCore/` | M2 library: `DayCore` (port of `core.js`), `AdpClient` (URLSession + cookie store), models. 39 unit tests. |
| `Sources/ADPMaster/ADPMasterApp.swift` | `@main` SwiftUI app: `MenuBarExtra` + `Settings` scenes, accessory activation policy, notification permission/categories and notification action dispatch. |
| `Sources/ADPMaster/AppState.swift` | `@MainActor ObservableObject`: status/day/settings, adaptive tick (30 s clocked in, 60 s idle) + wake-from-sleep refresh, punch confirmation flow + punch + timeout reconciliation, login presentation, `evaluateNotifications` (port of `background.js`). |
| `Sources/ADPMaster/LoginFlow.swift` | Transient login window (`WKWebView`, 900×680), detection, cookie check, web-view destruction. |
| `Sources/ADPMaster/PunchConfirmController.swift` | Transient punch confirmation window (SwiftUI in `NSHostingView`): direction, editable HH:MM, validation + before-last-punch warning, `PunchDecision`. Reusable by the future widget. |
| `Sources/ADPMaster/PopoverView.swift` | Popover UI: fixed dark palette (docs/designs/punch-assist-revised-popover.html), 112 pt signed ring + worked hero, day timeline, punch list, punch button + inline time editor, inline settings. |
| `Sources/ADPMaster/SettingsView.swift` | Settings form (validated lunch window, live updates, launch at login via `SMAppService`). |
| `Sources/ADPMaster/AppSettings.swift` | Codable settings (legacy-compatible decode) + `SettingsStore` (UserDefaults). |
| `Sources/ADPMaster/Strings.swift` | All FR/EN user-facing text (FR default). No strings in views. |
| `Sources/ADPMaster/Logging.swift` | Single stdout diagnostic sink (never receives cookie values). |
| `Sources/ADPMaster/WidgetSnapshot.swift` | Snapshot schema + `WidgetSnapshotStore` (atomic JSON written into the widget extension's sandbox container) and `AppState.publishWidgetSnapshot()` (write + `reloadAllTimelines`). |
| `Sources/ADPMasterWidget/ADPMasterWidget.swift` | WidgetKit extension (`@main` `WidgetBundle`): small/medium views, 15 min timeline, FR/EN strings, `PunchIntent` / `OpenAppIntent` (deep links only, no ADP access). |
| `artwork/` | `clock-fill.svg` (Phosphor source) + committed `AppIcon.icns`. See **Artwork**. |
| `scripts/make-icon.swift` | Offline icon generator (`swift scripts/make-icon.swift`): SwiftUI render → `.iconset` → `iconutil`. Not part of the build. |
| `make-app.sh` | Wraps the binaries into `build/ADP Master.app`: Info.plist (`LSUIElement`, `adpmaster://` URL scheme, `CFBundleIconFile`), `Contents/Resources/AppIcon.icns`, embedded `ADPMasterWidgetExtension.appex` (+ its sandbox entitlements), signed with the local `Apple Development` identity (ad-hoc fallback). |

## Verify

```bash
cd native-app
swift build            # 0 warnings (builds the widget product too)
swift test             # 48 / 48 green
./make-app.sh debug    # bundle + embedded widget .appex, signed + sandboxed
```
