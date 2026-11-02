// core.js — logique pure (partagée, réutilisable pour une future app native).
// Aucune dépendance Chrome ici.

export const DEFAULTS = {
  targetHours: 7,
  targetMinutes: 24, // 7h24 = 444 min
  lunchMinutes: 45,
  lunchWindowStart: "11:30",
  lunchWindowEnd: "14:15",
  lang: "fr",
  notifyEnabled: true,
  lunchReminderEnabled: true,
};

// Textes partagés SW + popup.
export const STR = {
  fr: {
    worked: "Travaillé", remaining: "Restant", target: "Cible", suggest: "Sortie conseillée",
    punches: "Pointages du jour", settings: "Réglages", targetLabel: "Cible quotidienne",
    lunchLabel: "Pause déjeuner min.", windowLabel: "Fenêtre déjeuner", langLabel: "Langue",
    save: "Enregistrer", openAdp: "Ouvrir mon.adp.com", diag: "Diagnostic",
    notifyLabel: "Notifications", lunchReminderLabel: "Rappel pause déjeuner",
    noSession: "Session ADP absente. Connectez-vous sur mon.adp.com dans Chrome, puis réessayez.",
    sessionExpired: "Session expirée. Reconnectez-vous sur mon.adp.com, puis réessayez.",
    noXsrf: "Jeton XSRF introuvable. Ouvrez une fois mon.adp.com puis réessayez.",
    notComplete: "Le pointage n'a pas abouti.", punchFailed: "Pointage impossible (réseau / API).",
    punchOkIn: "Pointage OK — Entrée à {t}.", punchOkOut: "Pointage OK — Sortie à {t}.",
    punching: "Pointage en cours…", punchIn: "Pointer", punchOut: "Pointer",
    subIn: "Entrée", subOut: "Sortie", noPunches: "Aucun pointage aujourd'hui.",
    ready: "Prêt", routeDirect: "route : directe", routeTab: "route : onglet",
    workedOut: "travail terminé",
    swDead: "Service worker injoignable — rechargez l'extension (chrome://extensions → ⟳).",
    lunchDetected: "Pause déjeuner détectée : {t}",
    lunchAdjusted: " (+{t} ajusté)",
    lunchNotDetected: "Pause déjeuner non détectée",
    ongoing: "en cours",
    notifTargetTitle: "🎯 Objectif atteint",
    notifTargetBody: "{t} travaillées — pointez pour sortir.",
    notifTargetPunch: "Pointer",
    notifTargetOpen: "Ouvrir ADP",
    notifLunchTitle: "🍽️ Pause déjeuner",
    notifLunchBody: "Toujours pointé(e) en entrée — pensez à pointer la pause.",
  },
  en: {
    worked: "Worked", remaining: "Remaining", target: "Target", suggest: "Suggested punch-out",
    punches: "Today's punches", settings: "Settings", targetLabel: "Daily target",
    lunchLabel: "Min. lunch break", windowLabel: "Lunch window", langLabel: "Language",
    save: "Save", openAdp: "Open mon.adp.com", diag: "Diagnose",
    notifyLabel: "Notifications", lunchReminderLabel: "Lunch reminder",
    noSession: "No ADP session. Log in to mon.adp.com in Chrome, then retry.",
    sessionExpired: "Session expired. Log in to mon.adp.com again, then retry.",
    noXsrf: "XSRF token missing. Open mon.adp.com once, then retry.",
    notComplete: "The punch did not complete.", punchFailed: "Punch failed (network / API).",
    punchOkIn: "Punch OK — Clock-in at {t}.", punchOkOut: "Punch OK — Clock-out at {t}.",
    punching: "Punching…", punchIn: "Punch", punchOut: "Punch",
    subIn: "Clock-in", subOut: "Clock-out", noPunches: "No punches today.",
    ready: "Ready", routeDirect: "route: direct", routeTab: "route: tab",
    workedOut: "work done",
    swDead: "Service worker unreachable — reload the extension (chrome://extensions → ⟳).",
    lunchDetected: "Lunch break detected: {t}",
    lunchAdjusted: " (+{t} adjusted)",
    lunchNotDetected: "No lunch break detected",
    ongoing: "ongoing",
    notifTargetTitle: "🎯 Target reached",
    notifTargetBody: "{t} worked — punch out now.",
    notifTargetPunch: "Punch",
    notifTargetOpen: "Open ADP",
    notifLunchTitle: "🍽️ Lunch break",
    notifLunchBody: "Still clocked in — don't forget to punch your lunch break.",
  },
};

const pad = (n) => String(n).padStart(2, "0");

/** "2026-11-02T09:01:00+01:00" -> minutes depuis minuit (heure locale). */
export function toMinutes(iso) {
  const d = new Date(iso);
  return d.getHours() * 60 + d.getMinutes();
}

export function localDateKey(isoOrDate) {
  const d = isoOrDate instanceof Date ? isoOrDate : new Date(isoOrDate);
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
}

/** ISO-8601 local avec offset, tronqué à la minute (le serveur tronque de toute façon). */
export function localISO(d = new Date()) {
  const off = -d.getTimezoneOffset();
  const sign = off >= 0 ? "+" : "-";
  const abs = Math.abs(off);
  return (
    `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}` +
    `T${pad(d.getHours())}:${pad(d.getMinutes())}:00` +
    `${sign}${pad(Math.floor(abs / 60))}:${pad(abs % 60)}`
  );
}

export function parseHHMM(s) {
  const [h, m] = s.split(":").map(Number);
  return h * 60 + m;
}

export function formatDuration(minutes) {
  const m = Math.max(0, Math.round(minutes));
  return `${Math.floor(m / 60)}h ${pad(m % 60)}m`;
}

export function formatTime(minutes) {
  const m = ((minutes % 1440) + 1440) % 1440;
  return `${pad(Math.floor(m / 60))}:${pad(m % 60)}`;
}

/**
 * Calcule la journée courante à partir des entrées de pointage ADP.
 * @param entries [{entryDateTime: "2026-11-02T09:01:00+01:00"}] (chronologique)
 * @param now Date
 * @param targetMinutes cible quotidienne
 * @param lunchMinutes pause déjeuner minimale
 * @param lunchStart/lunchEnd fenêtre de détection "HH:MM"
 *
 * Règles (reprises de l'ancienne extension, avec corrections) :
 * - paires (entrée, sortie) dans l'ordre chronologique ;
 * - pause déjeuner = plus long inter-période touchant la fenêtre ;
 * - ajustement déjeuner appliqué seulement si >= 3 pointages du jour
 *   (évite le total négatif du matin / des demi-journées) ;
 * - période ouverte si nombre impair de pointages (last -> now).
 */
export function computeDay(entries, now, targetMinutes, lunchMinutes, lunchStart, lunchEnd) {
  const today = localDateKey(now);
  const todays = entries
    .filter((e) => localDateKey(e.entryDateTime) === today)
    .sort((a, b) => (a.entryDateTime < b.entryDateTime ? -1 : 1));

  const times = todays.map((e) => toMinutes(e.entryDateTime));
  const nowMinutes = now.getHours() * 60 + now.getMinutes();

  let worked = 0;
  const pairs = [];
  for (let i = 0; i + 1 < times.length; i += 2) {
    let d = times[i + 1] - times[i];
    if (d < 0) d += 1440;
    worked += d;
    pairs.push([times[i], times[i + 1]]);
  }

  let open = false;
  let openStart = null;
  if (times.length % 2 === 1) {
    open = true;
    openStart = times[times.length - 1];
    let d = nowMinutes - openStart;
    if (d < 0) d += 1440;
    worked += d;
  }

  const ls = parseHHMM(lunchStart);
  const le = parseHHMM(lunchEnd);
  const inWindow = (t) => t >= ls && t <= le;

  let lunchDetected = null;
  let lunchAdjust = 0;
  if (times.length >= 3) {
    // Intervalles entre un "sorti" (indice impair) et l'"entré" suivant.
    // Couvre aussi le cas journee ouverte : [in, out, in] (3 pointages).
    const gaps = [];
    for (let i = 1; i < times.length - 1; i += 2) {
      const gapStart = times[i];
      const gapEnd = times[i + 1];
      let dur = gapEnd - gapStart;
      if (dur < 0) dur += 1440;
      if (inWindow(gapStart) || inWindow(gapEnd)) gaps.push(dur);
    }
    if (gaps.length > 0) {
      lunchDetected = Math.max(...gaps);
      if (lunchDetected < lunchMinutes) lunchAdjust = lunchMinutes - lunchDetected;
    }
  }

  // Journée commencée avant la fenêtre déjeuner ?
  const startedBeforeLunch = times.length > 0 && times[0] < ls;

  if (lunchDetected === null && startedBeforeLunch) {
    if (!open) {
      // Journée terminée qui couvre la fin de fenêtre déjeuner sans pause pointée
      // (ex. 09:00 → 17:00 sans pointage de pause) : on déduit la pause minimale.
      if (times.length >= 2 && times[times.length - 1] >= le) lunchAdjust += lunchMinutes;
    } else if (nowMinutes >= le) {
      // Après 14:15, toujours pointé en "entrée" sans pause : déduire.
      lunchAdjust += lunchMinutes;
    }
  }
  worked = Math.max(0, worked - lunchAdjust);

  const remaining = Math.max(0, targetMinutes - worked);
  const nextAction = times.length % 2 === 0 ? "in" : "out";
  // Si encore pointé le matin, la suggestion anticipe la pause déjeuner à venir.
  const anticipatedLunch =
    open && lunchDetected === null && startedBeforeLunch && nowMinutes < le ? lunchMinutes : 0;
  const suggestedClockOut =
    open && remaining > 0 ? nowMinutes + remaining + anticipatedLunch : null;

  return {
    today,
    entries: todays.map((e) => ({ time: formatTime(toMinutes(e.entryDateTime)), iso: e.entryDateTime })),
    count: times.length,
    worked,
    remaining,
    target: targetMinutes,
    lunchDetected,
    lunchAdjust,
    open,
    openStart,
    nextAction,
    suggestedClockOut,
    startedBeforeLunch,
  };
}
