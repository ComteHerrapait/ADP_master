// AdpClient.swift — URLSession client for mon.adp.com.
//
// Transport for the endpoints the app needs: cookie check, identity/version
// discovery, clock-entries and punch.
//
// Security rules (non-negotiable):
//   • Never read, store, log or persist a password — authentication is the
//     OS cookie store only.
//   • Never log cookie VALUES. `EMEASMSESSION` is only ever reported as a bool.
//     `XSRF-TOKEN` is read solely to fill the `x-xsrf-token` header on POSTs.
//
// Everything that can be tested without a network lives in pure static
// functions (`punchPayload`, `interpretPunch`, `deriveAppOid`, …).

import Foundation

// MARK: - Failure classification

/// Why a call failed, at the granularity the app reacts to: an auth problem
/// (ask for a login) versus ADP not answering (wait and retry, never log in).
public enum AdpFailure: String, Equatable, Sendable {
    /// 2xx with a JSON body.
    case none
    /// 401/403 or a login redirect: the session must be re-established.
    case auth
    /// ADP or the network is unavailable (5xx, timeout, unexpected 2xx body).
    case unavailable

    /// Pure classification of one response.
    ///
    /// `mon.adp.com` answers an expired session with a redirect to its login
    /// page, whose final response is `200 text/html`: that is an auth failure,
    /// not an outage. A 2xx JSON body is the only success; a 2xx with no or an
    /// unexpected content type is an outage. 5xx/429/408/0 never reach the 2xx
    /// branch, so an HTML 502 always stays `.unavailable`.
    public static func classify(status: Int, contentType: String?) -> AdpFailure {
        switch status {
        case 302, 303, 307, 308, 401, 403:
            return .auth
        case 200..<300:
            let type = (contentType ?? "").lowercased()
            if type.contains("json") { return .none }
            // The login page is served as HTML with a 200 after the redirect.
            if type.contains("html") { return .auth }
            return .unavailable
        default:
            return .unavailable
        }
    }

    /// True when the media type is an HTML page (`text/html`, XHTML).
    public static func isHTML(_ contentType: String?) -> Bool {
        (contentType ?? "").lowercased().contains("html")
    }

    /// First `<title>` of an HTML body, tags/entities stripped and whitespace
    /// collapsed, capped at 80 characters. Diagnostics only: never the body,
    /// never cookies or tokens. nil when there is no usable title.
    public static func htmlTitle(from data: Data) -> String? {
        guard let html = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1)
        else { return nil }
        return htmlTitle(fromHTML: html)
    }

    /// String form of `htmlTitle(from:)`, exposed so tests need no bytes.
    public static func htmlTitle(fromHTML html: String) -> String? {
        guard let open = html.range(of: "<title", options: .caseInsensitive),
              let openEnd = html.range(of: ">", range: open.upperBound..<html.endIndex),
              let close = html.range(of: "</title>", options: .caseInsensitive,
                                     range: openEnd.upperBound..<html.endIndex)
        else { return nil }

        let stripped = String(html[openEnd.upperBound..<close.lowerBound])
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let decoded = stripped
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")

        // Drop control characters, then collapse every whitespace run to one space.
        let visible = decoded.components(separatedBy: .controlCharacters).joined()
        let collapsed = visible
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        return String(collapsed.prefix(80))
    }
}

// MARK: - Transport result types

/// Result of one HTTP call.
public struct AdpHTTPResult {
    /// 0 when the request never produced a response (network error / timeout).
    public let status: Int
    /// True for HTTP 2xx.
    public let ok: Bool
    public let json: Any?
    /// "timeout" or a description; nil on a received response.
    public let error: String?
    /// Raw `Content-Type` header, nil when the response had none.
    public let contentType: String?
    /// Auth vs outage, derived from `status`/`contentType`.
    public let failure: AdpFailure
    /// Sanitized `<title>` of an HTML error page (diagnostics only).
    public let htmlTitle: String?
}

/// Result of `GET /time/v2/workers/{aoid}/clock-entries`.
public struct StatusResult {
    public let entries: [ClockEntry]
    /// A 2xx JSON body containing a `clockEntries` array = session is valid.
    public let valid: Bool
    public let httpStatus: Int
    /// Why the probe failed; `.none` only when `valid` is true.
    public let failure: AdpFailure

    /// Public so the app can publish the very same "no session" shape as a
    /// failed probe (explicit sign-out) without running a network round-trip.
    /// `failure` defaults to `.auth`: that app-made shape always means
    /// "logged out", never a transport error.
    public init(entries: [ClockEntry], valid: Bool, httpStatus: Int, failure: AdpFailure = .auth) {
        self.entries = entries
        self.valid = valid
        self.httpStatus = httpStatus
        self.failure = failure
    }
}

/// Full outcome of `punch()`, including the timestamp that was sent so a caller
/// can reconcile after a timeout (double-punch protection).
public struct PunchResult: Equatable {
    public let ok: Bool
    public let status: Int?
    /// "not_complete", "session_expired", "no_xsrf", "timeout", … ; nil on success.
    public let error: String?
    /// The `entryDateTime` that was sent.
    public let entryDateTime: String
}

/// Signed "Débit crédit" balance, in minutes.
public struct DebitCredit: Equatable, Sendable {
    public enum Tone: Equatable, Sendable { case deficit, balanced, surplus }
    public let minutes: Int

    public init(minutes: Int) {
        self.minutes = minutes
    }

    /// Signed text in the global duration format: 484 → "+8h04", -195 → "-3h15",
    /// 45 → "+45m", 0 → "+0m".
    public var text: String {
        (minutes < 0 ? "-" : "+") + DayCore.formatDuration(abs(minutes))
    }

    /// -30...30 is balanced. Below is deficit. Above is surplus.
    public var tone: Tone {
        if minutes < -30 { return .deficit }
        if minutes > 30 { return .surplus }
        return .balanced
    }
}

/// Result of `GET /time/v3/workers/{aoid}/time-off-balances`.
public struct TimeOffBalancesResult: Equatable, Sendable {
    /// HTTP 2xx **and** a parseable JSON body.
    public let ok: Bool
    /// Signed "Débit crédit" balance; nil when not found.
    public let debitCredit: DebitCredit?
    /// Every time-off policy name in the payload (diagnostics).
    public let names: [String]
}

// MARK: - Client

public final class AdpClient: @unchecked Sendable {

    // MARK: Constants (validated against a live session 2026-11-02)

    public static let baseURLString = "https://mon.adp.com"
    public static let referer = "https://mon.adp.com/static/redbox/"
    public static let fallbackAppOid = "RDBX:2026.02"
    public static let punchPath = "/events/time/v1/clock.punch"
    public static let versionPath = "/redboxapi/core/v1/version"
    public static let identityPath = "/redboxapi/identity/v1/self?isFuse=true"
    public static let sessionCookieName = "EMEASMSESSION"
    public static let xsrfCookieName = "XSRF-TOKEN"
    public static let defaultTimeout: TimeInterval = 10

    /// UserDefaults keys for the cached discovery values.
    public static let appOidDefaultsKey = "appOid"
    public static let associateOIDDefaultsKey = "aoid"

    private let baseURL: URL
    private let session: URLSession
    private let defaults: UserDefaults
    private let cookieStorage: HTTPCookieStorage

    public init(
        session: URLSession = .shared,
        defaults: UserDefaults = .standard,
        cookieStorage: HTTPCookieStorage = .shared,
        baseURL: URL = URL(string: AdpClient.baseURLString)!
    ) {
        self.session = session
        self.defaults = defaults
        self.cookieStorage = cookieStorage
        self.baseURL = baseURL
    }

    // MARK: - Cookies (names / presence only)

    /// `XSRF-TOKEN` value for the `x-xsrf-token` header (never logged/persisted).
    /// First tries the exact origin, then falls back to a domain-wide sweep of
    /// `.adp.com`.
    public func xsrfToken() -> String? {
        let xsrf = (cookieStorage.cookies(for: baseURL) ?? []).first { $0.name == AdpClient.xsrfCookieName }?.value
            ?? (cookieStorage.cookies ?? []).first { $0.name == AdpClient.xsrfCookieName }?.value
        return (xsrf ?? "").isEmpty ? nil : xsrf
    }

    // MARK: - Transport

    /// One request, no identity resolution (guards against the
    /// `fetch → appOid → fetch` recursion).
    public func fetch(
        path: String,
        method: String = "GET",
        body: [String: Any]? = nil,
        xsrf: String? = nil
    ) async -> AdpHTTPResult {
        let appOid = await self.appOid()
        let bodyData = body.flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]) }
        return await send(path: path, method: method, bodyData: bodyData, xsrf: xsrf, appOid: appOid)
    }

    private func send(
        path: String,
        method: String,
        bodyData: Data?,
        xsrf: String?,
        appOid: String
    ) async -> AdpHTTPResult {
        guard let url = URL(string: path, relativeTo: baseURL) else {
            return AdpHTTPResult(
                status: 0,
                ok: false,
                json: nil,
                error: "bad_url",
                contentType: nil,
                failure: .unavailable,
                htmlTitle: nil
            )
        }

        var request = URLRequest(url: url.absoluteURL)
        request.httpMethod = method
        request.timeoutInterval = AdpClient.defaultTimeout
        request.setValue("application/json", forHTTPHeaderField: "accept")
        request.setValue(appOid, forHTTPHeaderField: "consumerappoid")
        request.setValue("employee", forHTTPHeaderField: "rolecode")
        request.setValue("no-cache", forHTTPHeaderField: "cache-control")
        request.setValue("no-cache", forHTTPHeaderField: "pragma")
        request.setValue(AdpClient.referer, forHTTPHeaderField: "referer")
        if method != "GET" {
            request.setValue("application/json", forHTTPHeaderField: "content-type")
            request.setValue(AdpClient.baseURLString, forHTTPHeaderField: "origin")
            if let xsrf, !xsrf.isEmpty {
                request.setValue(xsrf, forHTTPHeaderField: "x-xsrf-token")
            }
        }
        request.httpBody = bodyData

        do {
            let (data, response) = try await session.data(for: request)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            let contentType = http?.value(forHTTPHeaderField: "Content-Type")
            let failure = AdpFailure.classify(status: status, contentType: contentType)
            let json: Any? = data.isEmpty ? nil : try? JSONSerialization.jsonObject(with: data)
            // HTML error pages carry a useful `<title>` (e.g. "Bad Gateway").
            // Only that sanitized line is logged — never the body.
            let title = AdpFailure.isHTML(contentType) ? AdpFailure.htmlTitle(from: data) : nil
            let titleDetail = title.map { " · title \"\($0)\"" } ?? ""
            AdpClient.log(
                "[client] \(method) \(path) → HTTP \(status) · JSON \(json != nil ? "yes" : "no")\(titleDetail)"
            )
            return AdpHTTPResult(
                status: status,
                ok: (200..<300).contains(status),
                json: json,
                error: nil,
                contentType: contentType,
                failure: failure,
                htmlTitle: title
            )
        } catch {
            let isTimeout = (error as? URLError)?.code == .timedOut
            let message = isTimeout ? "timeout" : String(describing: error)
            AdpClient.log("[client][error] \(method) \(path) → \(message)")
            return AdpHTTPResult(
                status: 0,
                ok: false,
                json: nil,
                error: message,
                contentType: nil,
                failure: .unavailable,
                htmlTitle: nil
            )
        }
    }

    // MARK: - Diagnostics

    /// One line per event, method/path/status only. `fflush` so the lines survive
    /// a GUI launch (stdout is a pipe, not a tty).
    private static func log(_ line: String) {
        print(line)
        fflush(stdout)
    }

    // MARK: - Identity / version discovery

    /// GET /redboxapi/core/v1/version → `ui.version` "2026.02.2.2" → "RDBX:2026.02".
    /// Cached in UserDefaults under "appOid".
    public func appOid() async -> String {
        if let stored = defaults.string(forKey: AdpClient.appOidDefaultsKey), !stored.isEmpty {
            return stored
        }

        let result = await send(
            path: AdpClient.versionPath,
            method: "GET",
            bodyData: nil,
            xsrf: nil,
            appOid: AdpClient.fallbackAppOid
        )
        let resolved = AdpClient.deriveAppOid(fromVersionJSON: result.json) ?? AdpClient.fallbackAppOid
        defaults.set(resolved, forKey: AdpClient.appOidDefaultsKey)
        return resolved
    }

    /// GET /redboxapi/identity/v1/self?isFuse=true → `associateoid`.
    /// Cached in UserDefaults under "aoid". When the payload carries no id, the
    /// failure is logged (message only) and `""` is returned; the empty value is
    /// never cached, so a later call retries the lookup. Callers treat `""` as
    /// "no usable account", which is what a failed fetch actually means.
    public func associateOID() async -> String {
        let stored = storedAssociateOID()
        if !stored.isEmpty {
            return stored
        }

        let result = await fetch(path: AdpClient.identityPath, method: "GET")
        guard let resolved = AdpClient.deriveAssociateOID(fromSelfJSON: result.json) else {
            AdpClient.log("[client][error] identity payload has no associateoid (HTTP \(result.status)) — account id unresolved")
            return ""
        }
        setAssociateOID(resolved)
        return resolved
    }

    // MARK: - Account id storage (settings override + /self auto-fill)

    /// The stored account id, trimmed; `""` when nothing is stored.
    /// Because `associateOID()` returns it first, a stored value always wins
    /// over the `/self` payload — that is what makes a manual edit stick.
    public func storedAssociateOID() -> String {
        (defaults.string(forKey: AdpClient.associateOIDDefaultsKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Persists `raw` as the account id (whitespace trimmed). An empty or
    /// whitespace-only value clears the stored one instead, so the next
    /// `associateOID()` call resolves it again from `/self`.
    /// Returns what was stored (`""` when cleared).
    @discardableResult
    public func setAssociateOID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearAssociateOID()
            return ""
        }
        defaults.set(trimmed, forKey: AdpClient.associateOIDDefaultsKey)
        return trimmed
    }

    /// Forgets the stored account id (a missing value is a silent success).
    public func clearAssociateOID() {
        defaults.removeObject(forKey: AdpClient.associateOIDDefaultsKey)
    }

    // MARK: - Status

    /// GET clock-entries. `valid` = 2xx + JSON containing a `clockEntries` array.
    public func status() async -> StatusResult {
        let aoid = await associateOID()
        let result = await fetch(path: "/time/v2/workers/\(aoid)/clock-entries")
        let parsed = AdpClient.parseClockEntries(json: result.json)
        let entries = parsed ?? []
        let valid = result.ok && parsed != nil
        // A 2xx without the expected payload is a service problem, never auth.
        let failure: AdpFailure = valid ? .none
            : (result.failure == .none ? .unavailable : result.failure)
        AdpClient.log(
            "[client] status valid: \(valid) · entries: \(entries.count) · failure: \(failure.rawValue)"
        )
        return StatusResult(
            entries: entries,
            valid: valid,
            httpStatus: result.status,
            failure: failure
        )
    }

    // MARK: - Time off balances

    /// GET time-off-balances. Read endpoint: same headers as every other GET, no
    /// XSRF needed. Schema in PROTOCOL.md §5; parsed by `extractDebitCredit`.
    ///
    /// Diagnostics: exactly one line, balance NAMES only — never cookies, tokens
    /// or the raw body.
    public func timeOffBalances() async -> TimeOffBalancesResult {
        let aoid = await associateOID()
        let result = await fetch(path: "/time/v3/workers/\(aoid)/time-off-balances")
        let parsed = AdpClient.extractDebitCredit(fromJSON: result.json)
        AdpClient.log(
            "[client] time-off-balances → HTTP \(result.status) · balances: [\(parsed.names.joined(separator: ", "))]"
        )
        guard result.ok, result.json != nil else {
            return TimeOffBalancesResult(ok: false, debitCredit: nil, names: [])
        }
        return TimeOffBalancesResult(ok: true, debitCredit: parsed.debitCredit, names: parsed.names)
    }

    // MARK: - Punch

    /// POST clock.punch. One `entryDateTime` per attempt, built from local time.
    public func punch(now: Date = Date(), timeZone: TimeZone = .current) async -> PunchResult {
        let entryDateTime = DayCore.localISO(date: now, timeZone: timeZone)
        guard let xsrf = xsrfToken() else {
            return PunchResult(ok: false, status: nil, error: "no_xsrf", entryDateTime: entryDateTime)
        }

        let aoid = await associateOID()
        let payload = AdpClient.punchPayload(associateOID: aoid, entryDateTime: entryDateTime)
        let result = await fetch(path: AdpClient.punchPath, method: "POST", body: payload, xsrf: xsrf)
        if AdpClient.interpretPunch(status: result.status, json: result.json) {
            return PunchResult(ok: true, status: result.status, error: nil, entryDateTime: entryDateTime)
        }
        return PunchResult(
            ok: false,
            status: result.status,
            error: AdpClient.punchError(status: result.status),
            entryDateTime: entryDateTime
        )
    }

    // MARK: - Pure helpers (unit-tested, no network)

    /// `clockEntries[].entryDateTime` (malformed items skipped); nil when the
    /// body has no `clockEntries` array, i.e. the session is not valid.
    public static func parseClockEntries(json: Any?) -> [ClockEntry]? {
        guard let raw = (json as? [String: Any])?["clockEntries"] as? [Any] else { return nil }
        return raw.compactMap { item in
            guard let dict = item as? [String: Any],
                  let iso = dict["entryDateTime"] as? String else { return nil }
            return ClockEntry(entryDateTime: iso)
        }
    }

    /// Failed punch → error code. Auth failures ask for a login; 5xx, 408, 429
    /// and status 0 are `server_unavailable` because the punch may have landed
    /// (the caller reconciles via clock-entries, never re-POSTs); anything else
    /// is a definitive `not_complete`.
    public static func punchError(status: Int) -> String {
        switch status {
        case 302, 401, 403:
            return "session_expired"
        case 0, 408, 429, 500..<600:
            return "server_unavailable"
        default:
            return "not_complete"
        }
    }

    /// Punch payload for `aoid`: the exact keys, nesting and values ADP expects.
    public static func punchPayload(associateOID: String, entryDateTime: String) -> [String: Any] {
        [
            "events": [
                [
                    "originator": ["deviceID": "MyADP"],
                    "data": [
                        "transform": ["clockEntry": ["entryDateTime": entryDateTime]],
                        "eventContext": ["associateOID": associateOID],
                    ],
                    "serviceCategoryCode": ["codeValue": "time"],
                    "eventNameCode": ["codeValue": "clock.punch,clockOffline.punch,crewClock.punch"],
                ]
            ]
        ]
    }

    /// Punch success = response `ok` (2xx) **and**
    /// `events[0].eventStatusCode.codeValue == "complete"`. On failure the caller
    /// reports "not_complete" (or the session-expired mapping).
    public static func interpretPunch(status: Int?, json: Any?) -> Bool {
        let isSuccessStatus = status.map { (200..<300).contains($0) } ?? false
        let isComplete =
            ((json as? [String: Any])?["events"] as? [Any])?
                .first
                .flatMap { $0 as? [String: Any] }
                .flatMap { $0["eventStatusCode"] as? [String: Any] }?["codeValue"] as? String
            == "complete"
        return isSuccessStatus && isComplete
    }

    /// "2026.02.2.2" → "RDBX:2026.02". Nil when the version is missing or has
    /// fewer than two components (JS would produce "RDBX:2026.undefined").
    public static func deriveAppOid(fromVersionJSON json: Any?) -> String? {
        guard let root = json as? [String: Any],
              let ui = root["ui"] as? [String: Any],
              let version = ui["version"] as? String else { return nil }
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return nil }
        return "RDBX:\(parts[0]).\(parts[1])"
    }

    /// `associateoid` from the identity payload (top level).
    public static func deriveAssociateOID(fromSelfJSON json: Any?) -> String? {
        guard let root = json as? [String: Any],
              let aoid = root["associateoid"] as? String,
              !aoid.isEmpty else { return nil }
        return aoid
    }

    // MARK: - Time off balances parsing (pure, no network)

    /// Parses `timeOffBalances[].timeOffPolicyBalances[]` (JSONSerialization shapes).
    ///
    /// - `names`: every policy `longName` (else `shortName`), deduplicated. Diagnostics only.
    /// - `debitCredit`: signed minutes of the "Débit crédit" policy (name contains
    ///   "debit"/"credit", case/diacritic-insensitive; else codeValue "MOB120"), from its
    ///   `available` balance (else the first) `totalTime.timeValue` (hours:minutes, or
    ///   whole minutes without a colon).
    ///
    /// Unparseable / missing → `(nil, [])` / nil `debitCredit`.
    public static func extractDebitCredit(fromJSON json: Any?) -> (debitCredit: DebitCredit?, names: [String]) {
        let policies = ((json as? [String: Any])?["timeOffBalances"] as? [[String: Any]] ?? [])
            .flatMap { $0["timeOffPolicyBalances"] as? [[String: Any]] ?? [] }
        func code(_ policy: [String: Any]) -> [String: Any] { policy["timeOffPolicyCode"] as? [String: Any] ?? [:] }
        func name(_ policy: [String: Any]) -> String? { (code(policy)["longName"] ?? code(policy)["shortName"]) as? String }

        var names: [String] = []
        for case let label? in policies.map(name) where !names.contains(label) { names.append(label) }

        let isDebitCredit = { (policy: [String: Any]) -> Bool in
            let normalized = (name(policy) ?? "").folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            return normalized.contains("debit") || normalized.contains("credit")
        }
        guard let policy = policies.first(where: isDebitCredit)
                ?? policies.first(where: { code($0)["codeValue"] as? String == "MOB120" }),
              let balances = policy["policyBalances"] as? [[String: Any]],
              let balance = balances.first(where: {
                  ($0["balanceTypeCode"] as? [String: Any])?["codeValue"] as? String == "available"
              }) ?? balances.first
        else { return (nil, names) }

        guard let value = (balance["totalTime"] as? [String: Any])?["timeValue"] as? String,
              let minutes = AdpClient.debitCreditMinutes(value)
        else { return (nil, names) }
        return (DebitCredit(minutes: minutes), names)
    }

    /// Signed ADP balance → minutes. "HH:MM" uses `DayCore.parseHHMM`; a value
    /// without a colon is whole minutes ("-8" → -8). A bad value returns nil.
    static func debitCreditMinutes(_ value: String) -> Int? {
        let negative = value.hasPrefix("-")
        let digits = negative || value.hasPrefix("+") ? String(value.dropFirst()) : value
        guard !digits.isEmpty else { return nil }
        let magnitude: Int
        if digits.contains(":") {
            magnitude = DayCore.parseHHMM(digits)
        } else {
            guard let parsed = Int(digits) else { return nil }
            magnitude = parsed
        }
        return negative ? -magnitude : magnitude
    }
}
