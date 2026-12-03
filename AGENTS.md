# AGENTS.md — ADP Master

Project: punch helper for mon.adp.com. GitHub: `ComteHerrapait/ADP_master`.

**Read order:** `README.md` (layout + status) → `docs/PROTOCOL.md` (ADP API, source of truth)
→ `docs/BUSINESS-RULES.md` (time + notification rules, source of truth) → `native-app/README.md` (architecture).

## Delegation policy (important — user directive)

- **Delegate all implementation, deep reading and research to subagents.**
- Subagents (`general`, `explore`, `builder`) run DeepSeek V4.1 Flash, pinned in `opencode.jsonc`. The user prefers its code.
- Keep the main context lean: orchestration, user communication, design decisions, final code review, test verdicts.
- Do not implement non-trivial code inline when a subagent can do it.
- Give subagents precise, self-contained tasks: files, requirements, acceptance criteria.
- Review subagent output critically before integrating. Do not rubber-stamp.

## Hard rules

- Write **only** inside this directory.
- **Never start the app yourself, ever.** No `open`, no direct binary, no
  `xcodebuild`-then-run, no launch "just to check". Only the user starts it from
  Xcode (⌘R). Agents may build and test; they never launch.
- **Never run `deploy.sh` or install to `/Applications` yourself.** The user
  deploys. Only Xcode runs the dev app. An agent ends at a green build and a
  version bump, then tells the user to rebuild and run it from Xcode.
- **Never log or print the ADP password or cookie values.** Names only.
- Store the password **only** in a macOS **login-keychain** generic-password item:
  `kSecClassGenericPassword`, service `ADPMaster.ADP`, account = the ADP login.
  - `kSecAttrSynchronizable = false` (never iCloud-synced), no `kSecAttrAccessControl`. Read only when injecting.
- Zero-input design: no biometric prompt, no LocalAuthentication.
- Access control is the **macOS Login Keychain ACL**: no entitlements, no access group, no provisioning profile.
- Ad-hoc signing changes the signature on every rebuild, so macOS may prompt once.
  - Standard *"… wants to use your confidential information"* dialog. Click **Always Allow**.
- **Signing is local ad-hoc** ("Sign to Run Locally"): `CODE_SIGN_IDENTITY = "-"`, `CODE_SIGN_STYLE = Manual`.
  - **No** `DEVELOPMENT_TEAM`, Apple ID, provisioning profile or 7-day expiry.
- Run from `/Applications/ADP Master.app` for UserNotifications and `SMAppService` (launch at login).
- **Bump the app version with any app change** (code, UI, project, behavior; docs-only commits excluded).
  - In `native-app/App/Info-Release.plist`, increment `CFBundleVersion` (build) by 1, same commit.
  - Bump `CFBundleShortVersionString` for a user-visible fix/feature (`1.0` → `1.0.1`, feature → `1.1`).
  - Rebuild and deploy; the Settings footer `Version <short> (<build>)` identifies the running build.
- **Auto-login is a bot-protection warning, not a rule:** JS filling may affect Akamai Bot Manager scoring.
  - Stay on real-`WKWebView` navigation; never re-implement the sign-in API.
  - Realistic input events, a pre-submit delay, and a clean manual login fallback on failure.
- Verify before claiming success: run the build/tests, show the output.
- Code and comments in English. UI strings in FR + EN (toggle, FR default).
- When something fails: step back and diagnose before editing. Add logging instead of guessing.
- Keep punch logic identical to the unit-tested `ADPCore/DayCore` semantics (`docs/BUSINESS-RULES.md`).

## Comment style (ASD-STE100-inspired)

- Use short sentences. State one fact per sentence.
- Use the active voice and the present tense.
- Use simple, consistent terms: punch, clock-in, clock-out, break, auto lunch, timeline, ring, segment.
- Do not use contractions, idioms or marketing words.
- Delete a comment that repeats the code.

## Layout

- `README.md` — entry point: file map, commands, status, security.
- `docs/PROTOCOL.md` — reverse-engineered ADP API (source of truth).
- `docs/BUSINESS-RULES.md` — time computation + notification rules (source of truth).
- `native-app/` — native macOS app: `ADPMaster.xcodeproj` + local `ADPCore` package in `native-app/ADPCore/`.
  - Tests: `cd native-app/ADPCore && swift test`, or ⌘U on scheme `ADPMaster`. Build/run: `native-app/README.md`.
