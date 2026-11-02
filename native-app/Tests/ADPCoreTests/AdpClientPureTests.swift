// AdpClientPureTests — payload building / punch interpretation / discovery
// parsing. No network: only the static, pure helpers are exercised.

import XCTest
@testable import ADPCore

final class AdpClientPureTests: XCTestCase {

    private let associateOID = "ldelcroix-hwx"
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
        let data = try XCTUnwrap(
            AdpClient.punchPayloadData(associateOID: associateOID, entryDateTime: entryDateTime)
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
        let verdict = AdpClient.interpretPunch(status: 200, json: response(codeValue: "complete"))
        XCTAssertTrue(verdict.ok)
        XCTAssertNil(verdict.error)
        XCTAssertEqual(verdict.status, 200)
    }

    func testInterpretPunchOtherStatusCode() {
        let verdict = AdpClient.interpretPunch(status: 200, json: response(codeValue: "incomplete"))
        XCTAssertFalse(verdict.ok)
        XCTAssertEqual(verdict.error, "not_complete")
        XCTAssertEqual(verdict.status, 200)
    }

    func testInterpretPunchNon200() {
        let verdict = AdpClient.interpretPunch(status: 500, json: response(codeValue: "complete"))
        XCTAssertFalse(verdict.ok)
        XCTAssertNotNil(verdict.error)
        XCTAssertEqual(verdict.status, 500)
    }

    func testInterpretPunchUnparseableBody() {
        let verdict = AdpClient.interpretPunch(status: 200, json: nil)
        XCTAssertFalse(verdict.ok)
        XCTAssertEqual(verdict.error, "not_complete")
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
            AdpClient.deriveAssociateOID(fromSelfJSON: ["associateoid": "ldelcroix-hwx"]),
            "ldelcroix-hwx"
        )
        XCTAssertNil(AdpClient.deriveAssociateOID(fromSelfJSON: [:]))
        XCTAssertNil(AdpClient.deriveAssociateOID(fromSelfJSON: nil))
        XCTAssertEqual(AdpClient.fallbackAssociateOID, "ldelcroix-hwx")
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

    func testClockEntriesPath() {
        let client = AdpClient(session: .shared, defaults: UserDefaults(suiteName: "adpcore.tests")!)
        XCTAssertEqual(
            client.clockEntriesPath(associateOID: "ldelcroix-hwx"),
            "/time/v2/workers/ldelcroix-hwx/clock-entries"
        )
    }
}
