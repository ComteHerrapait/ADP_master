// content.js — exécuté dans les onglets mon.adp.com.
// Rôle : relais de requêtes SAME-ORIGIN (exactement comme la SPA Angular :
// Origin https://mon.adp.com, cookies attachés, CSP respectée).
// Ne stocke jamais rien, ne lit que le cookie XSRF-TOKEN si nécessaire.

(function () {
  "use strict";

  function readCookie(name) {
    const m = document.cookie.match(new RegExp("(?:^|; )" + name + "=([^;]*)"));
    return m ? decodeURIComponent(m[1]) : null;
  }

  chrome.runtime.onMessage.addListener((req, _sender, sendResponse) => {
    if (req?.action !== "fetch") return false;

    (async () => {
      try {
        const method = req.method || "GET";
        const xsrf = req.xsrf || readCookie("XSRF-TOKEN");
        const headers = {
          accept: "application/json",
          "consumerappoid": req.appOid || "RDBX:2026.02",
          rolecode: "employee",
        };
        if (method !== "GET") {
          headers["content-type"] = "application/json";
          if (xsrf) headers["x-xsrf-token"] = xsrf;
        }
        const resp = await fetch(req.path, {
          method,
          credentials: "same-origin",
          headers,
          body: req.body ? JSON.stringify(req.body) : undefined,
        });
        const text = await resp.text();
        let json = null;
        try { json = JSON.parse(text); } catch { /* pas du JSON */ }
        sendResponse({ ok: resp.ok, status: resp.status, json, text });
      } catch (e) {
        sendResponse({ ok: false, error: "network", status: 0, detail: String(e) });
      }
    })();

    return true; // réponse asynchrone
  });

  // Annonce au service worker (débogage / état)
  try {
    chrome.runtime.sendMessage({ action: "contentReady" });
  } catch { /* SW indisponible */ }
})();
