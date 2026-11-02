// Strings.swift — the app's only source of user-facing text (FR default, EN secondary).
//
// Wording is reused from poc-extension/core.js `STR` wherever the key exists, so
// the extension and the native app speak the same language. Views must never
// contain a literal user-facing string: they read `state.strings.<key>`.

import Foundation

struct Strings: Equatable {

    enum Lang: String, CaseIterable {
        case fr
        case en

        /// Endonym: language names are never translated.
        var label: String {
            switch self {
            case .fr: return "Français"
            case .en: return "English"
            }
        }
    }

    let lang: Lang

    init(lang: String) {
        self.lang = Lang(rawValue: lang) ?? .fr
    }

    init(lang: Lang) {
        self.lang = lang
    }

    private func pick(_ fr: String, _ en: String) -> String {
        lang == .fr ? fr : en
    }

    // MARK: - General

    var appName: String { "ADP Master" }

    // MARK: - Status

    var ready: String { pick("Prêt", "Ready") }
    var sessionExpired: String { pick("Session expirée", "Session expired") }
    var noSession: String { pick("Session ADP absente. Connectez-vous pour commencer.",
                                "No ADP session. Log in to get started.") }
    var noXsrf: String { pick("Jeton XSRF introuvable. Reconnectez-vous.",
                              "XSRF token missing. Log in again.") }
    var connect: String { pick("Se connecter", "Log in") }
    var refresh: String { pick("Actualiser", "Refresh") }
    var cancel: String { pick("Annuler", "Cancel") }

    /// "Synchro 14:05" — compact last-sync time for the popover header.
    func lastSync(_ time: String) -> String {
        pick("Synchro \(time)", "Sync \(time)")
    }

    /// Tooltip for the last-sync time above.
    var lastSyncHelp: String { pick("Dernière synchronisation ADP", "Last ADP sync") }

    // MARK: - Day summary

    var worked: String { pick("Travaillé", "Worked") }
    var remaining: String { pick("Restant", "Remaining") }
    var target: String { pick("Cible", "Target") }
    var suggest: String { pick("Sortie conseillée", "Suggested punch-out") }
    var workedOut: String { pick("travail terminé", "work done") }
    /// Header label once the day's target is reached (over-time is shown instead
    /// of a remaining time).
    var overtimeLabel: String { pick("Heures sup.", "Over time") }
    var punches: String { pick("Pointages du jour", "Today's punches") }
    var noPunches: String { pick("Aucun pointage aujourd'hui.", "No punches today.") }

    /// "Cible 7h24" — legend shown under the ring gauge / widget ring.
    func targetLegend(_ t: String) -> String {
        pick("Cible \(t)", "Target \(t)")
    }

    /// "Travaillé 4h 12m / cible 7h 24m"
    func workedTarget(worked: String, target: String) -> String {
        pick("Travaillé \(worked) / cible \(target)", "Worked \(worked) / target \(target)")
    }

    /// "sur 7h 24m de cible" — sub-line under the worked figure.
    func workedOverTarget(_ target: String) -> String {
        pick("sur \(target) de cible", "of \(target) target")
    }

    /// "Fin de journée : 18:08" — suggested clock-out, or the last punch.
    func endOfDay(_ time: String) -> String {
        pick("Fin de journée : \(time)", "End of day: \(time)")
    }

    /// "Sortie conseillée 17:09"
    func suggestLine(_ time: String) -> String {
        pick("Sortie conseillée \(time)", "Suggested punch-out \(time)")
    }

    /// Right end of the timeline: "18:59 · maintenant".
    var nowMarker: String { pick("maintenant", "now") }

    /// Current punch state under the punch button: "Travail" while a period is
    /// open (clocked in), "Pause" otherwise — the state, not the next action.
    var clockedIn: String { pick("Travail", "Clocked in") }
    var clockedOut: String { pick("Pause", "Clocked out") }

    // MARK: - Punch

    var punchIn: String { pick("Pointer", "Punch") }
    var punchOut: String { pick("Pointer", "Punch") }
    var subIn: String { pick("Entrée", "Clock-in") }
    var subOut: String { pick("Sortie", "Clock-out") }
    var punching: String { pick("Pointage en cours…", "Punching…") }

    func punchOkIn(_ time: String) -> String {
        pick("Pointage OK — Entrée à \(time).", "Punch OK — Clock-in at \(time).")
    }

    func punchOkOut(_ time: String) -> String {
        pick("Pointage OK — Sortie à \(time).", "Punch OK — Clock-out at \(time).")
    }

    var notComplete: String { pick("Le pointage n'a pas abouti.", "The punch did not complete.") }
    var punchFailed: String { pick("Pointage impossible (réseau / API).",
                                   "Punch failed (network / API).") }
    var punchConfirmedTimeout: String {
        pick("Pointage confirmé côté serveur malgré le timeout.",
             "Punch confirmed server-side despite the timeout.")
    }
    var punchFailedTimeout: String {
        pick("Pointage impossible : réponse perdue et aucun pointage enregistré.",
             "Punch failed: response lost and no punch recorded.")
    }

    /// "09:01 — Entrée" / "12:00 — Sortie" (position-based, like core.js).
    func punchRow(time: String, isClockIn: Bool) -> String {
        "\(time) — \(isClockIn ? subIn : subOut)"
    }

    // MARK: - Punch confirmation window

    var confirmPunchTitle: String { pick("Confirmer le pointage", "Confirm punch") }

    /// "Pointage : Entrée" / "Punch: Clock-in" — `direction` is "in" or "out".
    func confirmPunchDirection(_ direction: String) -> String {
        let label = direction == "in" ? subIn : subOut
        return pick("Pointage : \(label)", "Punch: \(label)")
    }

    var punchTimeLabel: String { pick("Heure du pointage", "Punch time") }
    var invalidTime: String { pick("Heure invalide (HH:MM)", "Invalid time (HH:MM)") }
    var timeBeforeLastWarning: String {
        pick("Horaire antérieur au dernier pointage.",
             "Time is earlier than the last punch.")
    }

    // MARK: - Footer / settings

    var settings: String { pick("Réglages", "Settings") }
    var settingsEllipsis: String { pick("Réglages…", "Settings…") }
    var openAdp: String { pick("Ouvrir mon.adp.com", "Open mon.adp.com") }
    var quit: String { pick("Quitter", "Quit") }
    var targetLabel: String { pick("Cible quotidienne", "Daily target") }
    var lunchLabel: String { pick("Pause déjeuner min.", "Min. lunch break") }
    /// Label for the automatically applied lunch break.
    var virtualLunch: String { pick("Pause auto", "Auto break") }
    /// Balance row label in the popover ("débit/crédit" in ADP's own wording).
    var debitCreditLabel: String { pick("Débit crédit", "Debit credit") }
    var windowLabel: String { pick("Fenêtre déjeuner", "Lunch window") }
    var langLabel: String { pick("Langue", "Language") }
    var notifyLabel: String { pick("Notifications", "Notifications") }
    var lunchReminderLabel: String { pick("Rappel pause déjeuner", "Lunch reminder") }
    var invalidWindow: String { pick("Fenêtre déjeuner invalide", "Invalid lunch window") }
    var minutesShort: String { pick("min", "min") }
    var launchAtLoginLabel: String { pick("Lancer au démarrage", "Launch at login") }
    /// Shown instead of the toggle's help when the executable is not bundled:
    /// `SMAppService.mainApp` only works from a `.app`.
    var launchAtLoginNote: String {
        pick("Disponible seulement dans l'application .app (./make-app.sh).",
             "Only available in the .app bundle (./make-app.sh).")
    }
    /// Registration failed, or macOS wants the user to approve the login item.
    var launchAtLoginError: String {
        pick("Activation impossible. Autorisez ADP Master dans Réglages Système → Général → Ouverture à la connexion.",
             "Could not enable. Allow ADP Master in System Settings → General → Login Items.")
    }

    // MARK: - Notifications (wording reused from core.js STR)

    var notifTargetTitle: String { pick("🎯 Objectif atteint", "🎯 Target reached") }

    /// "{t} travaillées — pointez pour sortir."
    func notifTargetBody(_ target: String) -> String {
        pick("\(target) travaillées — pointez pour sortir.",
             "\(target) worked — punch out now.")
    }

    var notifTargetPunch: String { pick("Pointer", "Punch") }
    var notifTargetOpen: String { pick("Ouvrir ADP", "Open ADP") }
    var notifLunchTitle: String { pick("🍽️ Pause déjeuner", "🍽️ Lunch break") }
    var notifLunchBody: String {
        pick("Toujours pointé(e) en entrée — pensez à pointer la pause.",
             "Still clocked in — don't forget to punch your lunch break.")
    }

    // MARK: - Login window

    var loginWindowTitle: String { pick("ADP Master — Connexion", "ADP Master — Sign in") }
    var loginPrompt: String {
        pick("Connectez-vous à ADP ci-dessous. La fenêtre se fermera d'elle-même une fois la session ouverte.",
             "Sign in to ADP below. This window closes by itself once the session is established.")
    }
    var loginNoSession: String {
        pick("Connexion détectée, mais aucune session ADP n'a été trouvée. Réessayez.",
             "Sign-in detected, but no ADP session was found. Please try again.")
    }

    // MARK: - Debug mode (DEBUG builds only, see DebugSidebarView)

    #if DEBUG_MODE
    var debugModeTitle: String { pick("Mode debug", "Debug mode") }
    /// Reminder under the title: debug mode is fully offline.
    var debugOfflineNote: String {
        pick("Aucun appel réseau : session et pointages simulés.",
             "No network calls: simulated session and punches.")
    }
    var debugClockSection: String { pick("Horloge simulée", "Simulated clock") }
    var debugRealTime: String { pick("Heure réelle", "Real time") }
    var debugSimulatedActive: String { pick("Heure simulée", "Simulated time") }
    var debugSetTime: String { pick("Appliquer", "Apply") }
    var debugResetTime: String { pick("Revenir à l'heure réelle", "Back to real time") }
    var debugMinus30: String { pick("−30 min", "−30 min") }
    var debugMinus1: String { pick("−1 min", "−1 min") }
    var debugPlus1: String { pick("+1 min", "+1 min") }
    var debugPlus30: String { pick("+30 min", "+30 min") }
    var debugPunchesSection: String { pick("Pointages simulés", "Simulated punches") }
    var debugNoPunches: String { pick("Aucun pointage simulé.", "No simulated punches.") }
    var debugAddPunch: String { pick("Ajouter un pointage", "Add a punch") }
    var debugAdd: String { pick("Ajouter", "Add") }
    var debugSave: String { pick("Enregistrer", "Save") }
    var debugEdit: String { pick("Modifier", "Edit") }
    var debugDelete: String { pick("Supprimer", "Delete") }
    var debugLoadSample: String { pick("Charger une journée type", "Load a sample day") }
    var debugClearAll: String { pick("Tout effacer", "Clear all") }
    /// Explains that in/out is positional, so it changes when a time is edited.
    var debugParityNote: String {
        pick("Entrée/Sortie est déduite de la position après tri par heure.",
             "Clock-in/out is derived from the position after sorting by time.")
    }
    /// Explains the frozen-clock semantics.
    var debugFrozenNote: String {
        pick("Le temps est figé tant que l'heure simulée est active.",
             "Time is frozen while simulated time is active.")
    }
    #endif
}
