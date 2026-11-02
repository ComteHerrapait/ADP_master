// AdpClient.swift — URLSession client for mon.adp.com.
//
// Port of the transport used by poc-extension/background.js (`fetchRaw`,
// `getAppOid`, `getAoid`, `buildStatus`, `punchPayload`, `interpretPunch`).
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

// MARK: - Transport result types

/// Result of one HTTP call, shaped like background.js `fetchRaw`.
public struct AdpHTTPResult {
    /// 0 when the request never produced a response (network error / timeout).
    public let status: Int
    /// Mirrors `Response.ok` in the extension (HTTP 2xx).
    public let ok: Bool
    public let json: Any?
    public let text: String
    /// "timeout" or a description; nil on a received response.
    public let error: String?

    public init(status: Int, ok: Bool, json: Any?, text: String, error: String?) {
        self.status = status
        self.ok = ok
        self.json = json
        self.text = text
        self.error = error
    }
}

/// Cookie presence + the XSRF value needed for POST headers (never logged).
public struct CookieSnapshot {
    public let hasSession: Bool
    public let hasXsrf: Bool
    /// Secret-ish: only used to set `x-xsrf-token`. Do not log or persist.
    public let xsrfToken: String?

    public init(hasSession: Bool, hasXsrf: Bool, xsrfToken: String?) {
        self.hasSession = hasSession
        self.hasXsrf = hasXsrf
        self.xsrfToken = xsrfToken
    }
}

/// Result of `GET /time/v2/workers/{aoid}/clock-entries`.
public struct StatusResult {
    public let entries: [ClockEntry]
    /// A 2xx JSON body containing a `clockEntries` array = session is valid.
    public let valid: Bool
    public let httpStatus: Int

    public init(entries: [ClockEntry], valid: Bool, httpStatus: Int) {
        self.entries = entries
        self.valid = valid
        self.httpStatus = httpStatus
    }
}

/// Verdict for one punch attempt (background.js `interpretPunch`).
public struct PunchVerdict: Equatable {
    public let ok: Bool
    public let status: Int?
    public let error: String?

    public init(ok: Bool, status: Int?, error: String?) {
        self.ok = ok
        self.status = status
        self.error = error
    }
}

/// Full outcome of `punch()`, including the timestamp that was sent so a caller
/// can reconcile after a timeout (double-punch protection, extension parity).
public struct PunchResult: Equatable {
    public let ok: Bool
    public let status: Int?
    /// "not_complete", "session_expired", "no_xsrf", "timeout", … ; nil on success.
    public let error: String?
    /// The `entryDateTime` that was sent.
    public let entryDateTime: String

    public init(ok: Bool, status: Int?, error: String?, entryDateTime: String) {
        self.ok = ok
        self.status = status
        self.error = error
        self.entryDateTime = entryDateTime
    }
}

/// Result of `GET /time/v3/workers/{aoid}/time-off-balances`.
public struct TimeOffBalancesResult: Equatable, Sendable {
    /// HTTP 2xx **and** a parseable JSON body.
    public let ok: Bool
    /// Display string for the "Débit crédit" balance; nil when not found.
    public let debitCredit: String?
    /// Every balance-name-ish string seen while walking the JSON (diagnostics).
    public let names: [String]

    public init(ok: Bool, debitCredit: String?, names: [String]) {
        self.ok = ok
        self.debitCredit = debitCredit
        self.names = names
    }
}

// MARK: - Client

public final class AdpClient: @unchecked Sendable {

    // MARK: Constants (validated against a live session 2026-11-02)

    public static let baseURLString = "https://mon.adp.com"
    public static let referer = "https://mon.adp.com/static/redbox/"
    public static let fallbackAppOid = "RDBX:2026.02"
    public static let fallbackAssociateOID = "ldelcroix-hwx"
    public static let punchPath = "/events/time/v1/clock.punch"
    public static let versionPath = "/redboxapi/core/v1/version"
    public static let identityPath = "/redboxapi/identity/v1/self?isFuse=true"
    public static let sessionCookieName = "EMEASMSESSION"
    public static let xsrfCookieName = "XSRF-TOKEN"
    public static let defaultTimeout: TimeInterval = 10

    /// Diagnostics switch (M3 bug hunt). Logs method/path/status only — never
    /// headers, cookies, tokens or bodies.
    public static var loggingEnabled = true

    /// UserDefaults keys mirroring the extension's `chrome.storage.local` keys.
    public static let appOidDefaultsKey = "appOid"
    public static let associateOIDDefaultsKey = "aoid"

    private let baseURL: URL
    private let session: URLSession
    private let defaults: UserDefaults
    private let cookieStorage: HTTPCookieStorage
    private let identityCache = IdentityCache()

    /// Actor holding just the discovered strings, so the class stays free of
    /// locks while remaining safe to share.
    private actor IdentityCache {
        private var appOid: String?
        private var associateOID: String?

        func appOidValue() -> String? { appOid }
        func store(appOid value: String) { appOid = value }
        func associateOIDValue() -> String? { associateOID }
        func store(associateOID value: String) { associateOID = value }
    }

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

    /// Reads `EMEASMSESSION` (presence only) and `XSRF-TOKEN` (value for headers).
    /// First tries the exact origin, then falls back to a domain-wide sweep of
    /// `.adp.com` — same two-step strategy as background.js `getCookies`.
    public func cookieSnapshot() -> CookieSnapshot {
        let originCookies = cookieStorage.cookies(for: baseURL) ?? []
        var session = originCookies.first { $0.name == AdpClient.sessionCookieName }?.value
        var xsrf = originCookies.first { $0.name == AdpClient.xsrfCookieName }?.value

        if session == nil || xsrf == nil {
            let all = cookieStorage.cookies ?? []
            if session == nil {
                session = all.first { $0.name == AdpClient.sessionCookieName }?.value
            }
            if xsrf == nil {
                xsrf = all.first { $0.name == AdpClient.xsrfCookieName }?.value
            }
        }

        return CookieSnapshot(
            hasSession: !(session ?? "").isEmpty,
            hasXsrf: !(xsrf ?? "").isEmpty,
            xsrfToken: (xsrf ?? "").isEmpty ? nil : xsrf
        )
    }

    // MARK: - Transport

    /// `fetchRaw` — one request, no identity resolution (avoids the
    /// `fetchJson → getAppOid → fetchJson` recursion the extension guards against).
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
            return AdpHTTPResult(status: 0, ok: false, json: nil, text: "", error: "bad_url")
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
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let text = String(data: data, encoding: .utf8) ?? ""
            let json: Any? = data.isEmpty ? nil : try? JSONSerialization.jsonObject(with: data)
            AdpClient.log("[client] \(method) \(path) → HTTP \(status) · JSON \(json != nil ? "yes" : "no")")
            return AdpHTTPResult(
                status: status,
                ok: (200..<300).contains(status),
                json: json,
                text: text,
                error: nil
            )
        } catch {
            let isTimeout = (error as? URLError)?.code == .timedOut
            let message = isTimeout ? "timeout" : String(describing: error)
            AdpClient.log("[client][error] \(method) \(path) → \(message)")
            return AdpHTTPResult(
                status: 0,
                ok: false,
                json: nil,
                text: "",
                error: message
            )
        }
    }

    // MARK: - Diagnostics

    /// One line per event, method/path/status only. `fflush` so the lines survive
    /// a GUI launch (stdout is a pipe, not a tty).
    private static func log(_ line: String) {
        guard loggingEnabled else { return }
        print(line)
        fflush(stdout)
    }

    // MARK: - Identity / version discovery

    /// GET /redboxapi/core/v1/version → `ui.version` "2026.02.2.2" → "RDBX:2026.02".
    /// Cached in UserDefaults under "appOid" (extension: chrome.storage.local).
    public func appOid() async -> String {
        if let cached = await identityCache.appOidValue() { return cached }
        if let stored = defaults.string(forKey: AdpClient.appOidDefaultsKey), !stored.isEmpty {
            await identityCache.store(appOid: stored)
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
        await identityCache.store(appOid: resolved)
        return resolved
    }

    /// GET /redboxapi/identity/v1/self?isFuse=true → `associateoid`.
    /// Cached in UserDefaults under "aoid".
    public func associateOID() async -> String {
        if let cached = await identityCache.associateOIDValue() { return cached }
        if let stored = defaults.string(forKey: AdpClient.associateOIDDefaultsKey), !stored.isEmpty {
            await identityCache.store(associateOID: stored)
            return stored
        }

        let result = await fetch(path: AdpClient.identityPath, method: "GET")
        let resolved = AdpClient.deriveAssociateOID(fromSelfJSON: result.json) ?? AdpClient.fallbackAssociateOID
        defaults.set(resolved, forKey: AdpClient.associateOIDDefaultsKey)
        await identityCache.store(associateOID: resolved)
        return resolved
    }

    // MARK: - Status

    public func clockEntriesPath(associateOID: String) -> String {
        "/time/v2/workers/\(associateOID)/clock-entries"
    }

    /// GET clock-entries. `valid` = 2xx + JSON containing a `clockEntries` array
    /// (`Response.ok && json` in the extension; identical in practice).
    public func status() async -> StatusResult {
        let aoid = await associateOID()
        let result = await fetch(path: clockEntriesPath(associateOID: aoid))
        let rawEntries = (result.json as? [String: Any])?["clockEntries"] as? [Any]
        let entries: [ClockEntry] = (rawEntries ?? []).compactMap { item in
            guard let dict = item as? [String: Any],
                  let iso = dict["entryDateTime"] as? String else { return nil }
            return ClockEntry(entryDateTime: iso)
        }
        let valid = result.ok && rawEntries != nil
        AdpClient.log("[client] status valid: \(valid) · entries: \(entries.count)")
        return StatusResult(
            entries: entries,
            valid: valid,
            httpStatus: result.status
        )
    }

    // MARK: - Time off balances

    public func timeOffBalancesPath(associateOID: String) -> String {
        "/time/v3/workers/\(associateOID)/time-off-balances"
    }

    /// GET time-off-balances. Read endpoint: same headers as every other GET, no
    /// XSRF needed. The payload shape is not documented in PROTOCOL.md, so the
    /// parse is deliberately tolerant (`extractDebitCredit`).
    ///
    /// Diagnostics: exactly one line, balance NAMES only — never cookies, tokens
    /// or the raw body.
    public func timeOffBalances() async -> TimeOffBalancesResult {
        let aoid = await associateOID()
        let result = await fetch(path: timeOffBalancesPath(associateOID: aoid))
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
        let cookies = cookieSnapshot()
        guard let xsrf = cookies.xsrfToken else {
            return PunchResult(ok: false, status: nil, error: "no_xsrf", entryDateTime: entryDateTime)
        }

        let aoid = await associateOID()
        let payload = AdpClient.punchPayload(associateOID: aoid, entryDateTime: entryDateTime)
        let result = await fetch(path: AdpClient.punchPath, method: "POST", body: payload, xsrf: xsrf)
        let verdict = AdpClient.interpretPunch(status: result.status, json: result.json)

        if verdict.ok {
            return PunchResult(ok: true, status: result.status, error: nil, entryDateTime: entryDateTime)
        }
        // Extension maps 401/302/0 to "session expired" for the user-facing message.
        if result.status == 401 || result.status == 302 || result.status == 0 {
            return PunchResult(
                ok: false,
                status: result.status,
                error: "session_expired",
                entryDateTime: entryDateTime
            )
        }
        return PunchResult(
            ok: false,
            status: result.status,
            error: verdict.error,
            entryDateTime: entryDateTime
        )
    }

    // MARK: - Pure helpers (unit-tested, no network)

    /// background.js `punchPayload(aoid)` — same keys, same nesting, same values.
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

    /// Deterministic JSON encoding of the punch payload (sorted keys).
    public static func punchPayloadData(associateOID: String, entryDateTime: String) -> Data? {
        try? JSONSerialization.data(
            withJSONObject: punchPayload(associateOID: associateOID, entryDateTime: entryDateTime),
            options: [.sortedKeys]
        )
    }

    /// background.js `interpretPunch`: success = response `ok` (2xx) **and**
    /// `events[0].eventStatusCode.codeValue == "complete"`; otherwise
    /// "not_complete" (the caller adds the session-expired mapping).
    public static func interpretPunch(status: Int?, json: Any?) -> PunchVerdict {
        let isSuccessStatus = status.map { (200..<300).contains($0) } ?? false
        let isComplete =
            ((json as? [String: Any])?["events"] as? [Any])?
                .first
                .flatMap { $0 as? [String: Any] }
                .flatMap { $0["eventStatusCode"] as? [String: Any] }?["codeValue"] as? String
            == "complete"

        if isSuccessStatus && isComplete {
            return PunchVerdict(ok: true, status: status, error: nil)
        }
        return PunchVerdict(ok: false, status: status, error: "not_complete")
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

    /// `associateoid` from the identity payload (top level, as background.js reads it).
    public static func deriveAssociateOID(fromSelfJSON json: Any?) -> String? {
        guard let root = json as? [String: Any],
              let aoid = root["associateoid"] as? String,
              !aoid.isEmpty else { return nil }
        return aoid
    }

    // MARK: - Time off balances parsing (pure, no network)

    /// Keys that make a dictionary a "balance" (case-insensitive match).
    private static let balanceLabelKeys = ["name", "label", "type"]
    /// Keys carrying the amount, in priority order.
    private static let amountKeys = ["amount", "balance", "value", "hours", "timeValue"]
    /// Keys carrying the unit, in priority order.
    private static let unitKeys = ["unit", "uom", "unitOfMeasure"]

    /// Tolerant walk over a time-off-balances payload (JSONSerialization shapes:
    /// `[String: Any]`, `[Any]`, `NSString`, `NSNumber`).
    ///
    /// - `names`: every `name`/`label`/`type` string found on a balance, in walk
    ///   order, deduplicated. Diagnostics only.
    /// - `debitCredit`: display string of the first balance whose label matches
    ///   "Débit crédit" (or contains "débit"/"crédit"), built from that same
    ///   dictionary: "<amount> <unit>", else the amount, else the label.
    ///
    /// nil root, non-dictionary root or no balance → `(nil, [])`.
    public static func extractDebitCredit(fromJSON json: Any?) -> (debitCredit: String?, names: [String]) {
        guard let root = json as? [String: Any] else { return (nil, []) }
        var names: [String] = []
        var debitCredit: String?

        walkBalances(root) { balance in
            let labels = balanceLabels(balance)
            for label in labels where !names.contains(label) {
                names.append(label)
            }
            guard debitCredit == nil else { return }
            for label in labels where isDebitCreditLabel(label) {
                debitCredit = debitCreditDisplay(balance: balance, fallback: label)
                return
            }
        }

        return (debitCredit, names)
    }

    /// Depth-first walk; `visit` runs for every dictionary that has at least one
    /// of `balanceLabelKeys`. Keys are visited in sorted order so the output is
    /// deterministic (Swift dictionaries have no stable order).
    private static func walkBalances(_ value: Any, visit: ([String: Any]) -> Void) {
        if let dict = value as? [String: Any] {
            if isBalance(dict) { visit(dict) }
            for key in dict.keys.sorted() {
                if let child = dict[key] { walkBalances(child, visit: visit) }
            }
        } else if let array = value as? [Any] {
            for item in array { walkBalances(item, visit: visit) }
        }
    }

    /// A balance = dictionary carrying at least one of name/label/type.
    private static func isBalance(_ dict: [String: Any]) -> Bool {
        let lowered = Set(dict.keys.map { $0.lowercased() })
        return balanceLabelKeys.contains { lowered.contains($0) }
    }

    /// Case-insensitive lookup, first key of `keys` that exists wins.
    private static func firstValue(forKeys keys: [String], in dict: [String: Any]) -> Any? {
        for wanted in keys {
            let target = wanted.lowercased()
            if let match = dict.keys.sorted().first(where: { $0.lowercased() == target }) {
                return dict[match]
            }
        }
        return nil
    }

    /// The `name`/`label`/`type` strings of one balance, in that fixed order.
    private static func balanceLabels(_ dict: [String: Any]) -> [String] {
        balanceLabelKeys.compactMap { key in
            guard let raw = firstValue(forKeys: [key], in: dict) as? String else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
    }

    /// Lowercased, diacritic-stripped form: "Débit crédit" → "debit credit".
    private static func normalizedLabel(_ string: String) -> String {
        string
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
    }

    /// "Débit crédit" / "debit credit", or any label containing "débit"/"crédit".
    private static func isDebitCreditLabel(_ label: String) -> Bool {
        let normalized = normalizedLabel(label)
        return normalized == "debit credit"
            || normalized.contains("debit")
            || normalized.contains("credit")
    }

    /// "<amount> <unit>" when both are present, else the amount, else the label.
    private static func debitCreditDisplay(balance: [String: Any], fallback: String) -> String {
        let amount = numberText(firstValue(forKeys: amountKeys, in: balance))
        let unit = unitText(firstValue(forKeys: unitKeys, in: balance))
        switch (amount, unit) {
        case let (amount?, unit?):
            return "\(amount) \(unit)"
        case let (amount?, nil):
            return amount
        default:
            return fallback
        }
    }

    /// String / NSNumber → display text without trailing zeros ("7.50" → "7.5").
    /// JSON booleans are NSNumber too, so they are rejected.
    private static func numberText(_ value: Any?) -> String? {
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if let number = Double(trimmed) { return trimmedNumber(number) }
            return trimmed
        }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
            return trimmedNumber(number.doubleValue)
        }
        return nil
    }

    /// Double → shortest text with no trailing zeros.
    private static func trimmedNumber(_ value: Double) -> String {
        guard value.isFinite else { return String(value) }
        var text = String(value) // "7.0" / "7.5" / "12.25"
        if text.hasSuffix(".0") { text.removeLast(2) }
        return text
    }

    /// String, or a `{ name | shortName }` dictionary (ADP unit shapes).
    private static func unitText(_ value: Any?) -> String? {
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let dict = value as? [String: Any],
           let name = firstValue(forKeys: ["name", "shortName"], in: dict) as? String {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return nil
    }
}
