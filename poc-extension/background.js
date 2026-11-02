// background.js — service worker MV3.
// Stratégie auth : on ne se connecte JAMAIS nous-mêmes. On réutilise la session
// que Chrome possède déjà (cookie EMEASMSESSION posé par la connexion normale
// sur mon.adp.com). Route 1 : fetch depuis le SW (host_permissions ⇒ Chrome
// attache les cookies). Route 2 (fallback) : content script dans un onglet,
// requête same-origin identique à celle de la SPA.

import * as core from "./core.js";

const MON = "https://mon.adp.com";
const REFERER = `${MON}/static/redbox/`;
const PUNCH_PATH = "/events/time/v1/clock.punch";
const FALLBACK_APP_OID = "RDBX:2026.02";
const FALLBACK_AOID = "ldelcroix-hwx";

const LOG = (...args) => console.log("[ADPMaster]", ...args);

const state = {
  appOid: null,
  aoid: null,
  appOidPromise: null,
  aoidPromise: null,
  lastStatus: null,
  lastStatusAt: 0,
  swCooldownUntil: 0,
};

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function getSettings() {
  return chrome.storage.sync.get(core.DEFAULTS);
}

// ─── Cookies (lecture seule, best effort) ──────────────────────────────────

async function getCookies() {
  let session = null;
  let xsrf = null;
  try {
    const s1 = await chrome.cookies.get({ url: `${MON}/`, name: "EMEASMSESSION" });
    const x1 = await chrome.cookies.get({ url: `${MON}/`, name: "XSRF-TOKEN" });
    session = s1?.value ?? null;
    xsrf = x1?.value ?? null;
  } catch (e) {
    LOG("cookies.get échoué:", e.message);
  }

  if (!session || !xsrf) {
    // Cookie de domaine (.adp.com) : balayage large.
    try {
      const all = await chrome.cookies.getAll({ domain: "adp.com" });
      const byName = (n) => all.find((c) => c.name === n)?.value ?? null;
      if (!session) session = byName("EMEASMSESSION");
      if (!xsrf) xsrf = byName("XSRF-TOKEN");
    } catch (e) {
      LOG("cookies.getAll échoué:", e.message);
    }
  }
  LOG("getCookies ->", { session: !!session, xsrf: !!xsrf });
  return { session, xsrf, cookieRead: !!(session || xsrf) };
}

// ─── HTTP mon.adp.com (côté service worker) ────────────────────────────────

async function fetchRaw(path, { method = "GET", body, xsrf, appOid, timeoutMs = 10000 } = {}) {
  const headers = {
    accept: "application/json",
    "consumerappoid": appOid || FALLBACK_APP_OID,
    "rolecode": "employee",
    "cache-control": "no-cache",
    pragma: "no-cache",
  };
  if (method !== "GET") {
    headers["content-type"] = "application/json";
    if (xsrf) headers["x-xsrf-token"] = xsrf;
  }
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), timeoutMs);
  LOG(`fetch début ${method} ${path}`);
  try {
    const resp = await fetch(MON + path, {
      method,
      headers,
      body: body ? JSON.stringify(body) : undefined,
      credentials: "include",
      referrer: REFERER,
      signal: ctrl.signal,
    });
    const text = await resp.text();
    let json = null;
    try { json = text ? JSON.parse(text) : null; } catch { /* pas du JSON */ }
    LOG(`fetch ${method} ${path} ->`, resp.status, "ok=" + resp.ok, "json=" + !!json);
    return { status: resp.status, ok: resp.ok, json, text };
  } catch (e) {
    const isTimeout = e.name === "AbortError";
    LOG(`fetch ${method} ${path} ${isTimeout ? "TIMEOUT" : "ERREUR"}:`, e.message);
    return { status: 0, ok: false, json: null, text: "", error: isTimeout ? "timeout" : String(e) };
  } finally {
    clearTimeout(timer);
  }
}

// Version « intelligente » : résout consumerappoid puis délègue à fetchRaw.
async function fetchJson(path, opts = {}) {
  return fetchRaw(path, { ...opts, appOid: await getAppOid() });
}

// ─── Relais via un onglet mon.adp.com (same-origin) ────────────────────────

async function tabFetch(path, { method = "GET", body, xsrf, allowCreate = false } = {}) {
  const send = (tabId) =>
    new Promise((resolve) => {
      chrome.tabs.sendMessage(tabId, { action: "fetch", path, method, body, xsrf }, (resp) => {
        if (chrome.runtime.lastError) {
          resolve(null);
        } else {
          resolve(resp);
        }
      });
    });

  // Onglet déjà ouvert ?
  const tabs = await chrome.tabs.query({ url: "https://mon.adp.com/*" });
  LOG(`tabFetch ${method} ${path} — onglets mon.adp.com:`, tabs.map((t) => t.id).join(",") || "aucun");
  for (const t of tabs) {
    if (t.id == null) continue;
    const r = await send(t.id);
    if (r) return r;
  }

  if (!allowCreate) return null;

  // Onglet caché créé pour l'occasion
  let tabId = null;
  try {
    const tab = await chrome.tabs.create({ url: `${MON}/static/redbox/`, active: false });
    tabId = tab.id ?? null;
    LOG("onglet caché créé:", tabId);
    const deadline = Date.now() + 30000;
    while (Date.now() < deadline) {
      await sleep(1000);
      if (tabId == null) return null;
      try {
        const t = await chrome.tabs.get(tabId);
        // Redirigé hors de mon.adp.com => page de connexion => session expirée.
        if (t.url && !t.url.startsWith(MON)) {
          LOG("onglet caché redirigé vers:", t.url);
          return { ok: false, status: 302 };
        }
      } catch {
        return null; // onglet fermé
      }
      const r = await send(tabId);
      if (r) return r;
    }
    LOG("onglet caché: délai dépassé");
    return null;
  } finally {
    if (tabId != null) chrome.tabs.remove(tabId).catch(() => {});
  }
}

// ─── Identité / version (découverte dynamique) ─────────────────────────────

async function getAppOid() {
  if (state.appOid) return state.appOid;
  // Réentrance : une seule résolution en vol, sinon on boucle à l'infini
  // (fetchJson → getAppOid → fetchJson → getAppOid → …).
  if (state.appOidPromise) return state.appOidPromise;
  state.appOidPromise = (async () => {
    try {
      const stored = (await chrome.storage.local.get("appOid")).appOid;
      if (stored) {
        state.appOid = stored;
        return stored;
      }
      const r = await fetchRaw("/redboxapi/core/v1/version", {});
      const v = r.json?.ui?.version;
      if (v) {
        const [major, minor] = v.split(".");
        state.appOid = `RDBX:${major}.${minor}`;
        chrome.storage.local.set({ appOid: state.appOid });
        return state.appOid;
      }
    } catch (e) {
      LOG("getAppOid erreur:", e.message);
    }
    return FALLBACK_APP_OID;
  })();
  const result = await state.appOidPromise;
  state.appOidPromise = null;
  state.appOid = state.appOid || result;
  LOG("getAppOid ->", state.appOid);
  return state.appOid;
}

async function getAoid() {
  if (state.aoid) return state.aoid;
  if (state.aoidPromise) return state.aoidPromise;
  state.aoidPromise = (async () => {
    try {
      const stored = (await chrome.storage.local.get("aoid")).aoid;
      if (stored) {
        state.aoid = stored;
        return stored;
      }
      const r = await fetchJson("/redboxapi/identity/v1/self?isFuse=true");
      if (r.ok && r.json?.associateoid) {
        state.aoid = r.json.associateoid;
        chrome.storage.local.set({ aoid: state.aoid });
        return state.aoid;
      }
    } catch (e) {
      LOG("getAoid erreur:", e.message);
    }
    return FALLBACK_AOID;
  })();
  const result = await state.aoidPromise;
  state.aoidPromise = null;
  state.aoid = state.aoid || result;
  LOG("getAoid ->", state.aoid);
  return state.aoid;
}

// ─── Punch ──────────────────────────────────────────────────────────────────

function punchPayload(aoid) {
  return {
    events: [{
      originator: { deviceID: "MyADP" },
      data: {
        transform: { clockEntry: { entryDateTime: core.localISO() } },
        eventContext: { associateOID: aoid },
      },
      serviceCategoryCode: { codeValue: "time" },
      eventNameCode: { codeValue: "clock.punch,clockOffline.punch,crewClock.punch" },
    }],
  };
}

function interpretPunch(resp) {
  if (resp?.ok && resp.json?.events?.[0]?.eventStatusCode?.codeValue === "complete") {
    return { ok: true, status: resp.status };
  }
  return { ok: false, status: resp.status ?? null, error: "not_complete" };
}

async function doPunch() {
  const { xsrf } = await getCookies();
  const aoid = await getAoid();
  const payload = punchPayload(aoid);
  const ts = payload.events[0].data.transform.clockEntry.entryDateTime;
  const entriesPath = `/time/v2/workers/${aoid}/clock-entries`;
  const swStalled = Date.now() < state.swCooldownUntil;

  // Route 1 : directe (SW). Exige le jeton XSRF + cookies attachés par Chrome.
  let directErr = null;
  if (xsrf && !swStalled) {
    const r = await fetchJson(PUNCH_PATH, { method: "POST", body: payload, xsrf });
    const verdict = interpretPunch(r);
    if (verdict.ok) {
      state.lastStatusAt = 0;
      LOG("punch OK — route directe");
      return { ok: true, route: "direct", ts };
    }
    if (r.error === "timeout") {
      // Réponse jamais venue : le punch a pu atterrir quand même. Vérifier
      // via l'onglet avant de retenter (évite un double pointage).
      LOG("punch direct TIMEOUT — vérification via onglet");
      state.swCooldownUntil = Date.now() + 5 * 60 * 1000;
      const check = await tabFetch(entriesPath, { method: "GET" });
      const landed = check?.ok && Array.isArray(check.json?.clockEntries)
        && check.json.clockEntries.some((e) => e.entryDateTime === ts);
      if (landed) {
        LOG("punch confirmé côté serveur malgré le timeout");
        state.lastStatusAt = 0;
        return { ok: true, route: "direct", ts };
      }
      directErr = { ok: false, error: "timeout" };
    } else if (r.status === 401 || r.status === 302 || r.status === 0) {
      directErr = { ok: false, error: "session_expired" };
    } else {
      directErr = verdict;
    }
  } else {
    LOG("punch: route directe ignorée", xsrf ? "(SW en cooldown)" : "(pas de XSRF lisible)");
  }

  // Route 2 : onglet (same-origin).
  const viaTab = await tabFetch(PUNCH_PATH, { method: "POST", body: payload, xsrf, allowCreate: true });
  state.lastStatusAt = 0;
  if (viaTab) {
    const verdict = interpretPunch(viaTab);
    if (verdict.ok) {
      LOG("punch OK — route onglet");
      return { ok: true, route: "tab", ts };
    }
    if (verdict.status === 401 || verdict.status === 302 || verdict.status === 0) {
      return { ok: false, error: "session_expired", route: "tab" };
    }
    return { ok: false, error: "not_complete", route: "tab", status: verdict.status };
  }
  LOG("punch: aucune route n'a abouti");
  return directErr ?? { ok: false, error: "punch_failed" };
}

// ─── État / status ──────────────────────────────────────────────────────────

async function buildStatus({ allowCreateTab = false } = {}) {
  const { session, xsrf } = await getCookies();
  const s = await getSettings();
  LOG("buildStatus: réglages lus");
  const target = s.targetHours * 60 + s.targetMinutes;

  let validSession = false;
  let rawEntries = [];
  let probe = { via: "sw", status: null, isJson: false };

  const aoid = await getAoid();
  LOG("buildStatus: aoid =", aoid);
  const entriesPath = `/time/v2/workers/${aoid}/clock-entries`;
  const swStalled = Date.now() < state.swCooldownUntil;

  if (!swStalled) {
    try {
      const r = await fetchJson(entriesPath);
      if (r.error === "timeout") {
        state.swCooldownUntil = Date.now() + 5 * 60 * 1000;
        LOG("buildStatus: SW stallé — cooldown 5 min");
      }
      probe = { via: "sw", status: r.status, isJson: !!r.json };
      if (r.ok && r.json) {
        validSession = true;
        rawEntries = r.json.clockEntries ?? [];
      }
    } catch (e) {
      probe = { via: "sw", status: null, error: String(e) };
    }
  } else {
    probe = { via: "sw", status: null, skipped: true };
    LOG("buildStatus: sonde SW sautée (cooldown)");
  }

  if (!validSession) {
    const viaTab = await tabFetch(entriesPath, { method: "GET", allowCreate: allowCreateTab });
    if (viaTab?.ok && viaTab.json) {
      validSession = true;
      rawEntries = viaTab.json.clockEntries ?? [];
      probe = { via: "tab", status: viaTab.status, isJson: true };
    }
  }

  const day = core.computeDay(
    rawEntries,
    new Date(),
    target,
    s.lunchMinutes,
    s.lunchWindowStart,
    s.lunchWindowEnd,
  );

  const st = {
    session: !!session,
    validSession,
    worked: day.worked,
    remaining: day.remaining,
    target,
    lunchDetected: day.lunchDetected,
    lunchAdjust: day.lunchAdjust,
    open: day.open,
    nextAction: day.nextAction,
    entries: day.entries,
    suggestedClockOut: day.suggestedClockOut,
    today: day.today,
    startedBeforeLunch: day.startedBeforeLunch,
    debug: { cookieEmea: !!session, cookieXsrf: !!xsrf, probe },
  };
  LOG("buildStatus ->", { validSession, session: !!session, probe, entries: rawEntries.length });
  return st;
}

async function getStatus(force = false, { allowCreateTab = false } = {}) {
  const now = Date.now();
  if (!force && state.lastStatus && now - state.lastStatusAt < 15000) {
    return state.lastStatus;
  }
  const st = await buildStatus({ allowCreateTab });
  state.lastStatus = st;
  state.lastStatusAt = now;
  return st;
}

// ─── Diagnostic ─────────────────────────────────────────────────────────────

async function diagnose() {
  const rep = { version: chrome.runtime.getManifest().version };
  try {
    const p = await chrome.permissions.getAll();
    rep.origins = p.origins ?? [];
    rep.permissions = p.permissions ?? [];
  } catch (e) {
    rep.origins = ["ERR: " + e.message];
  }
  const c = await getCookies();
  rep.cookies = { emea: !!c.session, xsrf: !!c.xsrf };
  try {
    const r = await fetchJson("/redboxapi/core/v1/version");
    rep.api = {
      status: r.status,
      isJson: !!r.json,
      body: (r.json ? JSON.stringify(r.json) : r.text || "").slice(0, 200),
    };
  } catch (e) {
    rep.api = { error: String(e) };
  }
  try {
    const tabs = await chrome.tabs.query({ url: "https://mon.adp.com/*" });
    rep.tabs = tabs.map((t) => ({ id: t.id, url: (t.url || "").slice(0, 90) }));
  } catch (e) {
    rep.tabs = ["ERR: " + e.message];
  }
  return rep;
}

// ─── Notifications ──────────────────────────────────────────────────────────

async function evaluateNotifications(st) {
  if (!st.validSession || !st.open) return;
  const s = await getSettings();
  const str = core.STR[s.lang] || core.STR.fr;
  const today = st.today;

  // Objectif atteint : proposer de pointer la sortie.
  if (s.notifyEnabled && st.remaining <= 0) {
    const key = `lastPunchOutNotify:${today}`;
    const last = (await chrome.storage.local.get(key))[key];
    if (!last) {
      LOG("notification: objectif atteint");
      chrome.notifications.create("punchOut", {
        type: "basic",
        title: str.notifTargetTitle,
        message: str.notifTargetBody.replace("{t}", core.formatDuration(st.target)),
        buttons: [{ title: str.notifTargetPunch }, { title: str.notifTargetOpen }],
        requireInteraction: true,
      });
      await chrome.storage.local.set({ [key]: Date.now() });
    }
  }

  // Rappel pause déjeuner : 30 min après la fin de fenêtre, toujours en entrée.
  if (s.lunchReminderEnabled && st.lunchDetected === null && st.startedBeforeLunch) {
    const d = new Date();
    const nowMin = d.getHours() * 60 + d.getMinutes();
    if (nowMin >= core.parseHHMM(s.lunchWindowEnd) + 30) {
      const key = `lastLunchNotify:${today}`;
      const last = (await chrome.storage.local.get(key))[key];
      if (!last) {
        LOG("notification: rappel pause déjeuner");
        chrome.notifications.create("lunchReminder", {
          type: "basic",
          title: str.notifLunchTitle,
          message: str.notifLunchBody,
        });
        await chrome.storage.local.set({ [key]: Date.now() });
      }
    }
  }
}

chrome.notifications.onButtonClicked.addListener((id, btnIdx) => {
  if (id === "punchOut" && btnIdx === 0) {
    LOG("notification: bouton Pointer cliqué");
    doPunch()
      .then((r) => {
        LOG("punch depuis notification ->", r);
        refreshBadge();
      })
      .catch((e) => LOG("punch notification échoué:", e));
  } else {
    chrome.tabs.create({ url: `${MON}/static/redbox/` });
  }
  chrome.notifications.clear(id).catch(() => {});
});

chrome.notifications.onClicked.addListener((id) => {
  chrome.tabs.create({ url: `${MON}/static/redbox/` });
  chrome.notifications.clear(id).catch(() => {});
});

// ─── Badge ──────────────────────────────────────────────────────────────────

async function refreshBadge() {
  try {
    const st = await buildStatus();
    state.lastStatus = st;
    state.lastStatusAt = Date.now();
    let text = "";
    let color = "#6b7280";
    if (!st.validSession) {
      text = "!";
      color = "#b91c1c";
    } else if (st.remaining > 0) {
      const h = Math.floor(st.remaining / 60);
      const m = st.remaining % 60;
      text = h > 0 ? `${h}h${String(m).padStart(2, "0")}` : `${m}m`;
      color = st.open ? "#b45309" : "#2563eb";
    } else {
      text = "OK";
      color = "#15803d";
    }
    await chrome.action.setBadgeText({ text });
    await chrome.action.setBadgeBackgroundColor({ color });
    await evaluateNotifications(st);
  } catch (e) {
    LOG("refreshBadge erreur:", e.message);
  }
}

// ─── Messages popup ─────────────────────────────────────────────────────────

chrome.runtime.onMessage.addListener((req, _sender, sendResponse) => {
  LOG("message reçu:", req?.action);
  if (req?.action === "contentReady") {
    refreshBadge();
    return false;
  }
  (async () => {
    switch (req?.action) {
      case "ping":
        return { ok: true, pong: true, version: chrome.runtime.getManifest().version };
      case "status":
        return { ok: true, status: await getStatus(false, { allowCreateTab: true }) };
      case "punch":
        return { ok: true, result: await doPunch() };
      case "refresh":
        return { ok: true, status: await getStatus(true, { allowCreateTab: true }) };
      case "diagnose":
        return { ok: true, report: await diagnose() };
      case "badgeRefresh":
        await refreshBadge();
        return { ok: true };
      default:
        return { ok: false, error: "unknown_action" };
    }
  })().then(sendResponse).catch((e) => {
    LOG("handler erreur:", e);
    try { sendResponse({ ok: false, error: "internal", detail: String(e) }); } catch { /* port fermé */ }
  });
  return true; // async
});

// ─── Cycle de vie ───────────────────────────────────────────────────────────

chrome.runtime.onInstalled.addListener((details) => {
  LOG("installé:", details.reason);
  chrome.alarms.create("badge", { periodInMinutes: 1 });
  refreshBadge();
});
chrome.runtime.onStartup.addListener(refreshBadge);

chrome.alarms.onAlarm.addListener((a) => {
  if (a.name === "badge") refreshBadge();
});

LOG("service worker démarré, version", chrome.runtime.getManifest().version);
