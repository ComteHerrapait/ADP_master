// popup.js — interface. Module ES : importe textes et valeurs par défaut depuis core.js.
// Toute la logique métier est dans le SW.

import { STR, DEFAULTS } from "./core.js";

const $ = (id) => document.getElementById(id);

let lang = "fr";
let status = null;
let routeInfo = "";

const LOG = (...args) => console.log("[ADPMasterPopup]", ...args);

const t = (key, vars = {}) => {
  let s = (STR[lang] && STR[lang][key]) || STR.fr[key] || key;
  for (const [k, v] of Object.entries(vars)) s = s.replace(`{${k}}`, v);
  return s;
};

function applyI18n() {
  document.querySelectorAll("[data-i18n]").forEach((el) => {
    el.textContent = t(el.dataset.i18n);
  });
  renderPunchButton();
}

function fmtDur(min) {
  const m = Math.max(0, Math.round(min));
  return `${Math.floor(m / 60)}h ${String(m % 60).padStart(2, "0")}m`;
}

function fmtClock(min) {
  const m = ((min % 1440) + 1440) % 1440;
  return `${String(Math.floor(m / 60)).padStart(2, "0")}:${String(m % 60).padStart(2, "0")}`;
}

function setMsg(text, kind) {
  const el = $("msg");
  el.textContent = text;
  el.className = "msg" + (kind ? ` ${kind}` : "") + (text ? "" : " hidden");
}

async function send(action, payload = {}) {
  try {
    const res = await chrome.runtime.sendMessage({ action, ...payload });
    if (res === undefined) return { ok: false, error: "sw_dead" };
    return res;
  } catch (e) {
    LOG("sendMessage échoué:", e.message);
    return { ok: false, error: "sw_dead", detail: String(e) };
  }
}

function renderStatus(st) {
  status = st;
  const dot = $("sessionDot");
  if (st.validSession) dot.className = "dot green";
  else if (st.session) dot.className = "dot amber";
  else dot.className = "dot red";

  const hasData = st.validSession;
  $("worked").textContent = hasData ? fmtDur(st.worked) : "—";
  $("remaining").textContent = hasData ? fmtDur(st.remaining) : "—";
  $("target").textContent = fmtDur(st.target);
  $("suggest").textContent = st.suggestedClockOut != null ? fmtClock(st.suggestedClockOut) : (hasData && st.remaining <= 0 ? t("workedOut") : "—");

  const punches = $("punches");
  punches.textContent = "";
  if (!st.entries.length) {
    punches.textContent = hasData ? t("noPunches") : "—";
  } else {
    st.entries.forEach((e, i) => {
      const row = document.createElement("div");
      row.className = "entry";
      const time = document.createElement("span");
      time.textContent = e.time;
      row.append(time);
      if (st.open && i === st.entries.length - 1) {
        const ong = document.createElement("span");
        ong.className = "ongoing";
        ong.textContent = "• " + t("ongoing");
        row.append(ong);
      }
      punches.append(row);
    });
  }

  const li = $("lunchInfo");
  if (hasData && st.worked > 0 && st.entries.length >= 3) {
    let txt;
    if (st.lunchDetected != null) {
      txt = t("lunchDetected", { t: fmtDur(st.lunchDetected) });
      if (st.lunchAdjust > 0) txt += t("lunchAdjusted", { t: fmtDur(st.lunchAdjust) });
    } else {
      txt = t("lunchNotDetected");
    }
    li.textContent = txt;
  } else {
    li.textContent = "";
  }

  $("routeInfo").textContent = routeInfo ? t(routeInfo === "direct" ? "routeDirect" : "routeTab") : "";
  $("subtitle").textContent = st.today;

  const dbg = $("debugInfo");
  if (!st.validSession && st.debug) {
    const d = st.debug;
    const probeTxt = d.probe?.status != null ? `sonde ${d.probe.via}=${d.probe.status}` : `sonde ${d.probe?.via}=échec`;
    dbg.textContent = `débogage · cookie EMEA=${d.cookieEmea ? "oui" : "non"} · XSRF=${d.cookieXsrf ? "oui" : "non"} · ${probeTxt}`;
    dbg.classList.remove("hidden");
  } else {
    dbg.classList.add("hidden");
  }

  renderPunchButton();
}

function renderPunchButton() {
  const btn = $("punchBtn");
  if (!status) {
    btn.disabled = true;
    $("punchLabel").textContent = t("punchIn");
    $("punchSub").textContent = "…";
    return;
  }
  btn.disabled = false;
  const isOut = status.nextAction === "out";
  $("punchLabel").textContent = isOut ? t("punchOut") : t("punchIn");
  $("punchSub").textContent = isOut ? t("subOut") : t("subIn");
}

async function refresh() {
  $("subtitle").textContent = "…";
  const res = await send("status");
  if (res.ok) {
    renderStatus(res.status);
  } else {
    $("sessionDot").className = "dot red";
    setMsg(t(res.error === "sw_dead" ? "swDead" : "punchFailed"), "err");
  }
}

async function punch() {
  $("punchBtn").disabled = true;
  $("punchLabel").textContent = t("punching");
  $("punchSub").textContent = "";
  setMsg("", "");
  try {
    const res = await send("punch");
    const r = res?.result;
    if (res.ok && r?.ok) {
      routeInfo = r.route;
      $("routeInfo").textContent = t(r.route === "direct" ? "routeDirect" : "routeTab");
      const wasOut = status?.nextAction === "out";
      setMsg(wasOut ? t("punchOkOut", { t: r.ts?.slice(11, 16) }) : t("punchOkIn", { t: r.ts?.slice(11, 16) }), "ok");
    } else if (res.error === "sw_dead") {
      setMsg(t("swDead"), "err");
    } else {
      const map = {
        no_session: "noSession", session_expired: "sessionExpired",
        no_xsrf: "noXsrf", not_complete: "notComplete",
        punch_failed: "punchFailed", network: "punchFailed",
      };
      setMsg(t(map[r?.error] || "punchFailed"), "err");
    }
  } catch (e) {
    LOG("punch erreur:", e);
    setMsg(t("punchFailed"), "err");
  }
  await refresh();
}

async function diagnose() {
  setMsg("…", "");
  const res = await send("diagnose");
  if (!res.ok || !res.report) {
    setMsg(t("swDead"), "err");
    return;
  }
  const r = res.report;
  const lines = [
    `version: ${r.version}`,
    `origins: ${Array.isArray(r.origins) ? r.origins.join(", ") || "(aucun)" : r.origins}`,
    `permissions: ${Array.isArray(r.permissions) ? r.permissions.join(", ") : r.permissions}`,
    `cookies: EMEA=${r.cookies?.emea ? "oui" : "non"} XSRF=${r.cookies?.xsrf ? "oui" : "non"}`,
    `API /version: ${r.api?.error ? "ERR " + r.api.error : `status=${r.api.status} json=${r.api.isJson ? "oui" : "non"} ${r.api.body || ""}`}`,
    `onglets mon.adp.com: ${Array.isArray(r.tabs) ? (r.tabs.length ? r.tabs.map((x) => `#${x.id} ${x.url}`).join(" · ") : "aucun") : r.tabs}`,
  ];
  setMsg("Diagnostic:\n" + lines.join("\n"), "err");
  LOG("diagnostic:", lines);
}

async function loadSettings() {
  const s = await chrome.storage.sync.get(DEFAULTS);
  $("cfgHours").value = s.targetHours;
  $("cfgMinutes").value = s.targetMinutes;
  $("cfgLunch").value = s.lunchMinutes;
  $("cfgWinStart").value = s.lunchWindowStart;
  $("cfgWinEnd").value = s.lunchWindowEnd;
  $("cfgLang").value = s.lang;
  $("cfgNotify").checked = !!s.notifyEnabled;
  $("cfgLunchReminder").checked = !!s.lunchReminderEnabled;
  lang = s.lang;
  applyI18n();
}

async function saveSettings() {
  const s = {
    targetHours: Math.max(0, Math.min(23, parseInt($("cfgHours").value, 10) || 0)),
    targetMinutes: Math.max(0, Math.min(59, parseInt($("cfgMinutes").value, 10) || 0)),
    lunchMinutes: Math.max(0, Math.min(180, parseInt($("cfgLunch").value, 10) || 0)),
    lunchWindowStart: $("cfgWinStart").value || "11:30",
    lunchWindowEnd: $("cfgWinEnd").value || "14:15",
    lang: $("cfgLang").value,
    notifyEnabled: $("cfgNotify").checked,
    lunchReminderEnabled: $("cfgLunchReminder").checked,
  };
  await chrome.storage.sync.set(s);
  lang = s.lang;
  applyI18n();
  await refresh();
  setMsg("OK ✓", "ok");
}

$("punchBtn").addEventListener("click", punch);
$("saveBtn").addEventListener("click", saveSettings);
$("diagBtn").addEventListener("click", diagnose);

(async () => {
  try {
    LOG("popup démarrée");
    await loadSettings();
    const ping = await send("ping");
    if (ping.ok && ping.pong) {
      LOG("SW joignable, version", ping.version);
      $("subtitle").textContent = `v${ping.version} · SW OK`;
    } else {
      $("subtitle").textContent = "SW injoignable";
    }
    await refresh();
    // Rafraîchissement automatique tant que le popup est ouvert.
    setInterval(() => refresh(), 30000);
  } catch (e) {
    LOG("init échouée:", e);
    setMsg("Erreur d'initialisation:\n" + String(e), "err");
    $("sessionDot").className = "dot red";
  }
})();
