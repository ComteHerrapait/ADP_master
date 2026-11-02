# Business rules — source of truth

The exact spec the Swift port (`native-app/Sources/ADPCore/DayCore.swift`) must match. Originally ported 1:1 from the Chrome extension v1's `core.js` (validated end-to-end; the extension was removed from this repo in 2026-11) — the 39 unit tests in `ADPCoreTests` now pin these rules. Any divergence = bug. Last verified: 2026-11-02.

## 1. Settings (defaults)

| Key | Default | Range |
|---|---|---|
| Daily target | 7h24 = 444 min (stored h + min) | h 0–23, min 0–59 |
| Minimum lunch | 45 min | 0–600 |
| Lunch window | 11:30–14:15 ("HH:MM") | end must be > start |
| Language | `fr` (FR default, EN) | — |
| Notifications / lunch reminder | on | — |

Stored in `UserDefaults` (JSON blob `adpMaster.settings.v1`, legacy-compatible decode). Applied live.

## 2. Day computation — `computeDay(entries, now, settings)`

Inputs: `entries` = chronological ISO strings from `clock-entries`; `now`; settings. Times are **local** minutes-since-midnight (ISO parsed with its offset, then read in the local time zone).

| Step | Rule |
|---|---|
| Filter | keep entries whose local date key == today (from `now`); sort by ISO string |
| Pairs | i = 0, 2, 4… : duration = t[i+1] − t[i], **if negative add 1440** (24h wrap); sum → worked |
| Open period | odd count → open, last punch → now (with wrap) added to worked |
| Lunch detect | only if count ≥ 3: scan gaps at indices **1, 3, 5, … < count−1** (out → next in); gap counts if its start **or** end is in [windowStart, windowEnd] (inclusive); `lunchDetected` = longest such gap |
| Short lunch | if `lunchDetected < lunchMinutes` → `lunchAdjust = lunchMinutes − lunchDetected` |
| No lunch | if none detected AND day started before window (`t[0] < windowStart`): closed day (even count) with last ≥ windowEnd → adjust += lunchMinutes; open day with now ≥ windowEnd → adjust += lunchMinutes |
| Worked | `max(0, worked − lunchAdjust)` |
| Remaining | `max(0, target − worked)` |
| Next action | count even → `"in"`, odd → `"out"` |
| Anticipated lunch | open + no lunch + started before window + now < windowEnd → suggestion adds lunchMinutes |
| Suggested punch-out | open + remaining > 0 → `now + remaining + anticipatedLunch` (minutes since midnight, may exceed 1440 — render wrapped) |

Scenarios pinned by tests: normal day, short lunch, no-lunch full day, open morning (anticipates lunch), open afternoon with lunch done, half-day, afternoon-only, target reached, multi-day filter, open no-lunch past window end, 24h wrap arithmetic, zero target. The end-of-day suggestion is pinned separately in `ADPCoreTests/EndOfDayTests.swift`: open morning no lunch (anticipates +45), open no-lunch past window end (deduction already in worked — no double count), open short lunch before/after the window end, open normal lunch, afternoon-only. All six passed against the port unchanged.

Notes: overnight shifts unsupported (day filter splits them). `targetMinutes = 0` allowed (remaining = 0 immediately when worked ≥ 0). `suggestedClockOut` adds the lunch **exactly once**: either as `anticipatedLunch` (morning, before the window end) or already inside `lunchAdjust` (past the window end) — never both.

## 3. Punch rules

- Payload: PROTOCOL.md §4. `entryDateTime` = chosen local time (default: now), truncated to the minute.
- Direction is inferred by ADP from the last entry; the app predicts Entrée/Sortie from `nextAction`.
- Success = 200 + `events[0].eventStatusCode.codeValue == "complete"`.
- **Timeout reconcile (double-punch safety):** if the response is lost (status 0), fetch `clock-entries` and look for the sent `entryDateTime`: found → punch landed, report success; not found → report failure. Never blind-retry.
- 401/302 → session expired → show login. `no_xsrf` → cookie missing → show login.
- Never write to ADP without an explicit user click.
- **Custom punch time (implemented):** the popover's **Pointer** button opens a
  confirmation window showing the predicted direction and an editable `HH:MM`
  field (default: now, local). Confirming punches with the chosen instant; the
  date is locked to **today** (seconds zeroed, no yesterday/half-day guessing),
  invalid input is rejected inline, and an orange non-blocking warning appears
  when the chosen time is before the last punch of the day. The server truncates
  to the minute and stores whatever `entryDateTime` is sent. The window closes
  before the punch runs; cancelling (Annuler / Esc / close) writes nothing. The
  notification's **Pointer** action still punches with `now`, no window.

## 4. Notifications (evaluated after every successful refresh)

| Kind | Condition (ALL must hold) | Content | Actions | Gate |
|---|---|---|---|---|
| 🎯 Target reached | session valid + **clocked in** (`day.open`) + `remaining ≤ 0` + notifyEnabled | `{target} travaillées — pointez pour sortir.` | **Pointer** (punches) · Ouvrir ADP | once/day: `notify.target.<YYYY-MM-DD>` |
| 🍽️ Lunch reminder | **clocked in** (`day.open`) + no lunch detected + started before window + now ≥ windowEnd + 30 min + lunchReminderEnabled | `Toujours pointé(e) en entrée — pensez à pointer la pause.` | — | once/day: `notify.lunch.<YYYY-MM-DD>` |

- Gates reset automatically each local day; the gate is written even if delivery fails.
- Permission asked once at launch; denied → silent no-op. Bundle-only (no notifications under `swift run`).
- The **Pointer** action is an explicit user click (the only non-popover punch path).

## 5. Menu-bar label

Invalid session → `!` · remaining > 0 → `3h12` / `45m` · target reached → `OK`.

## 6. Popover visualizations (derived views, no rule change)

The ring gauge (`worked / target`, clamped to 0–1, green once `remaining == 0`, full when `target == 0`; center shows the signed figure `-7h 24m` while work remains / `+0h 10m` once done, next to the worked-time hero "7h 34m — sur 7h 24m de cible") and the day timeline (first punch → `max(last punch, now)`, with the §2 pairs in blue, the open period in blue, the detected lunch gap in orange and other breaks in gray) are **views of the same `DayResult`**: they never recompute `worked`, `remaining`, `lunchDetected` or the suggestion. The only duplicated arithmetic is the timeline's lunch-gap identification, which mirrors §2's "longest out→in gap touching the window" and is cross-checked against `lunchDetected`, plus the punch-list row durations (pair length after a clock-out, break length before a clock-in, same wrap arithmetic). The timeline labels the first punch, the detected lunch duration at the gap start ("Pause 1h 18m"), the **automatic** lunch as a hatched indigo block anchored at 12:00 spanning `lunchMinutes` (caption "Pause auto") when `lunchDetected == nil` and (`lunchAdjust > 0` or the morning-anticipation branch holds), and "HH:MM · maintenant" at the right end — all display only, derived from `DayResult` + settings. "Fin de journée" in the hero column shows `suggestedClockOut` while the day is open and short of its target, otherwise the last punch. Overnight spans are not drawn (same limitation as §2's day filter).

The popover and the widget are **always dark** (fixed palette from `docs/designs/punch-assist-revised-popover.html`: card `#1d1d20`, text `#f2f2f4`/`#a9a9b2`, blue `#4f9bff`, green `#34c759`, orange `#f5a524`), regardless of the system appearance.

## 7. Widget (derived view, no rule change)

The macOS widget (small + medium) renders a **snapshot** the app writes after every successful refresh — `~/Library/Application Support/ADPMaster/snapshot.json`: `updatedAt`, `lang`, `valid`, `worked`, `remaining`, `target`, `open`, `nextAction`, `lastPunchTime`, `entriesCount` (minutes and integers only). It never computes a day, never reads cookies and never calls ADP. Its **Pointer** button is an `adpmaster://punch` deep link that opens the app's confirmation window (§3): the "never write to ADP without an explicit click" rule is unchanged — the widget itself cannot punch, and a stale snapshot only makes the widget ask the app to refresh.
