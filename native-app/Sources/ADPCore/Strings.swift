// Strings.swift — the app's only source of user-facing text (FR default, EN secondary).
//
// Wording is reused from poc-extension/core.js `STR` wherever the key exists, so
// the extension and the native app speak the same language. Views must never
// contain a literal user-facing string: they read `state.strings.<key>`.
// Lives in ADPCore so the widget extension shares the same table.

import Foundation

public struct Strings: Equatable {

    public enum Lang: String, CaseIterable {
        case fr
        case en

        /// Endonym: language names are never translated.
        public var label: String {
            switch self {
            case .fr: return "Français"
            case .en: return "English"
            }
        }
    }

    public let lang: Lang

    public init(lang: String) {
        self.lang = Lang(rawValue: lang) ?? .fr
    }

    private func pick(_ fr: String, _ en: String) -> String {
        lang == .fr ? fr : en
    }

    // MARK: - General

    public var appName: String { "ADP Master" }

    // MARK: - Status

    public var ready: String { pick("Prêt", "Ready") }
    public var sessionExpired: String { pick("Session expirée", "Session expired") }
    public var noSession: String { pick("Session ADP absente. Connectez-vous pour commencer.",
                                "No ADP session. Log in to get started.") }
    public var noXsrf: String { pick("Jeton XSRF introuvable. Reconnectez-vous.",
                              "XSRF token missing. Log in again.") }
    public var connect: String { pick("Se connecter", "Log in") }
    public var refresh: String { pick("Actualiser", "Refresh") }
    public var cancel: String { pick("Annuler", "Cancel") }

    /// "Synchro 14:05" — compact last-sync time for the popover header.
    public func lastSync(_ time: String) -> String {
        pick("Synchro \(time)", "Sync \(time)")
    }

    /// Tooltip for the last-sync time above.
    public var lastSyncHelp: String { pick("Dernière synchronisation ADP", "Last ADP sync") }

    // MARK: - Day summary

    public var worked: String { pick("Travaillé", "Worked") }
    public var remaining: String { pick("Restant", "Remaining") }
    public var target: String { pick("Cible", "Target") }
    public var punches: String { pick("Pointages du jour", "Today's punches") }
    public var noPunches: String { pick("Aucun pointage aujourd'hui.", "No punches today.") }

    /// "sur 7h 24m de cible" — sub-line under the worked figure.
    public func workedOverTarget(_ target: String) -> String {
        pick("sur \(target) de cible", "of \(target) target")
    }

    /// "Fin de journée : 18:08" — suggested clock-out, or the last punch.
    public func endOfDay(_ time: String) -> String {
        pick("Fin de journée : \(time)", "End of day: \(time)")
    }

    /// Right end of the timeline: "18:59 · maintenant".
    public var nowMarker: String { pick("maintenant", "now") }

    /// Current punch state under the punch button: "Travail" while a period is
    /// open (clocked in), "Pause" otherwise — the state, not the next action.
    public var clockedIn: String { pick("Travail", "Clocked in") }
    public var clockedOut: String { pick("Pause", "Clocked out") }

    // MARK: - Punch

    public var punchIn: String { pick("Pointer", "Punch") }
    public var subIn: String { pick("Entrée", "Clock-in") }
    public var subOut: String { pick("Sortie", "Clock-out") }
    public var punching: String { pick("Pointage en cours…", "Punching…") }

    public func punchOkIn(_ time: String) -> String {
        pick("Pointage OK — Entrée à \(time).", "Punch OK — Clock-in at \(time).")
    }

    public func punchOkOut(_ time: String) -> String {
        pick("Pointage OK — Sortie à \(time).", "Punch OK — Clock-out at \(time).")
    }

    public var notComplete: String { pick("Le pointage n'a pas abouti.", "The punch did not complete.") }
    public var punchConfirmedTimeout: String {
        pick("Pointage confirmé côté serveur malgré le timeout.",
             "Punch confirmed server-side despite the timeout.")
    }
    public var punchFailedTimeout: String {
        pick("Pointage impossible : réponse perdue et aucun pointage enregistré.",
             "Punch failed: response lost and no punch recorded.")
    }

    // MARK: - Punch time editor

    public var invalidTime: String { pick("Heure invalide (HH:MM)", "Invalid time (HH:MM)") }
    public var timeBeforeLastWarning: String {
        pick("Horaire antérieur au dernier pointage.",
             "Time is earlier than the last punch.")
    }

    // MARK: - Footer / settings

    public var settings: String { pick("Réglages", "Settings") }
    public var openAdp: String { pick("Ouvrir mon.adp.com", "Open mon.adp.com") }
    public var quit: String { pick("Quitter", "Quit") }
    public var targetLabel: String { pick("Cible quotidienne", "Daily target") }
    public var lunchLabel: String { pick("Pause déjeuner min.", "Min. lunch break") }
    /// Label for the automatically applied lunch break.
    public var virtualLunch: String { pick("Pause auto", "Auto break") }
    /// Balance row label in the popover ("débit/crédit" in ADP's own wording).
    public var debitCreditLabel: String { pick("Débit crédit", "Debit credit") }
    public var windowLabel: String { pick("Fenêtre déjeuner", "Lunch window") }
    public var langLabel: String { pick("Langue", "Language") }
    public var notifyLabel: String { pick("Notifications", "Notifications") }
    public var lunchReminderLabel: String { pick("Rappel pause déjeuner", "Lunch reminder") }
    public var invalidWindow: String { pick("Fenêtre déjeuner invalide", "Invalid lunch window") }
    public var minutesShort: String { pick("min", "min") }
    public var launchAtLoginLabel: String { pick("Lancer au démarrage", "Launch at login") }
    /// Shown instead of the toggle's help when the executable is not bundled:
    /// `SMAppService.mainApp` only works from a `.app`.
    public var launchAtLoginNote: String {
        pick("Disponible seulement dans l'application .app (./deploy.sh).",
             "Only available in the .app bundle (./deploy.sh).")
    }
    /// Registration failed, or macOS wants the user to approve the login item.
    public var launchAtLoginError: String {
        pick("Activation impossible. Autorisez ADP Master dans Réglages Système → Général → Ouverture à la connexion.",
             "Could not enable. Allow ADP Master in System Settings → General → Login Items.")
    }

    // MARK: - Settings: saved credentials (zero-input auto sign-in)

    public var autoLogin: String { pick("Connexion automatique", "Auto sign-in") }
    /// Shown under the auto sign-in toggle while no Keychain item exists.
    public var autoLoginNeedsCredential: String {
        pick("Enregistrez un mot de passe pour activer", "Save a password to enable")
    }
    /// Help text for the "headless" mode of the auto sign-in toggle.
    public var autoLoginHeadless: String { pick("Sans fenêtre (headless)", "Headless (no window)") }
    public var forgetCredentials: String {
        pick("Oublier les identifiants", "Forget saved credentials")
    }
    /// Ends the current ADP session; the stored credential is kept.
    public var logout: String { pick("Se déconnecter", "Log out") }
    /// Opens the login window so a manual sign-in can offer to save the password.
    public var saveCredentialsNow: String {
        pick("Enregistrer le mot de passe maintenant", "Save password now")
    }

    // MARK: - Notifications (wording reused from core.js STR)

    public var notifTargetTitle: String { pick("🎯 Objectif atteint", "🎯 Target reached") }

    /// "{t} travaillées — pointez pour sortir."
    public func notifTargetBody(_ target: String) -> String {
        pick("\(target) travaillées — pointez pour sortir.",
             "\(target) worked — punch out now.")
    }

    public var notifLunchTitle: String { pick("🍽️ Pause déjeuner", "🍽️ Lunch break") }
    public var notifLunchBody: String {
        pick("Toujours pointé(e) en entrée — pensez à pointer la pause.",
             "Still clocked in — don't forget to punch your lunch break.")
    }

    // MARK: - Login window

    public var loginWindowTitle: String { pick("ADP Master — Connexion", "ADP Master — Sign in") }
    public var loginPrompt: String {
        pick("Connectez-vous à ADP ci-dessous. La fenêtre se fermera d'elle-même une fois la session ouverte.",
             "Sign in to ADP below. This window closes by itself once the session is established.")
    }
    public var loginNoSession: String {
        pick("Connexion détectée, mais aucune session ADP n'a été trouvée. Réessayez.",
             "Sign-in detected, but no ADP session was found. Please try again.")
    }

    // MARK: - Login: saved credentials (zero-input)

    /// Status line while the stored credentials are being injected.
    public var autoAttempt: String { pick("Connexion automatique…", "Signing in automatically…") }
    /// The injection did not land: the form is cleared and left to the user.
    public var autoFailed: String {
        pick("Connexion automatique impossible — saisie manuelle",
             "Auto sign-in failed — sign in manually")
    }
    /// Offer shown after a MANUAL login succeeded, when nothing is stored yet.
    public var saveOfferTitle: String { pick("Enregistrer le mot de passe ?", "Save this password?") }
    public var saveOfferBody: String {
        pick("Connexion en un clic, sans mot de passe.", "One-click sign-in, no password.")
    }
    public var saveYes: String { pick("Enregistrer", "Save") }
    public var saveNo: String { pick("Non merci", "No thanks") }

    // MARK: - Widget

    /// Header label once the target is reached (over-time replaces the remaining).
    public var overtimeLabel: String { pick("Heures sup.", "Over time") }
    public var lastPunch: String { pick("Dernier pointage", "Last punch") }
    public var loggedOut: String { pick("Non connecté", "Not signed in") }
    public var loggedOutPrompt: String {
        pick("Ouvrez ADP Master pour vous connecter.", "Open ADP Master to sign in.")
    }
    public var noPunchYet: String { pick("Aucun pointage", "No punch yet") }

    public func workedTarget(worked: String, target: String) -> String {
        pick("Travaillé \(worked) / cible \(target)", "Worked \(worked) / target \(target)")
    }

    /// Caption under the widget ring, e.g. "Cible 7h 24m" / "Target 7h 24m".
    public func targetLegend(_ t: String) -> String {
        pick("Cible \(t)", "Target \(t)")
    }

    // MARK: - Debug mode (DEBUG builds only, see DebugSidebarView)

    #if DEBUG_MODE
    public var debugModeTitle: String { pick("Mode debug", "Debug mode") }
    /// Reminder under the title: debug mode is fully offline.
    public var debugOfflineNote: String {
        pick("Aucun appel réseau : session et pointages simulés.",
             "No network calls: simulated session and punches.")
    }
    public var debugClockSection: String { pick("Horloge simulée", "Simulated clock") }
    public var debugRealTime: String { pick("Heure réelle", "Real time") }
    public var debugSimulatedActive: String { pick("Heure simulée", "Simulated time") }
    public var debugSetTime: String { pick("Appliquer", "Apply") }
    public var debugResetTime: String { pick("Revenir à l'heure réelle", "Back to real time") }
    public var debugMinus30: String { pick("−30 min", "−30 min") }
    public var debugMinus1: String { pick("−1 min", "−1 min") }
    public var debugPlus1: String { pick("+1 min", "+1 min") }
    public var debugPlus30: String { pick("+30 min", "+30 min") }
    public var debugPunchesSection: String { pick("Pointages simulés", "Simulated punches") }
    public var debugNoPunches: String { pick("Aucun pointage simulé.", "No simulated punches.") }
    public var debugAddPunch: String { pick("Ajouter un pointage", "Add a punch") }
    public var debugAdd: String { pick("Ajouter", "Add") }
    public var debugSave: String { pick("Enregistrer", "Save") }
    public var debugEdit: String { pick("Modifier", "Edit") }
    public var debugDelete: String { pick("Supprimer", "Delete") }
    public var debugLoadSample: String { pick("Charger une journée type", "Load a sample day") }
    public var debugClearAll: String { pick("Tout effacer", "Clear all") }
    /// Explains that in/out is positional, so it changes when a time is edited.
    public var debugParityNote: String {
        pick("Entrée/Sortie est déduite de la position après tri par heure.",
             "Clock-in/out is derived from the position after sorting by time.")
    }
    /// Explains the frozen-clock semantics.
    public var debugFrozenNote: String {
        pick("Le temps est figé tant que l'heure simulée est active.",
             "Time is frozen while simulated time is active.")
    }
    #endif
}
