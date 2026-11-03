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
- Display-only: no punch button; a tap opens the app. The widget never talks to ADP.

### Settings
- Live in the popover (Réglages section): daily target (default **7h24**), minimum lunch (**45 min**), lunch window (**11:30–14:15**), language (**FR/EN**, FR default), notifications, launch at login, and the saved-credential controls (*Connexion automatique*, *Sans fenêtre (headless)*, *Oublier les identifiants*, *Enregistrer le mot de passe maintenant*, *Se déconnecter*).
- Changes apply live.

### Login
- When the ADP session is expired, a window opens on the **real ADP sign-in page**. You type your credentials there — or, if you saved them once, the app fills the form and clicks sign-in by itself (**zero input, no Touch ID prompt**): the window closes itself once you're in, and the session lives in the macOS cookie store. After a successful manual login the popover offers **Enregistrer le mot de passe ?** — saving switches *Connexion automatique* on (you can also trigger saving anytime via Réglages → *Enregistrer le mot de passe maintenant*).
- If auto-login fails (wrong password, bot challenge…), the window falls back to a clean manual login page — nothing is auto-submitted again.
- The password is stored **only** in the app's own data-protection Keychain item, bound to the app's signed access group (`Y5M72SD82P.com.legallais.adpmaster`, device-only, not synced), never logged, and read only at the moment it is filled into ADP's page. Saving is optional: without a saved credential the flow is exactly the manual one.
- **One-time setup:** signing is Xcode automatic signing — the Mac Team Provisioning Profile is created and renewed automatically (`-allowProvisioningUpdates`) and Xcode embeds it, so the access-group entitlement needs nothing manual. Passwords.app offers no read API to third-party apps, which is why the app keeps its own vault.

---

## 2. Usage

### Build & test

```bash
cd native-app
(cd ADPCore && swift build && swift test)   # ADPCore local package: 117 unit tests
xcodebuild -project ADPMaster.xcodeproj -scheme ADPMaster -destination 'platform=macOS' test   # same suite (⌘U)
xcodebuild -project ADPMaster.xcodeproj -scheme ADPMaster -configuration Release -allowProvisioningUpdates build
# or: ./deploy.sh   (same Release build, then installs to /Applications and relaunches)
```

### Install (first time)

```bash
cd native-app
./deploy.sh                                  # builds, signs, installs to /Applications, launches
```

- **Signing**: Xcode **automatic signing** (team `Y5M72SD82P`, set in the project). Add your Apple ID once in
  Xcode → Settings (⌘,) → Accounts; `deploy.sh` passes `-allowProvisioningUpdates`, so Xcode creates and renews the
  Mac Team Provisioning Profile on every build. (See [docs/WIDGET-TROUBLESHOOTING.md](docs/WIDGET-TROUBLESHOOTING.md) if the widget does not appear in the gallery.)
- **Keychain vault**: the `keychain-access-groups` entitlement comes from that same automatically managed profile — there is no manual profile file to create or refresh. If signing breaks (no account, team mismatch) the build fails; a bundle without the entitlement can still save no password (`-34018`), everything else works.
- **Widget**: right-click the Desktop → *Modifier les widgets* → search **"ADP Master"**.
- **Launch at login**: popover → Réglages → *Lancer au démarrage* (only available when running the installed `.app`; macOS may ask you to approve it in System Settings → General → Login Items).
- **Notifications**: only work when running the `.app` bundle (a bare binary outside any bundle is skipped).

### Update (after code changes)

```bash
cd native-app
./deploy.sh                                  # rebuild, quit the running app, replace and relaunch
```

Quit the app from the popover footer (⏻).

---

## 3. Technical

### Stack
- **Swift + SwiftUI + AppKit**, built as an **Xcode project** (`native-app/ADPMaster.xcodeproj`): app target `ADPMaster` + widget extension target `ADPMasterWidgetExtension`, with `ADPCore` as a **local Swift package** in `native-app/ADPCore/` (owns the unit tests: `cd native-app/ADPCore && swift test`, or ⌘U on scheme `ADPMaster`).
- **Xcode automatic signing** (team `Y5M72SD82P`): identity, provisioning profile and entitlements come from Xcode. `./deploy.sh` is a thin `xcodebuild` wrapper that builds Release and installs it to `/Applications/ADP Master.app`.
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
- `DayCore` is a faithful Swift port of the validated day logic (worked = in/out pairs + open period − lunch adjustments, longest-gap lunch detection in the 11:30–14:15 window, morning anticipation of lunch in the punch-out suggestion). **137 unit tests** pin the semantics.

### Widget plumbing (the hard-won parts)
- The widget extension is linked with `-e _NSExtensionMain` (set in the project's `OTHER_LDFLAGS`) so the ExtensionKit XPC listener starts — without it the extension exits silently and never shows in the gallery.
- The extension is **sandboxed** and shares data with the app through a **team-prefixed App Group container** (a plain JSON snapshot — times and integers only, no secrets). The widget never calls ADP.
- It is display-only: its only link is `adpmaster://open` (tap anywhere raises the app). Punching happens only from the popover.
- Full details and gotchas: [docs/WIDGET-TROUBLESHOOTING.md](docs/WIDGET-TROUBLESHOOTING.md).

### Documentation
| Doc | Contents |
|---|---|
| [docs/PROTOCOL.md](docs/PROTOCOL.md) | The reverse-engineered ADP API (endpoints, headers, punch payload) |
| [docs/BUSINESS-RULES.md](docs/BUSINESS-RULES.md) | Day computation + notification rules (the spec the code follows) |
| [docs/WIDGET-TROUBLESHOOTING.md](docs/WIDGET-TROUBLESHOOTING.md) | Widget gallery issues: signing, sandbox, App Group, entry point |
| [native-app/README.md](native-app/README.md) | Deep-dive into the app's architecture, files and testing |

### Security rules
- The ADP password is stored **only** in the app's own data-protection Keychain item (service `ADPMaster.ADP`, access group `Y5M72SD82P.com.legallais.adpmaster`, device-only, not iCloud-synced), read only at injection time — or not at all if you never save it. Zero-input design: **no biometric prompt**; the signed access group is the access control (macOS denies every binary that does not carry that group, which requires the embedded provisioning profile). It is never logged or written anywhere else. Note: the item is not in the Passwords app — Passwords.app exposes **no read API to third-party apps** (that is Safari's vault), which is exactly why the app keeps its own vault. Verify it through the app: the *Connexion automatique* toggle is enabled only while the item exists, and *Oublier les identifiants* deletes it.
- Auto-login is a real-browser form fill (real WKWebView navigation, realistic input events, pre-submit delay) and falls back to a manual page on any failure — Akamai Bot Manager risk is treated as a warning, not a hard rule.
- Cookie **values** are never logged or persisted by this app; only names/presence.
- Nothing is ever written to ADP without an explicit click (popover inline editor only).
