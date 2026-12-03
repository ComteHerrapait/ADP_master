# ADP API protocol (mon.adp.com) — source of truth

French/EMEA stack: sign-in host `online.emea.adp.com`, portal/API host `mon.adp.com`.
The US stack (`my.adp.com`) is irrelevant.

## 1. Identity constants

| Constant | Value |
|---|---|
| Username / associateOID | `abc123xyz` |
| Organization | `<ORG_UUID>` — ADP organization UUID, discovered at runtime |
| Product | `2e5003de-7304-43fa-b452-8bf3b24c8cb0` |
| Auth | `PASSWORD_ONLY`, realm `ESI`, apps `["LSPRH","RDBX"]` |

Sign-in URL: `https://online.emea.adp.com/signin/v1` plus these query params.

| Param | Value |
|---|---|
| `APPID` | `MonADP` |
| `productId` | `2e5003de-7304-43fa-b452-8bf3b24c8cb0` |
| `returnURL` | `https://mon.adp.com/static/redbox/` |
| `callingAppId` | `MonADP` |
| `organizationId` | `<ORG_UUID>` |
| `TARGET` | `-SM-https://mon.adp.com/static/redbox/` |

## 2. Sign-in (in a real browser engine only)

1. `GET online.emea.adp.com/signin/v1?...` → `ak_bmsc` (Akamai Bot Manager session cookie).
2. `GET /csrf` → `XSRF-TOKEN=<uuid>; Domain=.adp.com; Secure`.
3. `POST /api/sign-in-service/v1/sign-in.start` (x-xsrf-token, `uvpaa: true`, x-requested-with) → `bm_sv`, session JWE#1.
4. `POST …/sign-in.account.identify` (x-xsrf-token + BMP sensor headers `x-zuy25qsg-a/b/c/d/f/z`, from obfuscated JS) → JWE#2.
5. `POST …/sign-in.challenge.respond` (password + BMP sensors) → access token, plus this cookie:
   `Set-Cookie: EMEASMSESSION=…; Domain=adp.com; Secure; HttpOnly; SameSite=Lax`
6. Navigate to `mon.adp.com/static/redbox/` → EMEASMSESSION re-set on `.adp.com`.

**Rules:**

- BMP sensor headers are mandatory (obfuscated JS, real engine). `uvpaa: true` does **not** bypass them.
- Never re-implement this flow. Legit sources: an already logged-in browser session, or a real `WKWebView` login.
- Auto-login fills the form from the app's own Keychain item.
- Form = **two-step React SPA in one document** (no navigation between steps).
  - Screen 1 `#login-form_username` + Next `#verifUseridBtn`, XHR `sign-in.account.identify`.
  - Screen 2 `#login-form_password` + Sign in `#signBtn`.
- It fills each screen, clicks with delays (0.5 s / 0.8 s), polls for the next screen. Real navigation, BMP passes.
- Instant filling is a *risk factor* in bot scoring; no click retries.
- Any failure/timeout falls back to a clean manual login page (fields cleared, no injection that window).
- `adp_user_id` ("remember user ID") makes the SPA skip the username screen.
  - User lands on the password screen: no username field in the DOM, no Next click.
  - Capture/auto-fill seeds the cached associateOID and handles a password-only first screen.
- After login only `EMEASMSESSION` + `XSRF-TOKEN` (plain UUID, JS-readable). No refresh: dies after hours.
- `WKWebView` passes BMP. Gotcha: its store does NOT mirror cookies into `NSHTTPCookieStorage` here.
  - The app hands `.adp.com` cookies to `HTTPCookieStorage.shared` itself (values only).
  - Code: `native-app/Sources/ADPMaster/LoginFlow.swift`.

## 3. Data-plane requests (mon.adp.com)

Every API call:

```http
accept: application/json
cache-control: no-cache
consumerappoid: RDBX:2026.02
rolecode: employee
referer: https://mon.adp.com/static/redbox/
cookie: EMEASMSESSION=<session>
```

- `consumerappoid`: discover via `GET /redboxapi/core/v1/version` → `ui.version` (`"2026.02.2.2"` → `"RDBX:2026.02"`). Fallback: above.
- The cookie is attached automatically by the OS cookie store.

POSTs additionally send:

```http
content-type: application/json
origin: https://mon.adp.com
x-xsrf-token: <XSRF-TOKEN cookie value>
```

## 4. Punch — `POST https://mon.adp.com/events/time/v1/clock.punch` (ADP infers direction)

```json
{"events":[{
  "originator":{"deviceID":"MyADP"},
  "data":{"transform":{"clockEntry":{"entryDateTime":"2026-11-02T12:00:00+01:00"}},
          "eventContext":{"associateOID":"abc123xyz"}},
  "serviceCategoryCode":{"codeValue":"time"},
  "eventNameCode":{"codeValue":"clock.punch,clockOffline.punch,crewClock.punch"}}]}
```

- `entryDateTime`: **local ISO with offset**, computed from local time.
- The server **truncates to the minute** and stores only what we send (custom time: BUSINESS-RULES §3).
- Success = HTTP 200 + `events[0].eventStatusCode.codeValue == "complete"`.
- `GET /events/time/v1/clock.punch/meta` is UI metadata, not a prerequisite.

## 5. Read endpoints

| Endpoint | Returns |
|---|---|
| `GET /time/v2/workers/abc123xyz/clock-entries` | `{"clockEntries":[{"entryDateTime":"…","actionCode":{…}}]}`, chronological |
| `GET /redboxapi/identity/v1/self?isFuse=true` | `associateoid` |
| `GET /redboxapi/core/v1/version` | `{"ui":{"version":"2026.02.2.2"}}` |
| `GET /core/v1/user-profile` | entitlement graph |
| `GET /time/v2/workers/abc123xyz/time-cards` | time cards — not yet captured |
| `GET /time/v3/workers/abc123xyz/time-off-balances` | leave/time-off balances (in use) |
| `GET /time/v3/workers/abc123xyz/time-off-requests` | leave requests — out of scope |

- Session checks: any JSON 200 for `clock-entries`; `resp.ok` for `user-profile`.

`time-off-balances` shape:

```
timeOffBalances[].timeOffPolicyBalances[].{timeOffPolicyCode{codeValue,longName,shortName},
  policyBalances[].{totalQuantity{quantityValue,unitTimeCode.codeValue}
  | totalTime{timeValue,nameCode.codeValue}, balanceTypeCode.codeValue}}
```

- `balanceTypeCode.codeValue`: `available` / `earned` / `taken`.

- "Débit crédit" = policy `MOB120`, `totalTime` e.g. `"08:04"` `hour` (may be negative).
- The client matches it by name (case/diacritic-insensitive "debit"/"credit"), fallback `MOB120`.
- It takes the `available` balance and shows it signed in the popover, in the global duration format ("+8h04" / "-3h15").
- Policy names are logged for diagnostics — names only, never cookies/tokens.

## 6. Observed data rules

- Timestamps use the local offset (`+01:00`/`+02:00`), not Zulu. Day filter = local date string.
- No server-side rounding or lunch auto-deduction: lunch/target logic is ours (BUSINESS-RULES).
