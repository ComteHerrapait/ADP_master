// Shared fixtures: a pinned time zone so day-key / hour arithmetic is
// deterministic regardless of the machine running `swift test`.

import Foundation
import XCTest
@testable import ADPCore

enum Fixtures {
    /// Europe/Paris (the user's zone). Fixed instead of `.current`.
    static let paris = TimeZone(identifier: "Europe/Paris")!

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = paris
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }

    static func date(_ iso: String) -> Date {
        guard let date = DayCore.parseISO(iso) else {
            fatalError("unparseable fixture date: \(iso)")
        }
        return date
    }

    static func entries(_ isos: [String]) -> [ClockEntry] {
        isos.map { ClockEntry(entryDateTime: $0) }
    }

    /// Runs `computeDay` with the validated defaults (444 / 45; window is fixed).
    static func day(_ isos: [String], now: String, settings: DaySettings = .defaults) -> DayResult {
        DayCore.computeDay(
            entries: entries(isos),
            now: date(now),
            settings: settings,
            calendar: calendar,
            timeZone: paris
        )
    }

    /// Real `GET /time/v3/workers/{aoid}/time-off-balances` body (captured 2026-11-02).
    static let timeOffBalancesJSON = #"""
    {"timeOffBalances":[{"workerName":{"formattedName":""},"timeOffPolicyBalances":[{"timeOffPolicyCode":{"codeValue":"MOB020","longName":"CP acquis (31/05/2027)","shortName":"CP acquis (31/05/2027)"},"policyBalances":[{"totalQuantity":{"quantityValue":8.0,"unitTimeCode":{"codeValue":"day"}},"balanceTypeCode":{"codeValue":"available","shortName":"Solde CP acquis (31/05/2027) "}},{"totalQuantity":{"quantityValue":27.0,"unitTimeCode":{"codeValue":"day"}},"balanceTypeCode":{"codeValue":"earned","shortName":"Droit CP total acquis (31/05/2027) "}},{"totalQuantity":{"quantityValue":19.0,"unitTimeCode":{"codeValue":"day"}},"balanceTypeCode":{"codeValue":"taken","shortName":"Pris CP acquis (31/05/2027) "}}]},{"timeOffPolicyCode":{"codeValue":"MOB030","longName":"CP en cours (31/05/2027)","shortName":"CP en cours (31/05/2027)"},"policyBalances":[{"totalQuantity":{"quantityValue":25.0,"unitTimeCode":{"codeValue":"day"}},"balanceTypeCode":{"codeValue":"available","shortName":"Solde CP en cours (31/05/2027) "}},{"totalQuantity":{"quantityValue":25.0,"unitTimeCode":{"codeValue":"day"}},"balanceTypeCode":{"codeValue":"earned","shortName":"Droit CP total en cours (31/05/2027) "}},{"totalQuantity":{"quantityValue":0.0,"unitTimeCode":{"codeValue":"day"}},"balanceTypeCode":{"codeValue":"taken","shortName":"Pris CP en cours (31/05/2027) "}}]},{"timeOffPolicyCode":{"codeValue":"MOB050","longName":"RTT salarié (31/12/2026)","shortName":"RTT salarié (31/12/2026)"},"policyBalances":[{"totalQuantity":{"quantityValue":0.0,"unitTimeCode":{"codeValue":"day"}},"balanceTypeCode":{"codeValue":"available","shortName":"Solde RTT salarié (31/12/2026) "}},{"totalQuantity":{"quantityValue":12.0,"unitTimeCode":{"codeValue":"day"}},"balanceTypeCode":{"codeValue":"earned","shortName":"Droit RTT salarié (31/12/2026) "}},{"totalQuantity":{"quantityValue":12.0,"unitTimeCode":{"codeValue":"day"}},"balanceTypeCode":{"codeValue":"taken","shortName":"Pris RTT salarié (31/12/2026) "}}]},{"timeOffPolicyCode":{"codeValue":"MOB120","longName":"Débit crédit (08/11/2026)","shortName":"Débit crédit (08/11/2026)"},"policyBalances":[{"totalTime":{"nameCode":{"codeValue":"hour"},"timeValue":"08:04"},"balanceTypeCode":{"codeValue":"available","shortName":"Solde débit crédit (sur 4 S) (08/11/2026) "}}]}],"balanceAsOfDate":"2026-11-02"}]}
    """#

    /// `timeOffBalancesJSON` as JSONSerialization output (what `fetch` hands the parser).
    static func timeOffBalances(_ text: String = timeOffBalancesJSON) -> Any? {
        try? JSONSerialization.jsonObject(with: Data(text.utf8))
    }
}
