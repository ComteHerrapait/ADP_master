# ADP Master

A menu-bar app for **mon.adp.com** that makes punching the clock fast and keeps your day visible: one click to punch in or out, live worked/remaining time, a desktop widget, and notifications when your day is done.

---

## 1. What it does

### Menu bar
- Always shows your **remaining time** (`3h12`, `45m`, `OK` when the target is reached, `!` when logged out), with a status glyph that follows your progress (clock while grinding → checkmark within ±15 min of the target → overtime clock once you're past it), next to a `Synchro HH:MM` stamp telling you when ADP was last contacted.

### Popover (click the menu bar)
- A **circular ring gauge** of worked vs. target — blue while time remains, green once you're over your target — with the signed figure in the center (`-7h 24m` to go / green `+0h 10m` over-time), next to the worked-time hero (`7h 34m`, `sur 7h 24m de cible`, `Fin de journée : 18:08`).
- **A timeline of your day**: worked periods in blue, the lunch gap in orange (with its duration), the automatic lunch as a hatched "Pause auto" block, `HH:MM · maintenant` at the right end.
- Today's punches with in/out arrows and per-row durations (`2h 57m` worked, `pause 1h 18m` breaks).
- **Pointer** button with the predicted direction (`Prochain pointage : Entrée`).
- **Dark design, always**: the popover and widget use the fixed palette of `docs/designs/punch-assist-revised-popover.html` regardless of the system appearance.

### Punching
- One click on **Pointer** opens an inline time editor: the time defaults to *now*, but you can **change it** before confirming (e.g. to correct a forgotten punch). The backend stores exactly what you send.
- The app warns you (without blocking) if the chosen time is earlier than your last punch.
- If a punch response is lost (timeout), the app checks with ADP whether it actually landed before telling you anything — **no accidental double-punches**.

### Notifications
- 🎯 **Target reached** — with a **Pointer** button right on the notification.
- 🍽️ **Lunch reminder** — 30 min after the lunch window ends, if you're still clocked in and haven't punched a break.
- Each fires at most once per day.

### Desktop widget
- Small and medium WidgetKit widgets: a dark progress ring with the signed remaining/over-time figure, worked/target summary, last punch.
- Its **Pointer** button opens the app's confirmation window — the widget itself never talks to ADP.

### Settings
- Live in the popover (Réglages section): daily target (default **7h24**), minimum lunch (**45 min**), lunch window (**11:30–14:15**), language (**FR/EN**, FR default), notifications, and launch at login.
- Changes apply live.

### Login
- When the ADP session is expired, a window opens on the **real ADP sign-in page**. You type your credentials there — the app never sees or stores your password. The window closes itself once you're in, and the session lives in the macOS cookie store.

---

## 2. Usage

### Build & test

```bash
cd native-app
swift build            # build
swift test             # 48 unit tests
```

### Install (first time)

```bash
cd native-app
./make-app.sh                                # builds and signs the .app
cp -R "build/ADP Master.app" /Applications/
open "/Applications/ADP Master.app"
```

- **Signing**: the widget needs an Apple-anchored code-signing identity, created once:
  Xcode → Settings (⌘,) → Accounts → add your Apple ID → Manage Certificates → **Apple Development**.
  (`make-app.sh` detects and uses it automatically; see [docs/WIDGET-TROUBLESHOOTING.md](docs/WIDGET-TROUBLESHOOTING.md) if the widget does not appear in the gallery.)
- **Widget**: right-click the Desktop → *Modifier les widgets* → search **"ADP Master"**.
- **Launch at login**: popover → Réglages → *Lancer au démarrage* (only available when running the installed `.app`; macOS may ask you to approve it in System Settings → General → Login Items).
- **Notifications**: only work when running the `.app` bundle (`swift run` skips them).

### Update (after code changes)

```bash
cd native-app
./make-app.sh                                # rebuild
# quit the running app first, then:
cp -R "build/ADP Master.app" /Applications/
open "/Applications/ADP Master.app"
```

Quit the app from the popover footer (⏻).

---

## 3. Technical

### Stack
- **Swift + SwiftUI + AppKit**, built as a **SwiftPM package** (no Xcode project): executable `adp-master` + library `ADPCore` + widget extension `ADPMasterWidgetExtension`.
- `make-app.sh` hand-rolls the `.app` bundle (Info.plist, icon, widget `.appex`, ad-hoc/Apple-Development signing).
- Targets **macOS 14+**, menu-bar-only (`LSUIElement`, no Dock icon).

### Auth — why a webview, and the cookie trick
- ADP's sign-in is protected by Akamai Bot Manager; it only accepts real browser engines. The app opens the real sign-in page in a transient `WKWebView`, detects success when the page lands on `mon.adp.com/static/redbox/` with the `EMEASMSESSION` cookie present, then **destroys the webview** (this is what keeps the app light — the ADP SPA eats ~1 GB while loaded).
- On this macOS, WKWebView's cookies are **not** mirrored into the shared cookie store, so the app **hands the session cookies off** to `HTTPCookieStorage` before tearing the webview down. After that everything is plain `URLSession`.

### API client
- `AdpClient` uses the shared cookie store and reproduces the exact headers/payload the web UI uses (`consumerappoid`, `rolecode`, `x-xsrf-token`, …).
- Punch = one `POST /events/time/v1/clock.punch`; ADP infers in/out. Success = `eventStatusCode: complete`.
- **Double-punch safety**: on a lost response, the app reconciles against `clock-entries` by comparing timestamps — it never blind-retries.
- `appOid` and `associateOID` are discovered at runtime (cached), with safe fallbacks.

### Day computation
- `DayCore` is a faithful Swift port of the validated day logic (worked = in/out pairs + open period − lunch adjustments, longest-gap lunch detection in the 11:30–14:15 window, morning anticipation of lunch in the punch-out suggestion). **48 unit tests** pin the semantics.

### Widget plumbing (the hard-won parts)
- SwiftPM doesn't link extensions the way Xcode does: the widget target passes `-e _NSExtensionMain` so the ExtensionKit XPC listener starts (without it the extension exits silently and never shows in the gallery).
- The extension is **sandboxed** and shares data with the app through a **team-prefixed App Group container** (a plain JSON snapshot — times and integers only, no secrets). The widget never calls ADP.
- Its Pointer button is a **deep link** (`adpmaster://punch`) that opens the app's confirmation window — the punch still requires your click in the app.
- Full details and gotchas: [docs/WIDGET-TROUBLESHOOTING.md](docs/WIDGET-TROUBLESHOOTING.md).

### Documentation
| Doc | Contents |
|---|---|
| [docs/PROTOCOL.md](docs/PROTOCOL.md) | The reverse-engineered ADP API (endpoints, headers, punch payload) |
| [docs/BUSINESS-RULES.md](docs/BUSINESS-RULES.md) | Day computation + notification rules (the spec the code follows) |
| [docs/WIDGET-TROUBLESHOOTING.md](docs/WIDGET-TROUBLESHOOTING.md) | Widget gallery issues: signing, sandbox, App Group, entry point |
| [native-app/README.md](native-app/README.md) | Deep-dive into the app's architecture, files and testing |

### Security rules
- The ADP password is never stored, logged, or handled — login happens on ADP's own page.
- Cookie **values** are never logged or persisted by this app; only names/presence.
- Nothing is ever written to ADP without an explicit click (button, inline confirm, or notification action).
