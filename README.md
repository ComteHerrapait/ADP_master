# ADP Master

One-click punch + live worked/remaining time on **mon.adp.com** (ADP France/EMEA, Legallais). The product is the **native macOS menu-bar app** in `native-app/`; a working Chrome extension v1 lives in `poc-extension/`.

## Read order (for an LLM or agent)

| # | File | What it is |
|---|---|---|
| 1 | `README.md` | This file: layout, commands, status, security |
| 2 | `docs/PROTOCOL.md` | Reverse-engineered ADP API — auth flow, endpoints, headers, punch payload. **Source of truth.** |
| 3 | `docs/BUSINESS-RULES.md` | Time computation + notifications rules. **The spec the Swift port must match.** |
| 4 | `native-app/README.md` | macOS app: architecture, run/build/test, feature details, milestones |
| 5 | `AGENTS.md` | Working rules for agents (delegation policy, security, conventions) |
| — | `docs/WIDGET-TROUBLESHOOTING.md` | **Widget gallery issues**: signing, sandbox, App Group, registration commands |
| — | `poc-extension/README.md` | Chrome extension v1 (legacy reference) |
| — | `docs/01-tooling-review.md`, `docs/03-design.md` | **[archival]** history of prior projects/design |

## Commands (native app)

```bash
cd native-app
swift build            # build (0 warnings expected)
swift test             # 39 unit tests, green
./make-app.sh          # bundle → build/ADP Master.app
swift run adp-master   # dev run (no notifications / launch-at-login: bundle-only)
```

## Status

- Chrome extension v1: validated end-to-end (punch works).
- Native app **M1–M4 done**: login (WKWebView, validated live), core logic (39 tests), menu-bar UI + settings FR/EN, notifications + launch at login, punch confirmation window with editable time.
- **M5 widget done** (P2): small + medium WidgetKit widget showing remaining time, worked/target progress and the last punch; its **Pointer** button deep-links to the app's confirmation window. The widget is a derived view of a local snapshot — no ADP access, no cookie, no auto-punch (details in `native-app/README.md`).

## Security (non-negotiable)

- **Never** store, log, or handle the ADP password.
- **Never** log cookie values — names/presence only. Values live exclusively in the OS cookie stores (and the `x-xsrf-token` header).
- Punch only on explicit user action (button click or notification "Pointer" action). No auto-punch, ever.
- Write only inside this repository; `../*` is read-only reference.
