// AdpClientPureTests — payload building / punch interpretation / discovery
// parsing. No network: only the static, pure helpers are exercised.

import Foundation
import XCTest
@testable import ADPCore

final class AdpClientPureTests: XCTestCase {

    private let associateOID = "abc123xyz"
    private let entryDateTime = "2026-11-02T12:00:00+01:00"

    // MARK: - Punch payload

    func testPunchPayloadShape() {
        let payload = AdpClient.punchPayload(associateOID: associateOID, entryDateTime: entryDateTime)

        let expected: [String: Any] = [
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

        // Deep comparison on parsed objects — key order is not contractual.
        XCTAssertTrue((payload as NSDictionary).isEqual(expected))
    }

    func testPunchPayloadExplicitFields() {
        let payload = AdpClient.punchPayload(associateOID: associateOID, entryDateTime: entryDateTime)
        let events = payload["events"] as? [[String: Any]]
        XCTAssertEqual(events?.count, 1)

        let event = try? XCTUnwrap(events?.first)
        XCTAssertEqual((event?["originator"] as? [String: String])?["deviceID"], "MyADP")
        XCTAssertEqual((event?["serviceCategoryCode"] as? [String: String])?["codeValue"], "time")
        XCTAssertEqual(
            (event?["eventNameCode"] as? [String: String])?["codeValue"],
            "clock.punch,clockOffline.punch,crewClock.punch"
        )

        let data = event?["data"] as? [String: Any]
        let context = data?["eventContext"] as? [String: String]
        XCTAssertEqual(context?["associateOID"], associateOID)
        let transform = data?["transform"] as? [String: Any]
        let clockEntry = transform?["clockEntry"] as? [String: String]
        XCTAssertEqual(clockEntry?["entryDateTime"], entryDateTime)
        XCTAssertEqual(Set(event?.keys.map { $0 } ?? []),
                       Set(["originator", "data", "serviceCategoryCode", "eventNameCode"]))
    }

    func testPunchPayloadEncodesToValidJSON() throws {
        // Same encoding as `AdpClient.fetch` uses for the POST body.
        let data = try JSONSerialization.data(
            withJSONObject: AdpClient.punchPayload(associateOID: associateOID, entryDateTime: entryDateTime),
            options: [.sortedKeys]
        )
        let decoded = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        XCTAssertTrue(
            (decoded as NSDictionary).isEqual(
                AdpClient.punchPayload(associateOID: associateOID, entryDateTime: entryDateTime) as NSDictionary
            )
        )
        // No stray values: exactly one event with the three code fields.
        XCTAssertEqual((decoded["events"] as? [Any])?.count, 1)
    }

    // MARK: - Punch interpretation

    private func response(codeValue: String) -> [String: Any] {
        ["events": [["eventStatusCode": ["codeValue": codeValue]]]]
    }

    func testInterpretPunchComplete() {
        XCTAssertTrue(AdpClient.interpretPunch(status: 200, json: response(codeValue: "complete")))
    }

    func testInterpretPunchOtherStatusCode() {
        XCTAssertFalse(AdpClient.interpretPunch(status: 200, json: response(codeValue: "incomplete")))
    }

    func testInterpretPunchNon200() {
        XCTAssertFalse(AdpClient.interpretPunch(status: 500, json: response(codeValue: "complete")))
    }

    func testInterpretPunchUnparseableBody() {
        XCTAssertFalse(AdpClient.interpretPunch(status: 200, json: nil))
    }

    func testPunchErrorMapping() {
        XCTAssertEqual(AdpClient.punchError(status: 401), "session_expired")
        XCTAssertEqual(AdpClient.punchError(status: 403), "session_expired")
        XCTAssertEqual(AdpClient.punchError(status: 302), "session_expired")
        XCTAssertEqual(AdpClient.punchError(status: 0), "server_unavailable")
        XCTAssertEqual(AdpClient.punchError(status: 408), "server_unavailable")
        XCTAssertEqual(AdpClient.punchError(status: 429), "server_unavailable")
        XCTAssertEqual(AdpClient.punchError(status: 500), "server_unavailable")
        XCTAssertEqual(AdpClient.punchError(status: 502), "server_unavailable")
        XCTAssertEqual(AdpClient.punchError(status: 503), "server_unavailable")
        XCTAssertEqual(AdpClient.punchError(status: 504), "server_unavailable")
        XCTAssertEqual(AdpClient.punchError(status: 200), "not_complete")
        XCTAssertEqual(AdpClient.punchError(status: 400), "not_complete")
    }

    // MARK: - Failure classification (auth vs outage)

    /// The table the UI depends on: only auth opens the login window, a 2xx HTML
    /// body is the login page after the redirect, and a 5xx always stays an
    /// outage even when it is HTML.
    func testFailureClassificationTable() {
        let cases: [(status: Int, contentType: String?, expected: AdpFailure)] = [
            (200, "application/json; charset=utf-8", .none),
            (200, "text/html; charset=UTF-8", .auth),
            (200, nil, .unavailable),
            (302, "text/html", .auth),
            (303, "text/html", .auth),
            (307, "text/html", .auth),
            (308, "text/html", .auth),
            (401, "application/json", .auth),
            (403, "text/html", .auth),
            (429, "application/json", .unavailable),
            (500, "text/html", .unavailable),
            (502, "text/html", .unavailable),
            (503, "text/html", .unavailable),
            (504, "text/html", .unavailable),
            (0, nil, .unavailable),
        ]
        for c in cases {
            XCTAssertEqual(
                AdpFailure.classify(status: c.status, contentType: c.contentType),
                c.expected,
                "status \(c.status), content type \(c.contentType ?? "nil")"
            )
        }
    }

    func testFailureClassificationIsCaseInsensitive() {
        XCTAssertEqual(
            AdpFailure.classify(status: 200, contentType: "APPLICATION/JSON"),
            .none
        )
        XCTAssertEqual(
            AdpFailure.classify(status: 502, contentType: "TEXT/HTML"),
            .unavailable
        )
    }

    func testTypedRawValues() {
        // The app compares the case, the log prints the raw value.
        XCTAssertEqual(AdpFailure.none.rawValue, "none")
        XCTAssertEqual(AdpFailure.auth.rawValue, "auth")
        XCTAssertEqual(AdpFailure.unavailable.rawValue, "unavailable")
    }

    // MARK: - Sanitized HTML title

    func testHTMLTitleCollapsesWhitespaceAndStripsTags() {
        XCTAssertEqual(
            AdpFailure.htmlTitle(fromHTML: "<html><head><title>\n  Bad   Gateway\n</title></head></html>"),
            "Bad Gateway"
        )
        XCTAssertEqual(
            AdpFailure.htmlTitle(fromHTML: "<title><b>Service</b> Unavailable</title>"),
            "Service Unavailable"
        )
    }

    func testHTMLTitleDecodesEntities() {
        XCTAssertEqual(
            AdpFailure.htmlTitle(fromHTML: "<title>A &amp; B &quot;502&quot;</title>"),
            "A & B \"502\""
        )
    }

    func testHTMLTitleMissingOrEmptyIsNil() {
        XCTAssertNil(AdpFailure.htmlTitle(fromHTML: "<html><body>no title</body></html>"))
        XCTAssertNil(AdpFailure.htmlTitle(fromHTML: "<title>   </title>"))
        XCTAssertNil(AdpFailure.htmlTitle(fromHTML: ""))
    }

    func testHTMLTitleIsCappedAt80Characters() {
        let long = String(repeating: "x", count: 200)
        XCTAssertEqual(AdpFailure.htmlTitle(fromHTML: "<title>\(long)</title>")?.count, 80)
    }

    func testHTMLTitleFromDataUsesUTF8() {
        let data = Data("<title>Café ADP</title>".utf8)
        XCTAssertEqual(AdpFailure.htmlTitle(from: data), "Café ADP")
    }

    func testIsHTMLContentType() {
        XCTAssertTrue(AdpFailure.isHTML("text/html; charset=utf-8"))
        XCTAssertTrue(AdpFailure.isHTML("APPLICATION/XHTML+XML"))
        XCTAssertFalse(AdpFailure.isHTML("application/json"))
        XCTAssertFalse(AdpFailure.isHTML(nil))
    }

    // MARK: - Clock entries (`status()`)

    func testParseClockEntriesSkipsMalformedItems() {
        let json: [String: Any] = ["clockEntries": [
            ["entryDateTime": entryDateTime], ["foo": 1], 3, ["entryDateTime": 42],
        ]]
        XCTAssertEqual(AdpClient.parseClockEntries(json: json), [ClockEntry(entryDateTime: entryDateTime)])
        XCTAssertEqual(AdpClient.parseClockEntries(json: ["clockEntries": []]), [])
    }

    func testParseClockEntriesWithoutArrayIsNil() {
        XCTAssertNil(AdpClient.parseClockEntries(json: ["other": []]))
        XCTAssertNil(AdpClient.parseClockEntries(json: ["clockEntries": "x"]))
        XCTAssertNil(AdpClient.parseClockEntries(json: "garbage"))
        XCTAssertNil(AdpClient.parseClockEntries(json: nil))
    }

    // MARK: - Discovery

    func testDeriveAppOid() {
        let json: [String: Any] = ["ui": ["version": "2026.02.2.2", "source": "client"]]
        XCTAssertEqual(AdpClient.deriveAppOid(fromVersionJSON: json), "RDBX:2026.02")
    }

    func testDeriveAppOidFallsBackWhenMissing() {
        XCTAssertNil(AdpClient.deriveAppOid(fromVersionJSON: nil))
        XCTAssertNil(AdpClient.deriveAppOid(fromVersionJSON: ["ui": [:]]))
        XCTAssertNil(AdpClient.deriveAppOid(fromVersionJSON: ["ui": ["version": "2026"]]))
        XCTAssertEqual(AdpClient.fallbackAppOid, "RDBX:2026.02")
    }

    func testDeriveAssociateOID() {
        XCTAssertEqual(
            AdpClient.deriveAssociateOID(fromSelfJSON: ["associateoid": "abc123xyz"]),
            "abc123xyz"
        )
        XCTAssertNil(AdpClient.deriveAssociateOID(fromSelfJSON: [:]))
        XCTAssertNil(AdpClient.deriveAssociateOID(fromSelfJSON: nil))
    }

    /// No usable id leaves `associateOID()` with nothing to cache, so the
    /// resolver must report failure for both a body without the key and a body
    /// that is not an object at all.
    func testDeriveAssociateOIDNilWhenPayloadHasNoIdentifier() {
        XCTAssertNil(AdpClient.deriveAssociateOID(fromSelfJSON: ["associateoid": ""]))
        XCTAssertNil(AdpClient.deriveAssociateOID(fromSelfJSON: ["worker": ["name": "x"]]))
        XCTAssertNil(AdpClient.deriveAssociateOID(fromSelfJSON: "garbage"))
        XCTAssertNil(AdpClient.deriveAssociateOID(fromSelfJSON: ["associateoid": 42]))
    }

    // MARK: - Paths / constants

    func testConstants() {
        XCTAssertEqual(AdpClient.baseURLString, "https://mon.adp.com")
        XCTAssertEqual(AdpClient.referer, "https://mon.adp.com/static/redbox/")
        XCTAssertEqual(AdpClient.punchPath, "/events/time/v1/clock.punch")
        XCTAssertEqual(AdpClient.versionPath, "/redboxapi/core/v1/version")
        XCTAssertEqual(AdpClient.identityPath, "/redboxapi/identity/v1/self?isFuse=true")
        XCTAssertEqual(AdpClient.sessionCookieName, "EMEASMSESSION")
        XCTAssertEqual(AdpClient.xsrfCookieName, "XSRF-TOKEN")
    }
}
