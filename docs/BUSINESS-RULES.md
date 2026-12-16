# Business rules — source of truth

Spec the Swift implementation (`native-app/ADPCore/Sources/ADPCore/DayCore.swift`) must match.
The unit tests in `ADPCoreTests` pin these rules (233 today). Any divergence is a bug.

## 1. Settings (defaults)

| Key | Default | Range |
|---|---|---|
| Daily target | 7h24 = 444 min (stored as h + min) | h 0–23, min 0–59 |
| Minimum lunch | 45 min | 0–600 |
| Language | `fr` (FR default, EN or `system`) | — |
| Notifications / end-of-day reminder | on | — |
| Lunch return reminder | off | — |
| MCP access | off | bool |

- MCP access is opt-in and does not affect day computation. When off, there is no MCP socket, listener, queue, timer or background work.
- Lunch window is fixed, not a setting: **11:30–14:15** (`lunchStartMinutes` / `lunchEndMinutes` in `DayCore`).
- Stored in `UserDefaults` as JSON blob `adpMaster.settings.v1`, legacy-compatible decode. Applied live.
- Language values: `fr`, `en`, `system`. `system` resolves to `fr` when the first system preferred language starts with `fr`, else `en` (`Strings.init(lang:preferredLanguages:)`). Any other unknown value falls back to `fr`.
- Settings are drill-in pages inside the popover (Main → Settings → ADP account). They use the always-dark popover palette and width (340 pt). Changes apply immediately with no Save button.
- The Settings page ends with an About section (version line, update check hidden when updates are unavailable). There is no Quit button in Settings.

## 2. Day computation — `computeDay(entries, now, settings)`

- `entries`: chronological ISO strings from `clock-entries`. Plus `now` and the settings.
- Times are **local** minutes since midnight: ISO parsed with its offset, then read locally.

| Step | Rule |
|---|---|
| Filter | Entries whose local date key == today (from `now`), sorted by ISO string. |
| Pairs | i = 0, 2, 4…: t[i+1] − t[i], **if negative add 1440** (24h wrap). Sum → worked. |
| Open period | Odd count → open. Last punch → now (with wrap) added to worked. |
| Lunch detect | Count ≥ 3 only. `lunchDetected` = longest qualifying gap (below). |
| Short lunch | `lunchDetected < lunchMinutes` → `lunchAdjust = lunchMinutes − lunchDetected`. |
| No lunch | No gap detected + started before 11:30 (`t[0] < 690`): see below. |
| Worked | `max(0, worked − lunchAdjust)`. |
| Remaining | `max(0, target − worked)`. |
| Next action | Even count → `"in"`, odd → `"out"`. |
| Anticipated lunch | Open + no lunch + start < 11:30 + now < 855 → adds `lunchMinutes`. |
| Suggested punch-out | Open + remaining > 0 → `now + remaining + anticipatedLunch`. May exceed 1440: render wrapped. |

- **Gap scan:** indices **1, 3, 5, … < count−1** (out → next in).
- A gap counts if its start **or** end is in the fixed window [690, 855] = [11:30, 14:15] (inclusive).
- **No lunch, closed day** (even count) with last punch ≥ 855 → `adjust += lunchMinutes`.
- **No lunch, open day** with now ≥ 855 → `adjust += lunchMinutes`.

Scenarios pinned by `ADPCoreTests`:
- Normal day, short lunch, no-lunch full day.
- Open morning (anticipates lunch), open afternoon with lunch done.
- Half-day, afternoon-only, target reached, multi-day filter.
- Open no-lunch past 14:15, 24h wrap arithmetic, zero target.

End-of-day suggestion (`native-app/ADPCore/Tests/ADPCoreTests/EndOfDayTests.swift`):
- Open morning, no lunch: anticipates +45.
- Open no-lunch past 14:15: deduction already in worked, no double count.
- Open short lunch, before and after 14:15; open normal lunch; afternoon-only.

Notes:
- Overnight shifts unsupported: the day filter splits them.
- `targetMinutes = 0` allowed: remaining = 0 immediately when worked ≥ 0.
- `suggestedClockOut` adds lunch **exactly once**: as `anticipatedLunch` (morning, < 14:15) or inside `lunchAdjust` (past 14:15). Never both.

## 3. Punch rules

- Payload: PROTOCOL.md §4. `entryDateTime` = chosen local time (default: now), truncated to the minute.
- Direction is inferred by ADP; the app predicts Entrée/Sortie from `nextAction`.
- Success = 200 + `events[0].eventStatusCode.codeValue == "complete"`.
- **Uncertain punch (timeout or 5xx):** the POST may have landed → fetch `clock-entries`
  and look for the sent `entryDateTime`. Never auto-retry the POST, never report a
  definitive failure: found → success; absent or the check itself fails → "non confirmé".
- 401/403/302 → session expired → show login. `no_xsrf` → cookie missing → show login.
- 5xx/timeout/408/429 → `server_unavailable` (uncertain path above), never "session expired".
- Never write to ADP without an explicit user click or an explicit MCP `punch` call while MCP access is enabled.

Punch button — the popover's only manual punch path, split in two segments:
- Main segment punches at **now** immediately (no extra click).
- Main segment label: `Pointer · Entrée` or `Pointer · Sortie`, from `nextAction`; `Pointage en cours…` while punching.
- Clock segment opens an inline editor with an editable `HH:MM` field (default: now, local).
- Confirming the editor punches the chosen instant. Date locked to **today**, seconds zeroed, no guessing.
- Invalid input keeps the confirm button disabled.
- Orange non-blocking warning when the chosen time precedes the last punch of the day.
- The server truncates to the minute and stores whatever `entryDateTime` is sent.
- The editor closes before the punch runs. Cancelling (✕ / Esc) writes nothing.
- MCP `punch` is the only other write path. It requires MCP access enabled and a valid session. It reuses the uncertain-punch reconciliation and never auto-retries the POST.

## 4. Notifications (evaluated after every successful refresh)

| Kind | Condition (ALL must hold) | Content |
|---|---|---|
| 🎯 End-of-day reminder | session valid, clocked in (`day.open`), `remaining ≤ 0`, notifyEnabled | `{target} travaillées — pointez pour sortir.` |
| ⚠️ ADP outage | probe fails as `unavailable` (5xx/timeout/unexpected body), once per outage | ADP indisponible + code, retries are automatic |
| 🍽️ Lunch return (optional) | clocked out in the lunch window, reminder requested by the button or `lunchReminderEnabled` | `Vous pouvez pointer votre retour.` at clock-out + `lunchMinutes` |

- Trigger: target reached. Gate: once/day, `notify.target.<YYYY-MM-DD>`.
- Gates reset each local day; the gate is written even if delivery fails.
- Permission asked once at launch; denied → silent no-op. Bundle-only (no notifications under `swift run`).
- No action buttons, never punch: clicking a banner only dismisses it.
- The reminder plays the bundled `EndOfDayChime.caf`.
- The lunch return reminder plays `LunchChime.caf` and fires once, at clock-out + `lunchMinutes`.
  A successful punch, a new open day, logout, or a pending reminder that is stale, past, no
  longer matches the return time or no longer applies cancels it.
- Lunch settings apply immediately. Disabling `lunchReminderEnabled` cancels an automatic
  pending reminder but keeps a manual `Me rappeler` reminder. Changing `lunchMinutes`
  reschedules a pending reminder to the new return time, or cancels it when the rule no
  longer applies. A denied permission stays silent for automatic attempts and shows
  feedback only for a manual request. Dismissing a reminder suppresses automatic
  rescheduling for that lunch.
- Outage flag: set on the first `unavailable` probe, cleared by the next successful probe.
  No repeat notification until a probe succeeds.
- Outage never opens the login window; only auth failures (401/403/302) do.

## 5. Menu-bar label

Invalid session (auth) → `!` · ADP unavailable (5xx/timeout) → `ADP` · remaining > 0 → `3h12` / `45m` · done with overtime → `+6m` / `+1h05` · exact target → `OK`.

The label and its glyph keep the adaptive system menu-bar color (white in a dark menu bar), including the done/OK state. The tooltip shows the overtime duration when the day is done, and the remaining duration otherwise.

Right-click (or control-click) on the menu bar item opens a menu with Quit.

- 2xx HTML is the expired-session login page (auth, `!`); 2xx JSON is the only success.
  A 2xx with no or an unexpected content type is an outage, and a 5xx always stays an outage.
- Outage and auth are distinct: an outage hides the day, shows an orange popover
  ("ADP indisponible (502)", "Réessayer") and keeps `lastSyncAt`.
- Retry backoff while down: 30 s, 60 s, 120 s, 240 s, then 300 s.
  A successful probe restores the normal cadence; "Réessayer" probes immediately.

## 6. Popover visualizations (derived views, no rule change)

Both are **views of the same `DayResult`**; they never recompute `worked`, `remaining`, `lunchDetected` or the suggestion.
- Ring gauge: `worked / target` clamped 0–1, green once `remaining == 0`, full when `target == 0`.
- Ring center: duration figure + caption — `3h45` + "Restant" while work remains,
  `10m` + "Supplémentaire" once done (green). Within ±10 min of the target, the
  caption is "Atteint". Same `formatDuration` as everywhere (`7h24`, `45m`).
- Hero right column: "Fin de journée" + end-of-day time as the 22 pt headline,
  worked figure + "sur 7h24 de cible" underneath. `--:--` when unknown.
- Timeline span: first punch → EOD ("Fin de journée"). While open, the axis ends at
  `max(now, suggestedClockOut)`. A reached target has no suggestion and ends the axis at now.
  Once closed, it ends at the last punch. §2 pairs and the open period blue, lunch gap orange,
  other breaks gray.
- Timeline projection: while open, last punch → now is solid blue. Now → axis end is blue at
  35 % opacity. The projected part has no end label; the hero shows the EOD time.
- Timeline labels: times above the track (clock-in leading, every break start at its x, last punch at its position while open — not at the right edge — and trailing once closed);
  durations below, each at its break's start x (lunch duration in orange, other breaks neutral gray).
- Timeline hover: hovering a segment shows its length in a floating capsule over the track;
  hovering a top-row time shows the punch direction, its times and the length. The automatic
  lunch block keeps its tooltip (time range, label and duration) and shows its visible duration
  in the same hover capsule.
- Automatic lunch: hatched orange block; the "Pause auto" caption is shown only when no lunch was punched.
  - Shown when `lunchDetected == nil` and (`lunchAdjust > 0` or the morning-anticipation case
    holds: `open`, `startedBeforeLunch`, `now < lunchEndMinutes`): block at 12:00 spanning
    `lunchMinutes` (lunch deducted automatically or anticipated).
  - A detected lunch shorter than `lunchMinutes` shows the missing minutes hatched right after
    the punched gap (`times[lunchGapIndex + 1]` → `+ lunchAdjust`), clipped at the axis end. No caption.
- Lunch return row: shown while clocked out after a lunch clock-out (last punch in 11:30–14:15,
  day started before 14:15). `Retour possible à HH:MM` until the return time, then
  `Retour possible depuis HH:MM` with no reminder button.
  - `Me rappeler` schedules one sound notification at last punch + `lunchMinutes`.
  - The `Rappel de reprise` setting schedules it automatically on every lunch clock-out.
  - A successful punch, a new open day, logout or a lunch setting change cancels or
    reschedules the reminder as in §4.
- Duplicated arithmetic (display only): timeline lunch-gap identification mirrors §2's
  "longest out→in gap touching the window", cross-checked against `lunchDetected`.
- "Fin de journée" (hero headline): `suggestedClockOut` while open and short of target, else the last punch.
- Overnight spans not drawn (same limitation as §2).
- Palette is **always dark**, from `docs/designs/punch-assist-revised-popover.html`, whatever the system appearance:
  card `#1d1d20`, text `#f2f2f4` / `#a9a9b2`, blue `#4f9bff`, green `#34c759`, orange `#f5a524`.
  This palette applies to the popover and its in-popover Settings and ADP account pages.
  There is no separate Settings window and no system-appearance variant.

## 7. Pay period

- A pay period lasts 28 days and ends on Friday evening.
- Known period end: **Friday 4 December 2026**. Every end date is that day plus or minus a multiple of 28 days. No date is read from the ADP payload.
- The popover shows the days left next to the "Débit crédit" balance: "Fin aujourd'hui" (0), "Fin demain" (1), "Fin dans 3 j" (n).
- Implementation: `native-app/ADPCore/Sources/ADPCore/PayPeriod.swift`. `ADPCoreTests/PayPeriodTests.swift` pins the anchor, both sides of the cycle, day granularity and two full cycles.

## 8. Débit crédit balance

- The balance is signed minutes. `DebitCredit.minutes` holds the value.
- The text uses the global duration format, behind its sign: "+8h04", "-3h15", "+45m", "+0m".
- Color rule, inclusive at 30:
  - `-30...30` → green `Palette.green` (balanced).
  - Below `-30` → red `Palette.danger` (deficit).
  - Above `+30` → normal text color `Palette.textPrimary` (surplus).
- Implementation: `DebitCredit` in `AdpClient.swift`. `ADPCoreTests/DebitCreditTests.swift` pins the text and the boundaries.
