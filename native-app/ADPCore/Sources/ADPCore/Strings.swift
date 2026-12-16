// Strings.swift — the app's only source of user-facing text (FR default, EN secondary).
//
// The popover and the notifications share this table. Views never contain a
// literal user-facing string; they read `state.strings.<key>`.
// This file lives in ADPCore, so all app views share the same table.

import Foundation

public struct Strings: Equatable {

    public enum Lang: String, CaseIterable {
        case fr
        case en

        /// Endonym. Language names are never translated.
        public var label: String {
            switch self {
            case .fr: return "Français"
            case .en: return "English"
            }
        }
    }

    public let lang: Lang

    /// Resolves the stored language setting. "system" follows the first system
    /// preferred language: French when it starts with "fr", English otherwise.
    /// Any other unknown value falls back to French.
    public init(lang: String, preferredLanguages: [String] = Locale.preferredLanguages) {
        switch lang {
        case "fr":
            self.lang = .fr
        case "en":
            self.lang = .en
        case "system":
            let first = preferredLanguages.first?.lowercased() ?? ""
            self.lang = first.hasPrefix("fr") ? .fr : .en
        default:
            self.lang = .fr
        }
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

    // MARK: - ADP outage (5xx, timeout, unexpected 2xx body)

    /// "ADP indisponible (502)" — popover header. Shows "réseau" when the status is 0.
    public func outageTitle(_ code: Int) -> String {
        pick("ADP indisponible (\(outageCode(code)))", "ADP unavailable (\(outageCode(code)))")
    }

    /// "ADP indisponible (HTTP 502)" — menu-bar tooltip.
    public func outageTooltip(_ code: Int) -> String {
        code == 0
            ? pick("ADP indisponible (réseau)", "ADP unavailable (network)")
            : pick("ADP indisponible (HTTP \(code))", "ADP unavailable (HTTP \(code))")
    }

    /// Popover body: the ADP answer and the automatic retries.
    public func outageDetail(_ code: Int) -> String {
        pick(
            "ADP ne répond pas (\(outageLabel(code))). Les tentatives reprennent automatiquement.",
            "ADP is not responding (\(outageLabel(code))). Retrying automatically."
        )
    }

    /// Human reason for the codes ADP's edge returns during an outage.
    public func outageReason(_ code: Int) -> String {
        switch code {
        case 502: return pick("passerelle défaillante", "bad gateway")
        case 503: return pick("service indisponible", "service unavailable")
        case 504: return pick("délai de la passerelle dépassé", "gateway timeout")
        default: return ""
        }
    }

    /// Manual retry button of the outage popover.
    public var retry: String { pick("Réessayer", "Retry") }

    /// Notification title posted once when the outage starts.
    public var notifOutageTitle: String { pick("ADP indisponible", "ADP unavailable") }

    /// Notification body: code and automatic retries.
    public func notifOutageBody(_ code: Int) -> String {
        pick(
            "ADP ne répond plus (\(outageLabel(code))). Nouvelles tentatives automatiques.",
            "ADP stopped responding (\(outageLabel(code))). Retrying automatically."
        )
    }

    /// Parenthesised label: "502", "réseau" or "HTTP 502 — passerelle défaillante".
    private func outageCode(_ code: Int) -> String {
        code == 0 ? pick("réseau", "network") : "\(code)"
    }

    private func outageLabel(_ code: Int) -> String {
        guard code != 0 else { return pick("réseau", "network") }
        let reason = outageReason(code)
        return reason.isEmpty ? "HTTP \(code)" : "HTTP \(code) — \(reason)"
    }

    // MARK: - Day summary

    public var worked: String { pick("Travaillé", "Worked") }
    public var remaining: String { pick("Restant", "Remaining") }
    /// Ring caption once the target is reached.
    public var overtime: String { pick("Supplémentaire", "Overtime") }
    /// Ring caption within 10 min of the target.
    public var reached: String { pick("Atteint", "Reached") }
    public var target: String { pick("Cible", "Target") }
    public var punches: String { pick("Pointages du jour", "Today's punches") }
    public var noPunches: String { pick("Aucun pointage aujourd'hui.", "No punches today.") }

    /// "sur 7h24 de cible" — sub-line under the worked figure.
    public func workedOverTarget(_ target: String) -> String {
        pick("sur \(target) de cible", "of \(target) target")
    }

    /// Caption before the end-of-day time, the hero's headline.
    public var endOfDayLabel: String { pick("Fin de journée", "End of day") }
    /// Placeholder when there is no end-of-day time yet (no punch, no suggestion).
    public var endOfDayUnknown: String { "--:--" }

    /// Punch state under the punch button. Shows the elapsed time while a period
    /// is open. Shows "Pause" otherwise. This is the state, not the next action.
    public var clockedOut: String { pick("Pause", "Clocked out") }

    /// "Au travail depuis 5h40" — elapsed time since the open punch, already
    /// formatted by `DayCore.formatDuration`.
    public func clockedInFor(_ duration: String) -> String {
        pick("Au travail depuis \(duration)", "Clocked in for \(duration)")
    }

    // MARK: - Punch

    public var punchIn: String { pick("Pointer", "Punch") }
    public var subIn: String { pick("Entrée", "Clock-in") }
    public var subOut: String { pick("Sortie", "Clock-out") }
    public var punching: String { pick("Pointage en cours…", "Punching…") }

    /// Tooltip / accessibility label of the clock segment of the punch button.
    public var choosePunchTime: String { pick("Choisir l'heure du pointage", "Choose punch time") }

    public func punchOkIn(_ time: String) -> String {
        pick("Pointage OK — Entrée à \(time).", "Punch OK — Clock-in at \(time).")
    }

    public func punchOkOut(_ time: String) -> String {
        pick("Pointage OK — Sortie à \(time).", "Punch OK — Clock-out at \(time).")
    }

    public var notComplete: String { pick("Le pointage n'a pas abouti.", "The punch did not complete.") }
    public var punchConfirmedTimeout: String {
        pick("Pointage confirmé côté serveur.",
             "Punch confirmed server-side.")
    }
    /// No request was sent. The session is down.
    public var punchUnavailable: String {
        pick("Pointage impossible : ADP est injoignable. Réessayez plus tard.",
             "Punch unavailable: ADP is unreachable. Try again later.")
    }
    /// The POST may or may not have landed. Never claim a failure.
    public var punchUnconfirmed: String {
        pick("Pointage non confirmé. Vérifiez les pointages avant de réessayer.",
             "Punch not confirmed. Check the punches before retrying.")
    }

    // MARK: - Punch time editor

    public var invalidTime: String { pick("Heure invalide (HH:MM)", "Invalid time (HH:MM)") }
    public var timeBeforeLastWarning: String {
        pick("Horaire antérieur au dernier pointage.",
             "Time is earlier than the last punch.")
    }

    // MARK: - Footer / settings

    public var settings: String { pick("Réglages", "Settings") }
    /// Settings menu item and popover footer title.
    public var settingsMenuItem: String { settings }
    /// Back label of a popover subpage header.
    public var back: String { pick("Retour", "Back") }
    /// Popover footer link label. The external-link glyph shows that the link
    /// opens the ADP site in a browser.
    public var openAdp: String { pick("Ouvrir mon.adp.com", "Open mon.adp.com") }
    public var quit: String { pick("Quitter", "Quit") }
    public var lunchLabel: String { pick("Pause déjeuner min.", "Min. lunch break") }
    /// VoiceOver labels for the daily target steppers.
    public var hoursLabel: String { pick("Heures", "Hours") }
    public var minutesLabel: String { pick("Minutes", "Minutes") }
    /// Section headers of the grouped Settings page.
    public var workDaySection: String { pick("Journée de travail", "Work day") }
    public var remindersSection: String { pick("Rappels", "Reminders") }
    public var generalSection: String { pick("Général", "General") }
    public var adpAccountSection: String { pick("Compte ADP", "ADP account") }
    /// Section header of the About section in Settings.
    public var aboutSection: String { pick("À propos", "About") }
    /// Label for the automatically applied lunch break.
    public var virtualLunch: String { pick("Pause auto", "Auto break") }
    /// Tooltip label for the faded projection span of the timeline.
    public var projection: String { pick("Projection", "Projection") }
    /// VoiceOver label of the popover footer ellipsis menu.
    public var moreActions: String { pick("Plus d'actions", "More actions") }
    /// Balance row label in the popover ("débit/crédit" in ADP's own wording).
    public var debitCreditLabel: String { pick("Débit crédit", "Balance") }
    /// The pay period ends today.
    public var periodEndsToday: String { pick("Fin aujourd'hui", "Ends today") }
    /// The pay period ends tomorrow.
    public var periodEndsTomorrow: String { pick("Fin demain", "Ends tomorrow") }
    /// "Fin dans 3 j" — days left in the current pay period.
    public func periodEndsIn(_ days: Int) -> String {
        pick("Fin dans \(days) j", "Ends in \(days) d")
    }
    public var langLabel: String { pick("Langue", "Language") }
    /// Language picker option that follows the system preferred language.
    public var langSystemDefault: String { pick("Langue du système", "System default") }
    /// Settings toggle: local MCP control server. Enabling it is explicit consent.
    public var mcpAccessLabel: String { pick("Accès MCP", "MCP access") }
    /// Hint under the MCP toggle. The server does no work while disabled.
    public var mcpAccessHint: String {
        pick("Serveur local pour les assistants IA. Désactivé par défaut. Aucune activité quand il est désactivé.",
             "Local server for AI assistants. Off by default. No activity while disabled.")
    }
    public var notifyLabel: String { pick("Rappel de fin de journée", "End-of-day reminder") }

    // MARK: - Lunch return

    /// Lunch return row: the computed return time is still in the future.
    public func lunchReturnAt(_ time: String) -> String {
        pick("Retour possible à \(time)", "You can clock in at \(time)")
    }
    /// Lunch return row: the computed return time has passed.
    public func lunchReturnPast(_ time: String) -> String {
        pick("Retour possible depuis \(time)", "You can clock in since \(time)")
    }
    /// Trailing button of the lunch return row.
    public var remindMe: String { pick("Me rappeler", "Remind me") }
    /// Trailing label once the reminder is scheduled.
    public func reminderScheduled(_ time: String) -> String {
        pick("Rappel à \(time)", "Reminder at \(time)")
    }
    /// Tooltip of the small button that cancels the scheduled reminder.
    public var reminderCancel: String { pick("Annuler le rappel", "Cancel reminder") }
    /// Feedback when the user denied the notification permission.
    public var reminderDenied: String {
        pick("Notifications désactivées", "Notifications are off")
    }
    /// Settings toggle: schedule the lunch return reminder automatically.
    public var lunchReminderSetting: String { pick("Rappel de reprise", "Lunch return reminder") }
    /// One line under the lunch reminder toggle.
    public func lunchReminderSettingHint(_ minutes: Int) -> String {
        pick("Prévient \(minutes) min après la sortie déjeuner.",
             "Alerts \(minutes) min after the lunch clock-out.")
    }

    public var minutesShort: String { pick("min", "min") }
    public var launchAtLoginLabel: String { pick("Lancer au démarrage", "Launch at login") }
    /// Shown in place of the toggle help when the executable is not bundled:
    /// `SMAppService.mainApp` works only from a `.app`.
    public var launchAtLoginNote: String {
        pick("Disponible seulement dans l'application .app (./deploy.sh).",
             "Only available in the .app bundle (./deploy.sh).")
    }
    /// Registration failed, or macOS wants the user to approve the login item.
    public var launchAtLoginError: String {
        pick("Activation impossible. Autorisez ADP Master dans Réglages Système → Général → Ouverture à la connexion.",
             "Could not enable. Allow ADP Master in System Settings → General → Login Items.")
    }

    // MARK: - Settings: ADP account id

    /// Caption of the account-id row (`associateoid` from `/self`).
    public var associateOIDLabel: String { pick("Identifiant ADP", "ADP username") }
    /// Placeholder while the field is empty (i.e. before the first auto-fill).
    public var associateOIDPlaceholder: String {
        pick("Rempli automatiquement", "Filled automatically")
    }
    /// One line under the row: the value source, and that the value is editable.
    public var associateOIDHint: String {
        pick("Rempli après connexion ADP — modifiable.",
             "Filled after ADP sign-in — editable.")
    }

    // MARK: - Settings: saved credentials (zero-input auto sign-in)

    public var autoLogin: String { pick("Connexion automatique", "Sign in automatically") }
    /// Shown under the auto sign-in toggle while no Keychain item exists.
    public var autoLoginNeedsCredential: String {
        pick("Enregistrez un mot de passe pour activer", "Save a password to enable")
    }
    /// Toggle for auto sign-in without showing the browser window.
    public var autoLoginHeadless: String {
        pick("Connexion en arrière-plan", "Sign in in the background")
    }
    /// Subtitle under the background sign-in toggle.
    public var autoLoginHeadlessHint: String {
        pick("Aucune fenêtre de navigateur n'est affichée", "No browser window is shown")
    }
    public var forgetCredentials: String {
        pick("Oublier les identifiants…", "Forget Saved Credentials…")
    }
    /// Confirmation dialog shown before the stored credential is deleted.
    public var forgetConfirmTitle: String {
        pick("Oublier les identifiants enregistrés ?", "Forget saved credentials?")
    }
    public var forgetConfirmMessage: String {
        pick("Le mot de passe enregistré sera supprimé du trousseau.",
             "The saved password will be removed from the keychain.")
    }
    public var forgetConfirmAction: String { pick("Oublier", "Forget") }
    /// Ends the current ADP session. The stored credential is kept.
    public var logout: String { pick("Se déconnecter", "Log Out") }
    /// Opens the login window so a manual sign-in can offer to save the password.
    public var saveCredentialsNow: String {
        pick("Enregistrer le mot de passe maintenant", "Save password now")
    }

    /// Version line in Settings About, e.g. "Version 1.0 (3)".
    public func versionLabel(_ version: String) -> String {
        pick("Version \(version)", "Version \(version)")
    }

    // MARK: - Updates (Sparkle, in-app)

    /// Caption of the update row in Settings About.
    public var updatesTitle: String { pick("Mises à jour", "Updates") }
    /// The row's only action. The label also changes while the check runs, so the
    /// button never looks dead.
    public var updatesCheck: String { pick("Vérifier", "Check") }
    public var updatesChecking: String { pick("Recherche…", "Checking…") }
    public var updatesUpToDate: String { pick("À jour", "Up to date") }
    public var updatesAvailable: String { pick("Mise à jour disponible", "Update available") }
    public var updatesNeverChecked: String { pick("Jamais vérifié", "Never checked") }
    /// DEBUG build, or a bundle without an EdDSA public key.
    public var updatesUnavailable: String {
        pick("Mises à jour indisponibles dans cette version",
             "Updates unavailable in this build")
    }
    /// Running from a DMG or an external disk. Sparkle cannot replace the bundle
    /// there.
    public var updatesMoveToApplications: String {
        pick("Déplacez l'application dans Applications pour la mettre à jour.",
             "Move the app to /Applications first to update.")
    }
    public var updatesCheckFailed: String {
        pick("Vérification impossible", "Update check failed")
    }

    /// "Dernière vérification 14:05".
    public func updatesLastCheck(_ time: String) -> String {
        pick("Dernière vérification \(time)", "Last checked \(time)")
    }

    // MARK: - Notifications

    public var notifTargetTitle: String { pick("🎯 Objectif atteint", "🎯 Target reached") }

    /// "{t} travaillées — pointez pour sortir."
    public func notifTargetBody(_ target: String) -> String {
        pick("\(target) travaillées — pointez pour sortir.",
             "\(target) worked — punch out now.")
    }

    /// Lunch return reminder: the lunch break is over.
    public var notifLunchTitle: String { pick("Pause déjeuner terminée", "Lunch break over") }
    /// Lunch return reminder body. The notification never punches.
    public var notifLunchBody: String {
        pick("Vous pouvez pointer votre retour.", "You can clock back in now.")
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
    /// The sign-in page itself could not load (ADP outage, e.g. HTTP 502).
    public var loginOutage: String {
        pick("ADP est indisponible. Réessayez plus tard.",
             "ADP is unavailable. Try again later.")
    }

    // MARK: - Login: saved credentials (zero-input)

    /// Status line while the stored credentials are being injected.
    public var autoAttempt: String { pick("Connexion automatique…", "Signing in automatically…") }
    /// The injection did not land. The form is cleared and left to the user.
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
}
