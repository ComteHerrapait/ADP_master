// DebitCreditTests — parsing of the time-off-balances payload (schema in
// PROTOCOL.md §5), against the real captured body in `Fixtures`. Pins the
// "Débit crédit" display string and the diagnostic policy names. No network.

import XCTest
@testable import ADPCore

final class DebitCreditTests: XCTestCase {

    func testExtractsDebitCreditFromRealPayload() {
        let parsed = AdpClient.extractDebitCredit(fromJSON: Fixtures.timeOffBalances())

        XCTAssertEqual(parsed.debitCredit, "+8h04")
        XCTAssertEqual(parsed.names, [
            "CP acquis (31/05/2027)",
            "CP en cours (31/05/2027)",
            "RTT salarié (31/12/2026)",
            "Débit crédit (08/11/2026)",
        ])

        // A negative balance keeps its sign and uses the same format.
        let negative = Fixtures.timeOffBalancesJSON.replacingOccurrences(of: "\"08:04\"", with: "\"-03:15\"")
        XCTAssertEqual(AdpClient.extractDebitCredit(fromJSON: Fixtures.timeOffBalances(negative)).debitCredit, "-3h15")
    }

    func testFormatsBalanceWithTheGlobalDurationFormatter() {
        // Exact hours drop the leading zero: "08:04" → "+8h04".
        XCTAssertEqual(AdpClient.formatDebitCredit("08:04"), "+8h04")
        XCTAssertEqual(AdpClient.formatDebitCredit("+08:04"), "+8h04")
        XCTAssertEqual(AdpClient.formatDebitCredit("-03:15"), "-3h15")
        // Under an hour, the formatter switches to minutes: "00:45" → "+45m".
        XCTAssertEqual(AdpClient.formatDebitCredit("00:45"), "+45m")
        XCTAssertEqual(AdpClient.formatDebitCredit("00:00"), "+0m")
        // A value without a colon is not a duration: keep it, behind its sign.
        XCTAssertEqual(AdpClient.formatDebitCredit("-8"), "-8")
    }

    func testMissingPolicyOrUnparseableReturnsNil() {
        // Real payload without the MOB120 / "Débit crédit" policy: names kept, no display.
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
