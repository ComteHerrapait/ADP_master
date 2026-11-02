// DebitCreditTests — tolerant parsing of the time-off-balances payload.
//
// The endpoint shape is not documented in PROTOCOL.md, so `extractDebitCredit`
// walks whatever JSON comes back and only looks for name-ish + amount-ish keys.
// These tests pin the three behaviours the UI relies on: finding the
// "Débit crédit" balance, building its display string, and reporting every
// balance name for diagnostics. No network: pure static function only.

import XCTest
@testable import ADPCore

final class DebitCreditTests: XCTestCase {

    // Flat payload, one balance per array element, amounts as JSON numbers.
    func testExtractsDebitCreditFromFlatBalances() {
        let balances: [[String: Any]] = [
            ["name": "Congés payés", "amount": 12.5, "unit": "days"],
            ["name": "Débit crédit", "amount": 3.0, "unit": "hours"],
            ["name": "RTT", "amount": 4.0, "unit": "days"],
        ]
        let json: [String: Any] = ["timeOffBalances": balances]

        let parsed = AdpClient.extractDebitCredit(fromJSON: json)

        XCTAssertEqual(parsed.debitCredit, "3 hours") // 3.0 → "3", no trailing zeros
        XCTAssertEqual(parsed.names, ["Congés payés", "Débit crédit", "RTT"])
    }

    // Nested payload: a "crédit" label alone matches, the unit is a dictionary,
    // and the amount is a numeric string with trailing zeros.
    func testMatchesCreditAloneWithNestedUnitDictionary() {
        let json: [String: Any] = [
            "result": [
                "balances": [
                    [
                        "label": "Solde crédit",
                        "balance": "7.50",
                        "unitOfMeasure": ["shortName": "H"],
                    ] as [String: Any]
                ]
            ]
        ]

        let parsed = AdpClient.extractDebitCredit(fromJSON: json)

        XCTAssertEqual(parsed.debitCredit, "7.5 H")
        XCTAssertEqual(parsed.names, ["Solde crédit"])

        // A unit dictionary carrying both keys: "name" wins over "shortName",
        // and (per the "any dict with name/label/type is a balance" rule) its
        // name is also reported in `names` — diagnostics only.
        let bothKeys: [String: Any] = [
            "balances": [
                [
                    "label": "Débit crédit",
                    "amount": 2,
                    "unit": ["name": "Heures", "shortName": "H"],
                ] as [String: Any]
            ]
        ]
        let named = AdpClient.extractDebitCredit(fromJSON: bothKeys)
        XCTAssertEqual(named.debitCredit, "2 Heures")
        XCTAssertEqual(named.names, ["Débit crédit", "Heures"])
    }

    // No match / no balance / no JSON: debitCredit stays nil and names empty.
    func testNoMatchOrUnparseableRootReturnsNilAndNoNames() {
        XCTAssertNil(AdpClient.extractDebitCredit(fromJSON: nil).debitCredit)
        XCTAssertEqual(AdpClient.extractDebitCredit(fromJSON: nil).names, [])

        // Non-dictionary root.
        XCTAssertEqual(AdpClient.extractDebitCredit(fromJSON: [1, 2, 3]).names, [])

        // Balances exist but none is "Débit crédit": names collected, no display.
        let unrelated: [String: Any] = [
            "balances": [
                ["name": "Congés payés", "amount": 1, "unit": "days"] as [String: Any],
                ["label": "Maladie", "value": 0] as [String: Any],
            ]
        ]
        let parsed = AdpClient.extractDebitCredit(fromJSON: unrelated)
        XCTAssertNil(parsed.debitCredit)
        XCTAssertEqual(parsed.names, ["Congés payés", "Maladie"])

        // A matched label without amount/unit falls back to the label itself.
        let labelOnly: [String: Any] = ["balances": [["type": "Débit crédit"] as [String: Any]]]
        XCTAssertEqual(AdpClient.extractDebitCredit(fromJSON: labelOnly).debitCredit, "Débit crédit")
    }
}
