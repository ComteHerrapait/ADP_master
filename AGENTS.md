# AGENTS.md — ADP Master

Project: punch helper for mon.adp.com, in `/Users/l_delcroix/playground/adp_master`.
**Read order:** `README.md` (layout + status) → `docs/PROTOCOL.md` (ADP API, source of truth) → `docs/BUSINESS-RULES.md` (time + notification rules, source of truth) → `native-app/README.md` (app architecture + milestones).

## Delegation policy (important — user directive)

- **Delegate to subagents for all implementation, deep reading, and research.** The subagents (`general`, `explore`, `builder`) run DeepSeek V4.1 Flash (pinned in `opencode.jsonc`) — its code is preferred by the user.
- Keep the main context lean: orchestration, user communication, design decisions, final code review, test verdicts. Do NOT implement non-trivial code inline when a subagent can do it; give subagents precise, self-contained task descriptions (files, requirements, acceptance criteria).
- Review subagent output critically before integrating — do not rubber-stamp.

## Hard rules

- Write **only** inside this directory. `../adp_extension`, `../adp_front`, `../ReverseEngineerAnything` are read-only references.
- **Never store, log, or handle the ADP password.** Auth = reuse of an existing browser/cookie-store session only. Never print cookie values in output; names only.
- Verify before claiming success: run the build/tests, show the output.
- Code and comments in English; UI strings in FR + EN (toggle, FR default).
- When something fails: step back and diagnose before editing. Add logging instead of guessing.
- Keep the punch logic identical to the unit-tested `poc-extension/core.js` semantics (ported, not reinvented).

## Layout

- `README.md` — entry point: file map, commands, status, security.
- `docs/PROTOCOL.md` — reverse-engineered ADP API (source of truth).
- `docs/BUSINESS-RULES.md` — time computation + notification rules (source of truth).
- `docs/01-tooling-review.md`, `docs/03-design.md` — archival history.
- `native-app/` — the native macOS app (SwiftPM; build/test in `native-app/README.md`).
- `poc-extension/` — working Chrome extension v1 (MV3, punch + status + badge + notifications).
