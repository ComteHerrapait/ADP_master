// StringsTests — language resolution for the language setting.

import XCTest
@testable import ADPCore

final class StringsTests: XCTestCase {

    func testExplicitFrenchSetting() {
        XCTAssertEqual(Strings(lang: "fr", preferredLanguages: ["en-US"]).lang, .fr)
    }

    func testExplicitEnglishSetting() {
        XCTAssertEqual(Strings(lang: "en", preferredLanguages: ["fr-FR"]).lang, .en)
    }

    func testSystemSettingFrenchPreferred() {
        XCTAssertEqual(Strings(lang: "system", preferredLanguages: ["fr-FR"]).lang, .fr)
        XCTAssertEqual(Strings(lang: "system", preferredLanguages: ["fr-CA", "en-US"]).lang, .fr)
    }

    func testSystemSettingEnglishPreferred() {
        XCTAssertEqual(Strings(lang: "system", preferredLanguages: ["en-US"]).lang, .en)
        XCTAssertEqual(Strings(lang: "system", preferredLanguages: ["en-US", "fr-FR"]).lang, .en)
    }

    func testSystemSettingOtherLanguageFallsBackToEnglish() {
        XCTAssertEqual(Strings(lang: "system", preferredLanguages: ["de-DE"]).lang, .en)
    }

    func testSystemSettingEmptyPreferredLanguagesFallsBackToEnglish() {
        XCTAssertEqual(Strings(lang: "system", preferredLanguages: []).lang, .en)
    }

    func testUnknownSettingFallsBackToFrench() {
        XCTAssertEqual(Strings(lang: "de-DE", preferredLanguages: ["en-US"]).lang, .fr)
        XCTAssertEqual(Strings(lang: "", preferredLanguages: ["en-US"]).lang, .fr)
    }
}
