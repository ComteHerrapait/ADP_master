// SettingsView.swift — the settings window content and its window controller.
//
// Settings live in a separate window, not in the popover. The window hosts
// `SettingsView` in an `NSHostingController` and fits the SwiftUI content size.
// The card is always dark on the fixed `Palette`, like the popover.
//
// All text comes from `state.strings` (FR default, EN toggle in this window).
// Bindings go through `$state.settings`. Its `didSet` persists and recomputes
// the day, so changes stay live.

import ADPCore
import AppKit
import ServiceManagement
import SwiftUI

struct SettingsView: View {

    @EnvironmentObject private var state: AppState

    /// Text buffer for the account-id row. The user edits it freely. It commits
    /// on submit or when the field loses focus, never on every keystroke, because
    /// each commit refreshes the status.
    @State private var associateOIDText = ""
    @FocusState private var associateOIDFocused: Bool

    /// Mirror of `SMAppService.mainApp.status`. The system is the source of
    /// truth; nothing is persisted. `syncLaunchAtLogin()` refreshes it.
    @State private var launchAtLogin = false
    /// Set when `SMAppService.mainApp.register()` throws or needs approval.
    @State private var launchAtLoginError: String?

    /// Sparkle-backed updater. It is inert in a DEBUG build (no feed, no key), so
    /// previews and dev runs never hit the network. This is `@ObservedObject`,
    /// not `@StateObject`: the app delegate owns the single instance and the view
    /// only observes it.
    @ObservedObject private var updates = UpdateController.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            targetRow
            lunchMinutesRow
            langRow

            toggleRow(state.strings.notifyLabel,
                      isOn: $state.settings.notifyEnabled)

            VStack(alignment: .leading, spacing: 4) {
                toggleRow(state.strings.lunchReminderSetting,
                          isOn: $state.settings.lunchReminderEnabled)

                Text(state.strings.lunchReminderSettingHint(state.settings.lunchMinutes))
                    .font(.caption2)
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            launchAtLoginRow
            associateOIDRow
            credentialRows
            sessionActionsRow
            updateRow
            versionRow
        }
        .padding(20)
        .frame(width: 420, alignment: .leading)
        .background(Palette.background)
        .preferredColorScheme(.dark)
        .onAppear {
            syncLaunchAtLogin()
        }
    }

    /// System Settings-style row. The caption sits on the leading edge. The switch
    /// sits on the trailing edge of the same full-width row. Disabling dims the
    /// whole row, because a bright label next to a greyed switch reads as a broken
    /// control.
    private func toggleRow(
        _ label: String,
        isOn: Binding<Bool>,
        disabled: Bool = false
    ) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.caption)
                .foregroundStyle(Palette.textSecondary)
            Spacer(minLength: 12)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(Palette.buttonBlue)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(disabled)
        .opacity(disabled ? 0.55 : 1)
    }

    /// Input-only row. The steppers are the single place the value is shown. The
    /// caption only names the setting, with no duplicated readout line.
    private var targetRow: some View {
        HStack(spacing: 8) {
            Text(state.strings.target)
                .font(.caption)
                .foregroundStyle(Palette.textSecondary)
            Spacer(minLength: 12)
            Stepper(value: $state.settings.targetHours, in: 0...23) {
                Text("\(state.settings.targetHours) h")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(Palette.textPrimary)
            }
            Stepper(value: $state.settings.targetMinutes, in: 0...59) {
                Text("\(state.settings.targetMinutes) \(state.strings.minutesShort)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(Palette.textPrimary)
            }
        }
        .controlSize(.small)
    }

    /// Input-only row, same contract as `targetRow`.
    private var lunchMinutesRow: some View {
        HStack(spacing: 8) {
            Text(state.strings.lunchLabel)
                .font(.caption)
                .foregroundStyle(Palette.textSecondary)
            Spacer(minLength: 12)
            Stepper(value: $state.settings.lunchMinutes, in: 0...180, step: 5) {
                Text("\(state.settings.lunchMinutes) \(state.strings.minutesShort)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(Palette.textPrimary)
            }
        }
        .controlSize(.small)
    }

    private var langRow: some View {
        HStack(spacing: 6) {
            Text(state.strings.langLabel)
                .font(.caption)
                .foregroundStyle(Palette.textSecondary)

            Spacer(minLength: 4)

            Picker("", selection: $state.settings.lang) {
                ForEach(Strings.Lang.allCases, id: \.rawValue) { lang in
                    Text(lang.label).tag(lang.rawValue)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .controlSize(.small)
            .frame(width: 150)
        }
    }

    private var launchAtLoginRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            toggleRow(state.strings.launchAtLoginLabel,
                      isOn: launchAtLoginBinding,
                      disabled: !isBundledApp)

            if !isBundledApp {
                Text(state.strings.launchAtLoginNote)
                    .font(.caption2)
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let launchAtLoginError {
                Text(launchAtLoginError)
                    .font(.caption2)
                    .foregroundStyle(Palette.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - ADP account id

    /// The `associateoid` every ADP call uses. The `/self` lookup fills it after a
    /// sign-in. The user can edit it by hand. A stored value takes priority over
    /// `/self`. Emptying the field clears it back to auto-fill.
    private var associateOIDRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(state.strings.associateOIDLabel)
                    .font(.caption)
                    .foregroundStyle(Palette.textSecondary)

                Spacer(minLength: 12)

                TextField(state.strings.associateOIDPlaceholder, text: $associateOIDText)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.caption, design: .monospaced))
                    .multilineTextAlignment(.trailing)
                    .foregroundStyle(Palette.textPrimary)
                    .frame(width: 140)
                    .focused($associateOIDFocused)
                    .onSubmit { commitAssociateOID() }
            }
            .controlSize(.small)

            Text(state.strings.associateOIDHint)
                .font(.caption2)
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { associateOIDText = state.associateOID }
        // Publish-side updates (auto-fill from `/self`, another window) reach the
        // buffer only while the user is not typing into it.
        .onChange(of: state.associateOID) { _, value in
            if !associateOIDFocused { associateOIDText = value }
        }
        .onChange(of: associateOIDFocused) { _, focused in
            if !focused { commitAssociateOID() }
        }
    }

    /// Commits the buffer. An unchanged value is a no-op, because a commit
    /// refreshes.
    private func commitAssociateOID() {
        let trimmed = associateOIDText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != state.associateOID else {
            associateOIDText = trimmed
            return
        }
        state.setAssociateOID(trimmed)
    }

    // MARK: - Saved credentials (zero-input auto sign-in)

    /// Auto sign-in always needs a stored pair, so the first toggle stays disabled
    /// (with an explanation) until one exists. Headless only makes sense once auto
    /// sign-in is on. The credential and logout buttons live in
    /// `sessionActionsRow`, on the same line as the log-out action.
    private var credentialRows: some View {
        VStack(alignment: .leading, spacing: 10) {
            // The row and its explanation/action stay tight. The setting rows use
            // the same 10 pt rhythm as the rest of the section.
            VStack(alignment: .leading, spacing: 4) {
                toggleRow(state.strings.autoLogin,
                          isOn: Binding(
                              get: { state.settings.autoLoginEnabled },
                              set: { enabled in
                                  state.settings.autoLoginEnabled = enabled
                                  // Headless is a sub-option of auto sign-in. Turning
                                  // the parent off must not leave it armed, or the
                                  // next enable would silently start invisible login
                                  // attempts.
                                  if !enabled { state.settings.headlessLogin = false }
                              }
                          ),
                          disabled: !state.hasStoredCredential)

                if !state.hasStoredCredential {
                    Text(state.strings.autoLoginNeedsCredential)
                        .font(.caption2)
                        .foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    // Manual sign-in path: the save offer still appears afterwards.
                    Button {
                        state.presentLogin(saveCredential: true)
                    } label: {
                        Text(state.strings.saveCredentialsNow)
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .tint(Palette.buttonBlue)
                }
            }

            toggleRow(state.strings.autoLoginHeadless,
                      isOn: $state.settings.headlessLogin,
                      disabled: !state.settings.autoLoginEnabled)
        }
    }

    // MARK: - Session actions (log out, forget credentials)

    /// Single trailing action row for the credential section. "Forget saved
    /// credentials" (destructive, danger tint) and "Log out" (neutral; the stored
    /// pair survives) share one line. Each button appears only when it applies,
    /// and the row renders nothing when neither does.
    @ViewBuilder
    private var sessionActionsRow: some View {
        if state.hasStoredCredential || state.isSessionValid {
            HStack(spacing: 8) {
                Spacer(minLength: 0)

                if state.hasStoredCredential {
                    Button {
                        state.forgetCredentials()
                    } label: {
                        Label(state.strings.forgetCredentials, systemImage: "trash")
                    }
                    .buttonStyle(SettingsActionButtonStyle(tint: Palette.danger))
                }

                if state.isSessionValid {
                    Button {
                        state.logout()
                    } label: {
                        Label(state.strings.logout,
                              systemImage: "rectangle.portrait.and.arrow.right")
                    }
                    .buttonStyle(SettingsActionButtonStyle(tint: Palette.textSecondary))
                }
            }
        }
    }

    // MARK: - Update row (Sparkle)

    /// One compact row before the version stamp: caption on the left, check button
    /// on the right (same quiet style as the other settings actions), and one
    /// status line underneath. Sparkle owns the dialogs, so nothing here opens a
    /// window.
    private var updateRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(state.strings.updatesTitle)
                    .font(.caption)
                    .foregroundStyle(Palette.textSecondary)

                Spacer(minLength: 12)

                Button {
                    updates.checkForUpdates()
                } label: {
                    Text(updates.isChecking ? state.strings.updatesChecking : state.strings.updatesCheck)
                }
                .buttonStyle(SettingsActionButtonStyle(tint: Palette.link))
                .disabled(!updates.isAvailable || !updates.canCheck || updates.isChecking)
                .opacity(updates.isAvailable ? 1 : 0.55)
            }

            Text(updateStatusLine)
                .font(.caption2)
                .foregroundStyle(updateStatusColor)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Status line under the button. The controller exposes a case. The text comes
    /// from `Strings` only.
    private var updateStatusLine: String {
        switch updates.statusText {
        case .unavailable:
            return state.strings.updatesUnavailable
        case .updateAvailable:
            return state.strings.updatesAvailable
        case .upToDate:
            return state.strings.updatesUpToDate
        case .moveToApplications:
            return state.strings.updatesMoveToApplications
        case .failed:
            return state.strings.updatesCheckFailed
        case .idle:
            guard let date = updates.lastCheckDate else { return state.strings.updatesNeverChecked }
            return state.strings.updatesLastCheck(Self.updateCheckStamp(date))
        }
    }

    private var updateStatusColor: Color {
        switch updates.statusText {
        case .updateAvailable: return Palette.green
        case .failed, .moveToApplications: return Palette.danger
        case .idle, .upToDate, .unavailable: return Palette.textSecondary
        }
    }

    /// "14:05" when the check happened today, "01/12" otherwise. The row stays on
    /// one line in the window.
    private static func updateCheckStamp(_ date: Date) -> String {
        let calendar = Calendar.current
        let formatter = DateFormatter()
        formatter.locale = .current
        if calendar.isDateInToday(date) {
            formatter.dateStyle = .none
            formatter.timeStyle = .short
        } else {
            formatter.dateStyle = .short
            formatter.timeStyle = .none
        }
        return formatter.string(from: date)
    }

    // MARK: - Version footer

    /// Small, non-interactive build stamp at the end of the settings window. A
    /// deployed app can then be identified at a glance.
    private var versionRow: some View {
        Text(state.strings.versionLabel(Self.appVersion))
            .font(.system(size: 10))
            .foregroundStyle(Palette.textSecondary.opacity(0.8))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 2)
            .accessibilityLabel(state.strings.versionLabel(Self.appVersion))
    }

    /// "1.0 (3)" from the bundle, or "dev" outside one (previews, bare `swift run`
    /// binary).
    private static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String
        let build = info?["CFBundleVersion"] as? String
        if let short, let build {
            return "\(short) (\(build))"
        }
        return "dev"
    }

    // MARK: - Launch at login

    /// `SMAppService.mainApp` only works for a bundled app. `swift run` must not
    /// pretend it can add a login item.
    private var isBundledApp: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { launchAtLogin },
            set: { setLaunchAtLogin($0) }
        )
    }

    /// Registers or unregisters the login item, then reconciles the toggle with
    /// what macOS recorded. `.requiresApproval` still counts as registered, but the
    /// user must allow it in System Settings.
    private func setLaunchAtLogin(_ enabled: Bool) {
        guard isBundledApp else {
            launchAtLoginError = state.strings.launchAtLoginNote
            return
        }

        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLoginError = nil
        } catch {
            logLine("[login-item] \(enabled ? "register" : "unregister") failed: \(error.localizedDescription)")
            launchAtLoginError = state.strings.launchAtLoginError
            // Revert: macOS refused, the toggle must not claim otherwise.
            syncLaunchAtLogin()
            return
        }

        syncLaunchAtLogin()
    }

    /// Reads the toggle state back from the system, the only source of truth.
    private func syncLaunchAtLogin() {
        guard isBundledApp else { return }
        let status = SMAppService.mainApp.status
        launchAtLogin = status == .enabled || status == .requiresApproval
        if status == .requiresApproval {
            launchAtLoginError = state.strings.launchAtLoginError
        }
    }
}

// MARK: - Button visuals

/// Bespoke settings action: a quiet tinted surface with a hairline border that
/// presses in place. The stock bordered style picks system colors, which do not
/// belong on the always-dark palette.
private struct SettingsActionButtonStyle: ButtonStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.caption)
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .fill(tint.opacity(configuration.isPressed ? 0.24 : 0.12))
            )
            .overlay(
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .strokeBorder(
                        tint.opacity(configuration.isPressed ? 0.55 : 0.28),
                        lineWidth: 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
    }
}

// MARK: - Window controller

/// Hosts `SettingsView` in one reusable window.
/// The app is a menu bar accessory, so `show(state:)` activates the app to bring
/// the window to the front. Closing the window never quits the app.
@MainActor
final class SettingsWindowController {

    static let shared = SettingsWindowController()

    private var window: NSWindow?

    private init() {}

    /// Shows the settings window. The first call creates the window and centers
    /// it. Later calls reuse the same window.
    func show(state: AppState) {
        let isNewWindow = window == nil
        let window = self.window ?? makeWindow(state: state)
        self.window = window

        window.title = state.strings.settings
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        if isNewWindow {
            window.center()
        }
    }

    /// Builds the window. `preferredContentSize` lets the window fit the SwiftUI
    /// content. The window stays dark, like the popover.
    private func makeWindow(state: AppState) -> NSWindow {
        let hosting = NSHostingController(rootView: SettingsView().environmentObject(state))
        hosting.sizingOptions = [.preferredContentSize]

        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.tabbingMode = .disallowed
        return window
    }
}

// MARK: - Previews

#Preview("Settings") {
    SettingsView().environmentObject(previewState(punchesAgo: [180]))
}
