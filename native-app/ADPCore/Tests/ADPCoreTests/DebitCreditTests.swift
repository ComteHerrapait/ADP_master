// DebitCreditTests — parsing of the time-off-balances payload (schema in
// PROTOCOL.md §5), against the real captured body in `Fixtures`. Pins the
// signed text, the tone boundaries and the diagnostic policy names. No network.

import XCTest
@testable import ADPCore

final class DebitCreditTests: XCTestCase {

    func testExtractsDebitCreditFromRealPayload() {
        let parsed = AdpClient.extractDebitCredit(fromJSON: Fixtures.timeOffBalances())

        XCTAssertEqual(parsed.debitCredit?.minutes, 484)
        XCTAssertEqual(parsed.debitCredit?.text, "+8h04")
        XCTAssertEqual(parsed.names, [
            "CP acquis (31/05/2027)",
            "CP en cours (31/05/2027)",
            "RTT salarié (31/12/2026)",
            "Débit crédit (08/11/2026)",
        ])

        // A negative balance keeps its sign and uses the same format.
        let negative = Fixtures.timeOffBalancesJSON.replacingOccurrences(of: "\"08:04\"", with: "\"-03:15\"")
        let parsedNegative = AdpClient.extractDebitCredit(fromJSON: Fixtures.timeOffBalances(negative))
        XCTAssertEqual(parsedNegative.debitCredit?.minutes, -195)
        XCTAssertEqual(parsedNegative.debitCredit?.text, "-3h15")
    }

    func testFormatsSignedTextWithTheGlobalDurationFormatter() {
        XCTAssertEqual(DebitCredit(minutes: 484).text, "+8h04")
        XCTAssertEqual(DebitCredit(minutes: -195).text, "-3h15")
        // Under an hour, the formatter switches to minutes.
        XCTAssertEqual(DebitCredit(minutes: 45).text, "+45m")
        // Zero keeps the plus sign.
        XCTAssertEqual(DebitCredit(minutes: 0).text, "+0m")
        // A value without a colon is whole minutes when possible.
        XCTAssertEqual(DebitCredit(minutes: -8).text, "-8m")
        XCTAssertEqual(AdpClient.debitCreditMinutes("-8"), -8)
        XCTAssertEqual(AdpClient.debitCreditMinutes("+08:04"), 484)
        XCTAssertEqual(AdpClient.debitCreditMinutes("-03:15"), -195)
        XCTAssertNil(AdpClient.debitCreditMinutes("abc"))
        XCTAssertNil(AdpClient.debitCreditMinutes(""))
    }

    func testToneAtBoundaries() {
        XCTAssertEqual(DebitCredit(minutes: -31).tone, .deficit)
        XCTAssertEqual(DebitCredit(minutes: -30).tone, .balanced)
        XCTAssertEqual(DebitCredit(minutes: -1).tone, .balanced)
        XCTAssertEqual(DebitCredit(minutes: 0).tone, .balanced)
        XCTAssertEqual(DebitCredit(minutes: 30).tone, .balanced)
        XCTAssertEqual(DebitCredit(minutes: 31).tone, .surplus)
    }

    func testMissingPolicyOrUnparseableReturnsNil() {
        // Real payload without the MOB120 / "Débit crédit" policy: names kept, no balance.
        var root = Fixtures.timeOffBalances() as! [String: Any]
        var worker = (root["timeOffBalances"] as! [[String: Any]])[0]
        worker["timeOffPolicyBalances"] = (worker["timeOffPolicyBalances"] as! [[String: Any]]).dropLast().map { $0 }
        root["timeOffBalances"] = [worker]

        let parsed = AdpClient.extractDebitCredit(fromJSON: root)
        XCTAssertNil(parsed.debitCredit)
        XCTAssertEqual(parsed.names.count, 3)

        XCTAssertNil(AdpClient.extractDebitCredit(fromJSON: nil).debitCredit)
        XCTAssertEqual(AdpClient.extractDebitCredit(fromJSON: [1, 2, 3]).names, [])
    }
}
