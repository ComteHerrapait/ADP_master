// AdpClientPureTests — payload building / punch interpretation / discovery
// parsing. No network: only the static, pure helpers are exercised.

import XCTest
@testable import ADPCore

final class AdpClientPureTests: XCTestCase {

    private let associateOID = "abc123xyz"
    private let entryDateTime = "2026-11-02T12:00:00+01:00"

    // MARK: - Payload (background.js `punchPayload`)

    func testPunchPayloadMatchesExtensionShape() {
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

    // MARK: - Punch interpretation (background.js `interpretPunch`)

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
        XCTAssertEqual(AdpClient.punchError(status: 302), "session_expired")
        XCTAssertEqual(AdpClient.punchError(status: 0), "session_expired")
        XCTAssertEqual(AdpClient.punchError(status: 500), "not_complete")
        XCTAssertEqual(AdpClient.punchError(status: 200), "not_complete")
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

    // MARK: - Paths / constants (byte-compat with the extension)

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
