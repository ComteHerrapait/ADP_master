// LoginInjectionTests — the JavaScript handed to ADP's real sign-in page, run
// against a small DOM stub in JavaScriptCore that models the real shape: an
// `sdf-input` host whose open shadow root holds the `<input>` (once hydrated), and
// an `sdf-button` host with a slotted `<span>` label. Plus the Swift→JS escaping
// and the attempt classifier.

import XCTest
import JavaScriptCore
@testable import ADPCore

final class LoginInjectionTests: XCTestCase {

    /// Shape of the real ADP account id (test-only fixture, not a secret).
    private let login = "abc123xyz"
    private let password = "pa\"ss\\word'é"

    // MARK: - DOM stub

    /// Hosts are added with `host(id, options)`; options: `shadow` (attach a
    /// shadow root), `hydrated` (render its inner input), `span` (slotted label),
    /// `attrs`. `execCommand("insertText")` inserts into the focused inner input
    /// unless `execMode` is "false". Every posted message is kept in `__posts`.
    private final class PageStub {
        private let context = JSContext()!
        private var jsError: String?

        init() {
            context.exceptionHandler = { [weak self] _, exception in
                self?.jsError = exception?.toString()
            }
            context.evaluateScript(Self.bootstrap)
        }

        @discardableResult
        func eval(_ script: String, file: StaticString = #filePath, line: UInt = #line) -> JSValue? {
            jsError = nil
            let value = context.evaluateScript(script)
            if let jsError {
                XCTFail("unexpected JS error: \(jsError)", file: file, line: line)
                self.jsError = nil
                return nil
            }
            return value
        }

        func host(_ id: String, _ options: String = "{}") {
            eval("__host(\(LoginInjection.jsStringLiteral(id)),\(options));")
        }

        func run(_ script: String, file: StaticString = #filePath, line: UInt = #line) -> String? {
            eval(script, file: file, line: line)?.toString()
        }

        func string(_ expression: String) -> String? { eval(expression)?.toString() }
        func int(_ expression: String) -> Int { Int(eval(expression)?.toInt32() ?? -1) }

        var posts: [String] {
            (context.objectForKeyedSubscript("__posts")?.toArray() ?? []).compactMap { $0 as? String }
        }

        private static let bootstrap = #"""
        var __hosts={};var __posts=[];var __styles=[];var __walks=0;var __focused=null;var __execMode="insert";
        var __listeners={click:[],keydown:[]};
        function HTMLInputElement(){}
        Object.defineProperty(HTMLInputElement.prototype,"value",{configurable:true,get:function(){return this.__value;},set:function(v){this.__value=String(v);}});
        function Event(type,opts){this.type=type;this.composed=!!(opts&&opts.composed);}
        function __input(){var i=Object.create(HTMLInputElement.prototype);i.__value="";i.events=[];i.focus=function(){__focused=i;};i.select=function(){};i.dispatchEvent=function(e){i.events.push(e.type+(e.composed?":composed":""));return true;};return i;}
        function __host(id,o){var h={id:id,attrs:o.attrs||{},clicks:0};
        h.hasAttribute=function(n){return Object.prototype.hasOwnProperty.call(h.attrs,n);};
        h.getAttribute=function(n){return h.hasAttribute(n)?h.attrs[n]:null;};
        h.removeAttribute=function(n){delete h.attrs[n];};
        h.click=function(){h.clicks++;};
        h.span=o.span?{clicks:0,click:function(){this.clicks++;}}:null;
        h.querySelector=function(s){return s==="span"?h.span:null;};
        if(o.shadow){h.inner=o.hydrated?__input():null;h.shadowRoot={querySelector:function(s){return s==="input"?h.inner:null;}};}
        __hosts[id]=h;return h;}
        var document={
        getElementById:function(id){return __hosts[id]||null;},
        execCommand:function(c,u,v){if(__execMode!=="insert"||!__focused){return false;}__focused.__value=v;return true;},
        addEventListener:function(t,fn,capture){if(capture&&__listeners[t]){__listeners[t].push(fn);}},
        createElement:function(){return {};},
        head:{appendChild:function(s){__styles.push(s);__hosts[s.id]=s;}},
        querySelectorAll:function(){__walks++;return [];}
        };
        var window={webkit:{messageHandlers:{adpCredential:{postMessage:function(s){__posts.push(String(s));}}}}};
        function __fire(type,path,key){var ev={type:type,key:key,target:path[0],composedPath:function(){return path;}};var l=__listeners[type];for(var i=0;i<l.length;i++){l[i](ev);}}
        function __clickOn(id){var h=__hosts[id];__fire("click",h.span?[h.span,h,document]:[h,document]);}
        function __enterIn(id){var h=__hosts[id];__fire("keydown",[h.inner,h.shadowRoot,h,document],"Enter");}
        """#
    }

    private let field = "{shadow:true,hydrated:true}"
    private let button = "{span:true}"

    // MARK: - Script shape

    private var allScripts: [String] {
        [
            LoginInjection.screenProbeScript,
            LoginInjection.screenDiagnosticsScript,
            LoginInjection.usernameFillScript(login: login),
            LoginInjection.passwordFillScript(password: password),
            LoginInjection.nextClickScript,
            LoginInjection.signInClickScript,
            LoginInjection.clearScript,
            LoginInjection.captureScript,
        ]
    }

    func testEveryScriptIsAnIIFEWithoutLineComments() {
        for script in allScripts {
            XCTAssertTrue(script.hasPrefix("(function(){"))
            XCTAssertTrue(script.hasSuffix("})()"))
            XCTAssertFalse(script.contains("//"))
        }
    }

    func testSecretsOnlyEnterThroughJsStringLiteral() {
        let user = LoginInjection.usernameFillScript(login: login)
        let escapedLogin = LoginInjection.jsStringLiteral(login)
        XCTAssertEqual(user.components(separatedBy: escapedLogin).count, 2)
        XCTAssertFalse(user.replacingOccurrences(of: escapedLogin, with: "").contains(login))

        let pass = LoginInjection.passwordFillScript(password: password)
        XCTAssertTrue(pass.contains(LoginInjection.jsStringLiteral(password)))
        XCTAssertFalse(pass.contains(password))

        for script in [LoginInjection.screenProbeScript, LoginInjection.nextClickScript,
                       LoginInjection.signInClickScript, LoginInjection.clearScript,
                       LoginInjection.captureScript] {
            XCTAssertFalse(script.contains(login))
            XCTAssertFalse(script.contains(password))
        }
    }

    func testCaptureNeverSuppressesThePageDefaultAction() {
        for word in ["preventDefault", "stopPropagation", "stopImmediatePropagation"] {
            XCTAssertFalse(LoginInjection.captureScript.contains(word))
        }
    }

    // MARK: - Probe

    func testProbeReportsNoneUserOrPassword() {
        let page = PageStub()
        XCTAssertEqual(page.run(LoginInjection.screenProbeScript), "none")
        // Host with a shadow root but no inner input yet: not hydrated.
        page.host("login-form_username", "{shadow:true}")
        page.host("verifUseridBtn", button)
        XCTAssertEqual(page.run(LoginInjection.screenProbeScript), "none")

        page.host("login-form_username", field)
        XCTAssertEqual(page.run(LoginInjection.screenProbeScript), "user")

        // Password wins even with screen 1 still present.
        page.host("login-form_password", field)
        XCTAssertEqual(page.run(LoginInjection.screenProbeScript), "password")
    }

    func testProbeNeedsTheNextControlForTheUserScreen() {
        let page = PageStub()
        page.host("login-form_username", field)
        XCTAssertEqual(page.run(LoginInjection.screenProbeScript), "none")
    }

    func testProbeReportsPasswordOnARememberMeScreen() {
        let page = PageStub()
        page.host("login-form_password", field)
        XCTAssertEqual(page.run(LoginInjection.screenProbeScript), "password")
    }

    // MARK: - Diagnostics

    /// The timeout diagnostics: valid JSON, boolean keys, and the visibility
    /// string — never a value typed in a field.
    func testDiagnosticsReportsVisibilityAndHydrationBooleans() throws {
        let page = PageStub()
        page.eval("document.visibilityState='hidden';")

        let empty = try XCTUnwrap(page.run(LoginInjection.screenDiagnosticsScript))
        let emptyObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(empty.utf8)) as? [String: Any]
        )
        XCTAssertEqual(emptyObject["vis"] as? String, "hidden")
        for key in ["userHost", "userInput", "next", "passHost", "passInput"] {
            XCTAssertEqual(emptyObject[key] as? Bool, false, "\(key) on an empty page")
        }

        // Host present but not hydrated: the host is seen, the inner input is not.
        page.host("login-form_username", "{shadow:true}")
        page.eval("__hosts['login-form_username'].inner=null;")
        page.host("verifUseridBtn", button)
        let partial = try XCTUnwrap(page.run(LoginInjection.screenDiagnosticsScript))
        let partialObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(partial.utf8)) as? [String: Any]
        )
        XCTAssertEqual(partialObject["userHost"] as? Bool, true)
        XCTAssertEqual(partialObject["userInput"] as? Bool, false)
        XCTAssertEqual(partialObject["next"] as? Bool, true)

        // Hydrated screens: every flag true, and no field value is ever returned.
        page.eval("document.visibilityState='visible';")
        page.host("login-form_username", field)
        page.host("login-form_password", field)
        page.eval("__hosts['login-form_username'].inner.__value='s3cret-PW';")
        let full = try XCTUnwrap(page.run(LoginInjection.screenDiagnosticsScript))
        let fullObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(full.utf8)) as? [String: Any]
        )
        XCTAssertEqual(fullObject["vis"] as? String, "visible")
        for key in ["userHost", "userInput", "next", "passHost", "passInput"] {
            XCTAssertEqual(fullObject[key] as? Bool, true, "\(key) on a hydrated page")
        }
        XCTAssertFalse(full.contains("s3cret-PW"))
    }

    // MARK: - Fill

    func testFillTypesThroughExecCommand() {
        let page = PageStub()
        page.host("login-form_username", field)
        XCTAssertEqual(page.run(LoginInjection.usernameFillScript(login: login)), "true")
        XCTAssertEqual(page.string("__hosts['login-form_username'].inner.value"), login)
        // Trusted typing: no synthetic events needed.
        XCTAssertEqual(page.int("__hosts['login-form_username'].inner.events.length"), 0)
    }

    func testFillFallsBackToTheNativeSetterWithComposedEvents() {
        let page = PageStub()
        page.eval("__execMode='false';")
        page.host("login-form_password", field)
        XCTAssertEqual(page.run(LoginInjection.passwordFillScript(password: password)), "true")
        XCTAssertEqual(page.string("__hosts['login-form_password'].inner.value"), password)
        XCTAssertEqual(page.string("__hosts['login-form_password'].inner.events.join(',')"),
                       "input:composed,change:composed")
    }

    func testFillReturnsFalseWithoutAnInnerInput() {
        let page = PageStub()
        XCTAssertEqual(page.run(LoginInjection.usernameFillScript(login: login)), "false")
        page.host("login-form_password", "{shadow:true}")
        XCTAssertEqual(page.run(LoginInjection.passwordFillScript(password: password)), "false")
    }

    func testMarkerInstallsItsStyleOnceAndWalksHeadingsEachFill() {
        let page = PageStub()
        page.host("login-form_username", field)
        _ = page.run(LoginInjection.usernameFillScript(login: login))
        _ = page.run(LoginInjection.usernameFillScript(login: login))
        XCTAssertEqual(page.int("__styles.length"), 1)
        // Screen 2 renders in place, so its heading is walked on the next fill.
        XCTAssertEqual(page.int("__walks"), 2)
    }

    // MARK: - Click

    func testClickReportsNotFoundDisabledOrFoundAndClicksTheLabel() {
        let page = PageStub()
        XCTAssertEqual(page.run(LoginInjection.nextClickScript), "notfound")

        page.host("verifUseridBtn", #"{span:true,attrs:{disabled:"","aria-disabled":"true"}}"#)
        XCTAssertEqual(page.run(LoginInjection.nextClickScript), "disabled")
        page.eval("__hosts.verifUseridBtn.removeAttribute('disabled');")
        XCTAssertEqual(page.run(LoginInjection.nextClickScript), "disabled")
        page.eval("__hosts.verifUseridBtn.removeAttribute('aria-disabled');")
        XCTAssertEqual(page.run(LoginInjection.nextClickScript), "found")
        XCTAssertEqual(page.int("__hosts.verifUseridBtn.span.clicks"), 1)
        XCTAssertEqual(page.int("__hosts.verifUseridBtn.clicks"), 0)
    }

    func testClickFallsBackToTheHostWithoutALabel() {
        let page = PageStub()
        page.host("signBtn")
        XCTAssertEqual(page.run(LoginInjection.signInClickScript), "found")
        XCTAssertEqual(page.int("__hosts.signBtn.clicks"), 1)
    }

    // MARK: - Clear

    func testClearEmptiesBothInnerInputs() {
        let page = PageStub()
        page.host("login-form_username", field)
        page.host("login-form_password", field)
        page.eval("__hosts['login-form_username'].inner.__value='u';__hosts['login-form_password'].inner.__value='p';")
        XCTAssertEqual(page.run(LoginInjection.clearScript), "cleared")
        XCTAssertEqual(page.string("__hosts['login-form_username'].inner.value"), "")
        XCTAssertEqual(page.string("__hosts['login-form_password'].inner.value"), "")
        XCTAssertEqual(page.string("__hosts['login-form_password'].inner.events.join(',')"),
                       "input:composed,change:composed")
        // Nothing to clear is not an error.
        XCTAssertEqual(PageStub().run(LoginInjection.clearScript), "cleared")
    }

    // MARK: - Capture

    private func capturePage(password: String) -> PageStub {
        let page = PageStub()
        page.host("login-form_password", field)
        page.host("signBtn", button)
        page.eval("__hosts['login-form_password'].inner.__value=\(LoginInjection.jsStringLiteral(password));")
        XCTAssertEqual(page.run(LoginInjection.captureScript), "installed")
        return page
    }

    func testCapturePostsOnlyThePasswordOnSignInClick() throws {
        let page = capturePage(password: "s3cret-PW")
        page.eval("__clickOn('signBtn');")
        XCTAssertEqual(page.posts.count, 1)
        let object = try JSONSerialization.jsonObject(with: Data(page.posts[0].utf8)) as? [String: String]
        XCTAssertEqual(object, ["password": "s3cret-PW"])
    }

    func testCapturePostsOnEnterInThePasswordField() {
        let page = capturePage(password: "s3cret-PW")
        page.eval("__enterIn('login-form_password');")
        XCTAssertEqual(page.posts, [#"{"password":"s3cret-PW"}"#])
    }

    func testCaptureIgnoresOtherClicksAndEmptyPasswords() {
        let page = capturePage(password: "")
        page.eval("__clickOn('signBtn');__enterIn('login-form_password');")
        XCTAssertEqual(page.posts, [])

        let other = capturePage(password: "s3cret-PW")
        other.host("verifUseridBtn", button)
        other.eval("__clickOn('verifUseridBtn');")
        XCTAssertEqual(other.posts, [])
    }

    func testCaptureInstallsOnce() {
        let page = capturePage(password: "s3cret-PW")
        XCTAssertEqual(page.run(LoginInjection.captureScript), "already")
        page.eval("__clickOn('signBtn');")
        XCTAssertEqual(page.posts.count, 1)
    }

    // MARK: - jsStringLiteral

    func testJsStringLiteralPlain() {
        XCTAssertEqual(LoginInjection.jsStringLiteral("abc123"), "\"abc123\"")
        XCTAssertEqual(LoginInjection.jsStringLiteral(""), "\"\"")
    }

    func testJsStringLiteralQuotes() {
        XCTAssertEqual(LoginInjection.jsStringLiteral("a\"b"), "\"a\\\"b\"")
        XCTAssertEqual(LoginInjection.jsStringLiteral("\""), "\"\\\"\"")
    }

    func testJsStringLiteralBackslash() {
        XCTAssertEqual(LoginInjection.jsStringLiteral("a\\b"), "\"a\\\\b\"")
    }

    func testJsStringLiteralNewline() {
        XCTAssertEqual(LoginInjection.jsStringLiteral("a\nb"), "\"a\\nb\"")
        XCTAssertEqual(LoginInjection.jsStringLiteral("a\rb"), "\"a\\rb\"")
        XCTAssertEqual(LoginInjection.jsStringLiteral("a\tb"), "\"a\\tb\"")
    }

    func testJsStringLiteralControlCharacter() {
        XCTAssertEqual(LoginInjection.jsStringLiteral("\u{01}"), "\"\\u0001\"")
        XCTAssertEqual(LoginInjection.jsStringLiteral("\u{7F}"), "\"\\u007F\"")
    }

    func testJsStringLiteralEmojiUsesSurrogatePair() {
        // U+1F600 😀 → D83D DE00
        XCTAssertEqual(LoginInjection.jsStringLiteral("😀"), "\"\\uD83D\\uDE00\"")
        XCTAssertEqual(LoginInjection.jsStringLiteral("a😀b"), "\"a\\uD83D\\uDE00b\"")
    }

    func testJsStringLiteralAccentedCharacter() {
        XCTAssertEqual(LoginInjection.jsStringLiteral("é"), "\"\\u00E9\"")
    }

    func testJsStringLiteralRoundtripsThroughJSON() throws {
        let tricky = "a\"b\\c\nd\te\u{01}é😀 \""
        let json = "{\"v\":\(LoginInjection.jsStringLiteral(tricky))}"
        let decoded = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        XCTAssertEqual(decoded?["v"] as? String, tricky)
    }

    // MARK: - classifyAttempt

    private let signInURL = "https://online.emea.adp.com/signin/v1?APPID=MonADP"

    func testClassifyRedboxURLSucceeds() {
        XCTAssertEqual(
            LoginInjection.classifyAttempt(
                currentURL: "https://mon.adp.com/static/redbox/",
                elapsed: 0,
                timeout: 20
            ),
            .succeeded
        )
        // Landing detected even long after the timeout: the session exists.
        XCTAssertEqual(
            LoginInjection.classifyAttempt(
                currentURL: "https://mon.adp.com/static/redbox/home",
                elapsed: 90,
                timeout: 20
            ),
            .succeeded
        )
    }

    func testClassifySignInPastTimeoutFails() {
        XCTAssertEqual(
            LoginInjection.classifyAttempt(currentURL: signInURL, elapsed: 20, timeout: 20),
            .failed
        )
        XCTAssertEqual(
            LoginInjection.classifyAttempt(currentURL: signInURL, elapsed: 42, timeout: 20),
            .failed
        )
    }

    func testClassifySignInBeforeTimeoutIsInProgress() {
        XCTAssertEqual(
            LoginInjection.classifyAttempt(currentURL: signInURL, elapsed: 19.9, timeout: 20),
            .inProgress
        )
        XCTAssertEqual(
            LoginInjection.classifyAttempt(currentURL: signInURL, elapsed: 0, timeout: 20),
            .inProgress
        )
    }

    func testClassifyNilURLBeforeTimeoutIsInProgress() {
        XCTAssertEqual(
            LoginInjection.classifyAttempt(currentURL: nil, elapsed: 1, timeout: 20),
            .inProgress
        )
        // Without a URL the timeout is the only signal left.
        XCTAssertEqual(
            LoginInjection.classifyAttempt(currentURL: nil, elapsed: 20, timeout: 20),
            .failed
        )
    }

    // MARK: - Strings (keys the app task references)

    func testAutoLoginStringsExistInBothLanguages() {
        let fr = Strings(lang: "fr")
        let en = Strings(lang: "en")

        XCTAssertEqual(fr.autoAttempt, "Connexion automatique…")
        XCTAssertEqual(en.autoAttempt, "Signing in automatically…")
        XCTAssertEqual(fr.autoFailed, "Connexion automatique impossible — saisie manuelle")
        XCTAssertEqual(en.autoFailed, "Auto sign-in failed — sign in manually")
        XCTAssertEqual(fr.saveOfferTitle, "Enregistrer le mot de passe ?")
        XCTAssertEqual(en.saveOfferTitle, "Save this password?")
        XCTAssertEqual(fr.saveOfferBody, "Connexion en un clic, sans mot de passe.")
        XCTAssertEqual(en.saveOfferBody, "One-click sign-in, no password.")
        XCTAssertEqual(fr.saveYes, "Enregistrer")
        XCTAssertEqual(en.saveYes, "Save")
        XCTAssertEqual(fr.saveNo, "Non merci")
        XCTAssertEqual(en.saveNo, "No thanks")
        XCTAssertEqual(fr.autoLogin, "Connexion automatique")
        XCTAssertEqual(en.autoLogin, "Sign in automatically")
        XCTAssertEqual(fr.autoLoginHeadless, "Connexion en arrière-plan")
        XCTAssertEqual(en.autoLoginHeadless, "Sign in in the background")
        XCTAssertEqual(fr.autoLoginHeadlessHint, "Aucune fenêtre de navigateur n'est affichée")
        XCTAssertEqual(en.autoLoginHeadlessHint, "No browser window is shown")
        XCTAssertEqual(fr.forgetCredentials, "Oublier les identifiants…")
        XCTAssertEqual(en.forgetCredentials, "Forget Saved Credentials…")
        XCTAssertEqual(fr.forgetConfirmTitle, "Oublier les identifiants enregistrés ?")
        XCTAssertEqual(en.forgetConfirmTitle, "Forget saved credentials?")
        XCTAssertEqual(fr.forgetConfirmMessage, "Le mot de passe enregistré sera supprimé du trousseau.")
        XCTAssertEqual(en.forgetConfirmMessage, "The saved password will be removed from the keychain.")
        XCTAssertEqual(fr.forgetConfirmAction, "Oublier")
        XCTAssertEqual(en.forgetConfirmAction, "Forget")
        XCTAssertEqual(fr.logout, "Se déconnecter")
        XCTAssertEqual(en.logout, "Log Out")
    }

    func testSettingsAndAboutStringsExistInBothLanguages() {
        let fr = Strings(lang: "fr")
        let en = Strings(lang: "en")

        XCTAssertEqual(fr.settingsMenuItem, "Réglages")
        XCTAssertEqual(en.settingsMenuItem, "Settings")
        XCTAssertEqual(fr.quit, "Quitter")
        XCTAssertEqual(en.quit, "Quit")
        XCTAssertEqual(fr.back, "Retour")
        XCTAssertEqual(en.back, "Back")
        XCTAssertEqual(fr.aboutSection, "À propos")
        XCTAssertEqual(en.aboutSection, "About")
        XCTAssertEqual(fr.openAdp, "Ouvrir mon.adp.com")
        XCTAssertEqual(en.openAdp, "Open mon.adp.com")
        XCTAssertEqual(fr.langSystemDefault, "Langue du système")
        XCTAssertEqual(en.langSystemDefault, "System default")
        XCTAssertEqual(fr.hoursLabel, "Heures")
        XCTAssertEqual(en.hoursLabel, "Hours")
        XCTAssertEqual(fr.minutesLabel, "Minutes")
        XCTAssertEqual(en.minutesLabel, "Minutes")
        XCTAssertEqual(fr.workDaySection, "Journée de travail")
        XCTAssertEqual(en.workDaySection, "Work day")
        XCTAssertEqual(fr.remindersSection, "Rappels")
        XCTAssertEqual(en.remindersSection, "Reminders")
        XCTAssertEqual(fr.generalSection, "Général")
        XCTAssertEqual(en.generalSection, "General")
        XCTAssertEqual(fr.adpAccountSection, "Compte ADP")
        XCTAssertEqual(en.adpAccountSection, "ADP account")
        XCTAssertEqual(fr.mcpAccessLabel, "Accès MCP")
        XCTAssertEqual(en.mcpAccessLabel, "MCP access")
        XCTAssertEqual(
            fr.mcpAccessHint,
            "Serveur local pour les assistants IA. Désactivé par défaut. Aucune activité quand il est désactivé."
        )
        XCTAssertEqual(
            en.mcpAccessHint,
            "Local server for AI assistants. Off by default. No activity while disabled."
        )
    }

    /// Outage wording must be distinct from the auth wording, in both languages.
    func testOutageStringsExistInBothLanguages() {
        let fr = Strings(lang: "fr")
        let en = Strings(lang: "en")

        XCTAssertEqual(fr.outageTitle(502), "ADP indisponible (502)")
        XCTAssertEqual(en.outageTitle(502), "ADP unavailable (502)")
        XCTAssertEqual(fr.outageTitle(0), "ADP indisponible (réseau)")
        XCTAssertEqual(en.outageTitle(0), "ADP unavailable (network)")
        XCTAssertEqual(fr.outageTooltip(502), "ADP indisponible (HTTP 502)")
        XCTAssertEqual(en.outageTooltip(502), "ADP unavailable (HTTP 502)")
        XCTAssertEqual(
            fr.outageDetail(502),
            "ADP ne répond pas (HTTP 502 — passerelle défaillante). Les tentatives reprennent automatiquement."
        )
        XCTAssertEqual(
            en.outageDetail(502),
            "ADP is not responding (HTTP 502 — bad gateway). Retrying automatically."
        )
        XCTAssertEqual(fr.outageReason(503), "service indisponible")
        XCTAssertEqual(en.outageReason(503), "service unavailable")
        XCTAssertEqual(fr.outageReason(504), "délai de la passerelle dépassé")
        XCTAssertEqual(en.outageReason(504), "gateway timeout")
        XCTAssertEqual(fr.retry, "Réessayer")
        XCTAssertEqual(en.retry, "Retry")
        XCTAssertEqual(fr.notifOutageTitle, "ADP indisponible")
        XCTAssertEqual(en.notifOutageTitle, "ADP unavailable")
    }
}
