# AGENTS.md — ADP Master

Project: punch helper for mon.adp.com, in `/Users/l_delcroix/playground/adp_master`.
**Read order:** `README.md` (layout + status) → `docs/PROTOCOL.md` (ADP API, source of truth) → `docs/BUSINESS-RULES.md` (time + notification rules, source of truth) → `native-app/README.md` (app architecture + milestones).

## Delegation policy (important — user directive)

- **Delegate to subagents for all implementation, deep reading, and research.** The subagents (`general`, `explore`, `builder`) run DeepSeek V4.1 Flash (pinned in `opencode.jsonc`) — its code is preferred by the user.
- Keep the main context lean: orchestration, user communication, design decisions, final code review, test verdicts. Do NOT implement non-trivial code inline when a subagent can do it; give subagents precise, self-contained task descriptions (files, requirements, acceptance criteria).
- Review subagent output critically before integrating — do not rubber-stamp.

## Hard rules

- Write **only** inside this directory. `../adp_extension`, `../adp_front`, `../ReverseEngineerAnything` are read-only references.
- **Never log or print the ADP password or cookie values** — names only. The password may be **stored only** in the app's own data-protection Keychain item (service `ADPMaster.ADP`, access group `Y5M72SD82P.com.legallais.adpmaster`, device-only, not iCloud-synced), read **only** at auto-login injection time. Zero-input design: no biometric prompt, no LocalAuthentication — the signed access group is the access control, which requires the embedded Mac Team Provisioning Profile (Xcode automatic signing, team `Y5M72SD82P`).
- **Auto-login is a bot-protection warning, not a rule:** JS-injected form filling may affect Akamai Bot Manager scoring. It must stay on real-`WKWebView` navigation (never re-implement the sign-in API), use realistic input events and a pre-submit delay, and always fall back to a clean manual login page on failure.
- Verify before claiming success: run the build/tests, show the output.
- Code and comments in English; UI strings in FR + EN (toggle, FR default).
- When something fails: step back and diagnose before editing. Add logging instead of guessing.
- Keep the punch logic identical to the unit-tested `ADPCore/DayCore` semantics (spec in `docs/BUSINESS-RULES.md`; ported, not reinvented).

## Layout

- `README.md` — entry point: file map, commands, status, security.
- `docs/PROTOCOL.md` — reverse-engineered ADP API (source of truth).
- `docs/BUSINESS-RULES.md` — time computation + notification rules (source of truth).
- `docs/01-tooling-review.md`, `docs/03-design.md` — archival history.
- `native-app/` — the native macOS app (Xcode project `ADPMaster.xcodeproj` + local `ADPCore` Swift package in `native-app/ADPCore/` (`cd native-app/ADPCore && swift test`, or ⌘U on scheme `ADPMaster`); build/run in `native-app/README.md`).
