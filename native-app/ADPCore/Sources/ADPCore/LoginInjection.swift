// LoginInjection.swift — the JavaScript handed to the real ADP sign-in page, and
// the pure decision helper that tells the login flow when to stop waiting.
//
// Scope: this file produces STRINGS only (no WebKit import). The app evaluates
// them in its transient WKWebView, on the real ADP page — re-implementing ADP's
// sign-in API would be blocked by Akamai Bot Manager, so the form itself is the
// only entry point.
//
// The sign-in has two screens in one document: `sdf-input#login-form_username` +
// `sdf-button#verifUseridBtn`, then `sdf-input#login-form_password` +
// `sdf-button#signBtn`. ADP may skip the first one ("remember user ID"). Each
// `sdf-input` hydrates asynchronously: its open shadow root holds the real
// `<input>`, which is what the scripts read and write.
//
// Security: the scripts carry the login/password in as JS literals (escaped by
// `jsStringLiteral`) and never return them; fill scripts return a boolean only.
// `captureScript` is the single exception — it posts the typed PASSWORD (only)
// after a MANUAL sign-in so it can be offered for saving.
//
// Every script is an IIFE, terminated by semicolons only (no `//` comments), so it
// stays valid whether it is evaluated as-is or collapsed to a single line.

import Foundation

// MARK: - Attempt phases

/// Outcome of one auto-login attempt, as seen from the web view's URL + clock.
public enum LoginAttemptPhase: Equatable {
    /// Still on the sign-in page, before the timeout.
    case inProgress
    /// The redbox app landed: the session exists.
    case succeeded
    /// The sign-in page is still showing after the timeout (form not accepted,
    /// wrong password, bot check, network…).
    case failed
}

// MARK: - Scripts

public enum LoginInjection {

    // MARK: ADP element ids

    static let usernameId = "login-form_username"
    static let nextId = "verifUseridBtn"
    static let passwordId = "login-form_password"
    static let signInId = "signBtn"

    // MARK: Shared JS (injected into the scripts below)

    /// `field(id)` is the INNER `<input>` of an `sdf-input` host (null until the
    /// component has hydrated); `control(id)` is an `sdf-button` host.
    private static let domJS = """
    function field(id){var host=document.getElementById(id);try{return host&&host.shadowRoot?host.shadowRoot.querySelector("input"):null;}catch(e){return null;}}
    function control(id){return document.getElementById(id);}
    function enabled(el){return !!el&&!el.hasAttribute("disabled")&&el.getAttribute("aria-disabled")!=="true";}
    """

    /// `fill` types like a keystroke (`execCommand("insertText")` makes WebKit
    /// fire trusted `beforeinput`/`input`); if that fails or does not read back,
    /// `assign` uses the native value setter + composed `input`/`change` events
    /// (composed so they cross the shadow boundary to the component).
    private static let setterJS = """
    var d=Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,"value");
    function assign(inner,value){try{if(d&&d.set){d.set.call(inner,value);}else{inner.value=value;}inner.dispatchEvent(new Event("input",{bubbles:true,composed:true}));inner.dispatchEvent(new Event("change",{bubbles:true,composed:true}));}catch(e){}}
    function fill(inner,value){if(!inner){return false;}var typed=false;try{inner.focus();inner.select();typed=document.execCommand("insertText",false,value);}catch(e){typed=false;}if(!typed||inner.value!==value){assign(inner,value);}return inner.value===value;}
    """

    /// Visible proof that the app is driving the page: an orange frame around
    /// the viewport; the ADP logo, padlock icon, footer and "Bienvenue" heading
    /// hidden. CSS for what a selector can reach, one text walk per document for
    /// the heading (CSS cannot match text). Never throws.
    private static let markerJS = """
    function markInjected(){try{if(!document.getElementById("adp-master-mark")){var s=document.createElement("style");s.id="adp-master-mark";s.textContent="html{box-shadow:inset 0 0 0 4px #ff9500!important}img[alt*='ADP' i],img[src*='logo' i],[class*='logo' i] img,[class*='logo' i] svg,[icon*='lock' i],[icon-name*='lock' i],sdf-icon[name*='lock' i],img[src*='lock' i],img[alt*='lock' i],img[alt*='cadenas' i],svg[class*='lock' i],footer,[role='contentinfo']{display:none!important}";(document.head||document.documentElement).appendChild(s);}
    var re=new RegExp("^\\\\s*(bienvenue|welcome)","i");var list=document.querySelectorAll("h1,h2,h3,h4,p,sdf-heading,[role='heading']");for(var i=0;i<list.length;i++){var el=list[i];if(el.children&&el.children.length>0){continue;}if(re.test(String(el.textContent||""))){el.style.display="none";}}}catch(e){}}
    """

    // MARK: Probe (polled by the login flow)

    /// `"password"` when the password field has hydrated (checked first: the
    /// remember-me path lands there directly), `"user"` when the username field
    /// has hydrated AND the Next control exists, `"none"` otherwise.
    public static let screenProbeScript = #"""
    (function(){
    \#(domJS)
    if(field("\#(passwordId)")){return "password";}
    if(field("\#(usernameId)")&&control("\#(nextId)")){return "user";}
    return "none";
    })()
    """#

    /// Diagnostic snapshot of what the page actually exposes when a screen poll
    /// times out: the document visibility plus the presence of each host and of
    /// its hydrated inner input. Returns a JSON string; never a field value.
    public static let screenDiagnosticsScript = #"""
    (function(){
    \#(domJS)
    return JSON.stringify({vis:document.visibilityState,userHost:control("\#(usernameId)")?true:false,userInput:field("\#(usernameId)")?true:false,next:control("\#(nextId)")?true:false,passHost:control("\#(passwordId)")?true:false,passInput:field("\#(passwordId)")?true:false});
    })()
    """#

    // MARK: Fill

    /// Fills the username into the inner input. Returns a boolean readback.
    public static func usernameFillScript(login: String) -> String {
        fillScript(fieldId: usernameId, value: login)
    }

    /// Fills the password into the inner input (left focused, as a human would).
    /// Returns a boolean readback.
    public static func passwordFillScript(password: String) -> String {
        fillScript(fieldId: passwordId, value: password)
    }

    private static func fillScript(fieldId: String, value: String) -> String {
        #"""
        (function(){
        \#(domJS)
        \#(setterJS)
        \#(markerJS)
        markInjected();
        return fill(field("\#(fieldId)"),\#(jsStringLiteral(value)));
        })()
        """#
    }

    // MARK: Click

    /// Clicks an `sdf-button` by id. Returns `"notfound"`, `"disabled"`, or
    /// `"found"` once clicked. The slotted label `<span>` is clicked when present:
    /// its event path runs through the component exactly like a human click.
    public static func clickScript(controlId: String) -> String {
        #"""
        (function(){
        \#(domJS)
        var el=control("\#(controlId)");
        if(!el){return "notfound";}
        if(!enabled(el)){return "disabled";}
        (el.querySelector("span")||el).click();
        return "found";
        })()
        """#
    }

    public static let nextClickScript = clickScript(controlId: nextId)
    public static let signInClickScript = clickScript(controlId: signInId)

    // MARK: Clear

    /// Empties both inner inputs, for the fallback-to-manual path: a half-filled
    /// form would look like a wrong login to the user.
    public static let clearScript = #"""
    (function(){
    \#(domJS)
    \#(setterJS)
    var user=field("\#(usernameId)");if(user){assign(user,"");}
    var pass=field("\#(passwordId)");if(pass){assign(pass,"");}
    return "cleared";
    })()
    """#

    // MARK: Manual capture

    /// Capture-phase listeners that OBSERVE the manual sign-in (never cancel the
    /// page's own handling, so the Bot Manager sensors see an untouched flow): a
    /// click whose composed path crosses `#signBtn`, or Enter in the password
    /// field, posts `{"password":…}` when it is non-empty. The login is known
    /// natively. Returns `"installed"`, or `"already"` on a second install.
    public static let captureScript = #"""
    (function(){
    if(window.__adpMasterCapture){return "already";}
    window.__adpMasterCapture=true;
    \#(domJS)
    function crosses(event,el){if(!el){return false;}var path=typeof event.composedPath==="function"?event.composedPath():[event.target];return path.indexOf(el)>=0;}
    function post(){var inner=field("\#(passwordId)");var password=inner?String(inner.value||""):"";if(!password){return;}try{window.webkit.messageHandlers.adpCredential.postMessage(JSON.stringify({password:password}));}catch(e){}}
    document.addEventListener("click",function(event){if(crosses(event,control("\#(signInId)"))){post();}},true);
    document.addEventListener("keydown",function(event){if(event.key!=="Enter"){return;}if(crosses(event,control("\#(passwordId)"))||crosses(event,field("\#(passwordId)"))){post();}},true);
    return "installed";
    })()
    """#

    // MARK: - Escaping

    /// Escapes `string` for safe embedding inside a double-quoted JavaScript string
    /// literal, including the surrounding quotes.
    ///
    /// Quotes, backslashes and control characters are escaped as usual; every
    /// non-ASCII scalar is emitted as `\uXXXX` (surrogate pair above the BMP), so
    /// the result is pure ASCII and can't be broken by U+2028/U+2029 either.
    public static func jsStringLiteral(_ string: String) -> String {
        var out = "\""
        for scalar in string.unicodeScalars {
            switch scalar {
            case "\"":
                out += "\\\""
            case "\\":
                out += "\\\\"
            case "\n":
                out += "\\n"
            case "\r":
                out += "\\r"
            case "\t":
                out += "\\t"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    out += hexEscape(scalar.value)
                } else if scalar.value > 0x7E {
                    if scalar.value > 0xFFFF {
                        let offset = scalar.value - 0x1_0000
                        out += hexEscape(0xD800 + (offset >> 10))
                        out += hexEscape(0xDC00 + (offset & 0x3FF))
                    } else {
                        out += hexEscape(scalar.value)
                    }
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
        return out
    }

    private static func hexEscape(_ value: UInt32) -> String {
        let digits = String(value, radix: 16, uppercase: true)
        return "\\u" + String(repeating: "0", count: max(0, 4 - digits.count)) + digits
    }

    // MARK: - Attempt classification

    /// Pure decision helper for the auto-login attempt.
    ///
    /// - redbox landing (`/static/redbox`, any host casing) → `.succeeded`;
    /// - still on the sign-in page once `elapsed >= timeout` → `.failed`;
    /// - anything else (including a `nil` URL before the timeout) → `.inProgress`.
    public static func classifyAttempt(
        currentURL: String?,
        elapsed: TimeInterval,
        timeout: TimeInterval
    ) -> LoginAttemptPhase {
        if let currentURL, currentURL.lowercased().contains("/static/redbox") {
            return .succeeded
        }
        if elapsed >= timeout {
            return .failed
        }
        return .inProgress
    }
}
