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

    func testPopoverFooterMenuAndSubpageStrings() {
        let fr = Strings(lang: "fr")
        let en = Strings(lang: "en")

        XCTAssertEqual(fr.openAdp, "Ouvrir mon.adp.com")
        XCTAssertEqual(en.openAdp, "Open mon.adp.com")
        XCTAssertEqual(fr.settings, "Réglages")
        XCTAssertEqual(en.settings, "Settings")
        XCTAssertEqual(fr.settingsMenuItem, "Réglages")
        XCTAssertEqual(en.settingsMenuItem, "Settings")
        XCTAssertEqual(fr.quit, "Quitter")
        XCTAssertEqual(en.quit, "Quit")
        XCTAssertEqual(fr.back, "Retour")
        XCTAssertEqual(en.back, "Back")
        XCTAssertEqual(fr.workDaySection, "Journée de travail")
        XCTAssertEqual(en.workDaySection, "Work day")
        XCTAssertEqual(fr.remindersSection, "Rappels")
        XCTAssertEqual(en.remindersSection, "Reminders")
        XCTAssertEqual(fr.generalSection, "Général")
        XCTAssertEqual(en.generalSection, "General")
        XCTAssertEqual(fr.adpAccountSection, "Compte ADP")
        XCTAssertEqual(en.adpAccountSection, "ADP account")
        XCTAssertEqual(fr.aboutSection, "À propos")
        XCTAssertEqual(en.aboutSection, "About")
    }

    func testProjectionAndMoreActionsStrings() {
        let fr = Strings(lang: "fr")
        let en = Strings(lang: "en")

        XCTAssertEqual(fr.projection, "Projection")
        XCTAssertEqual(en.projection, "Projection")
        XCTAssertEqual(fr.moreActions, "Plus d'actions")
        XCTAssertEqual(en.moreActions, "More actions")
    }
}
