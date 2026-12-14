// SettingsView.swift — the Settings window content and controller.
//
// Settings live in a separate window, not in the popover. The window hosts
// `SettingsView` in an `NSHostingController` and fits the SwiftUI content size.
// The view uses a native grouped `Form`. It follows the system appearance and
// accent color. The popover keeps its always-dark palette. Settings is the only
// separate window.
//
// All text comes from `state.strings` (FR default, EN or system language in
// this window). Bindings go through `$state.settings`. Its `didSet` persists
// and recomputes the day, so changes apply immediately.

import ADPCore
import AppKit
import Combine
import ServiceManagement
import SwiftUI

extension Notification.Name {
    /// Posted when the settings window opens. The app delegate closes the popover.
    static let adpSettingsDidOpen = Notification.Name("adpSettingsDidOpen")
}

struct SettingsView: View {

    @EnvironmentObject private var state: AppState

    /// Sparkle-backed updater. It is inert in a DEBUG build, so previews and
    /// dev runs never hit the network. This is `@ObservedObject`, not
    /// `@StateObject`: the app delegate owns the single instance.
    @ObservedObject private var updates = UpdateController.shared

    /// Text buffer for the account-id row. The user edits it freely. It commits
    /// on submit or when the field loses focus, never on every keystroke, because
    /// each commit refreshes the status.
    @State private var associateOIDText = ""
    @FocusState private var associateOIDFocused: Bool

    /// Drives the native confirmation alert of the forget button.
    @State private var showForgetConfirmation = false

    /// Mirror of `SMAppService.mainApp.status`. The system is the source of
    /// truth. Nothing is persisted. `syncLaunchAtLogin()` refreshes it.
    @State private var launchAtLogin = false
    /// Set when `SMAppService.mainApp.register()` throws or needs approval.
    @State private var launchAtLoginError: String?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                workDaySection
                remindersSection
                generalSection
                accountSection
                aboutSection
            }
            .formStyle(.grouped)
            .fixedSize(horizontal: false, vertical: true)

            // Quit sits outside the Form, aligned with the grouped content inset.
            HStack {
                Button(state.strings.quit) {
                    NSApp.terminate(nil)
                }
                .controlSize(.small)

                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .alert(state.strings.forgetConfirmTitle, isPresented: $showForgetConfirmation) {
            Button(state.strings.forgetConfirmAction, role: .destructive) {
                state.forgetCredentials()
            }
            Button(state.strings.cancel, role: .cancel) {}
        } message: {
            Text(state.strings.forgetConfirmMessage)
        }
        .onAppear {
            syncLaunchAtLogin()
        }
    }

    // MARK: - Work day

    private var workDaySection: some View {
        Section {
            LabeledContent(state.strings.target) {
                HStack(spacing: 12) {
                    ValueStepper(
                        valueText: "\(state.settings.targetHours) h",
                        accessibilityLabel: state.strings.hoursLabel,
                        value: $state.settings.targetHours,
                        range: 0...23
                    )
                    ValueStepper(
                        valueText: "\(state.settings.targetMinutes) \(state.strings.minutesShort)",
                        accessibilityLabel: state.strings.minutesLabel,
                        value: $state.settings.targetMinutes,
                        range: 0...59
                    )
                }
            }

            LabeledContent(state.strings.lunchLabel) {
                ValueStepper(
                    valueText: "\(state.settings.lunchMinutes) \(state.strings.minutesShort)",
                    accessibilityLabel: state.strings.lunchLabel,
                    value: $state.settings.lunchMinutes,
                    range: 0...180,
                    step: 5
                )
            }
        } header: {
            Text(state.strings.workDaySection)
        }
    }

    // MARK: - Reminders

    private var remindersSection: some View {
        Section {
            Toggle(state.strings.notifyLabel, isOn: $state.settings.notifyEnabled)

            Toggle(state.strings.lunchReminderSetting,
                   isOn: $state.settings.lunchReminderEnabled)

            Text(state.strings.lunchReminderSettingHint(state.settings.lunchMinutes))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text(state.strings.remindersSection)
        }
    }

    // MARK: - General

    private var generalSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Toggle(state.strings.launchAtLoginLabel, isOn: launchAtLoginBinding)
                    .disabled(!isBundledApp)

                if !isBundledApp {
                    Text(state.strings.launchAtLoginNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let launchAtLoginError {
                    Text(launchAtLoginError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Picker(state.strings.langLabel, selection: $state.settings.lang) {
                Text(state.strings.langSystemDefault).tag("system")
                ForEach(Strings.Lang.allCases, id: \.rawValue) { lang in
                    Text(lang.label).tag(lang.rawValue)
                }
            }
            .pickerStyle(.menu)
        } header: {
            Text(state.strings.generalSection)
        }
    }

    // MARK: - ADP account

    private var accountSection: some View {
        Section {
            associateOIDRow
            credentialRows
            sessionActions
        } header: {
            Text(state.strings.adpAccountSection)
        }
    }

    /// The `associateoid` every ADP call uses. The `/self` lookup fills it after a
    /// sign-in. The user can edit it by hand. A stored value takes priority over
    /// `/self`. Emptying the field clears it back to auto-fill.
    private var associateOIDRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField(
                state.strings.associateOIDLabel,
                text: $associateOIDText,
                prompt: Text(state.strings.associateOIDPlaceholder)
            )
            .font(.system(.body, design: .monospaced))
            .focused($associateOIDFocused)
            .onSubmit { commitAssociateOID() }
            .onAppear { associateOIDText = state.associateOID }
            // Publish-side updates (auto-fill from `/self`, another window) reach
            // the buffer only while the user is not typing into it.
            .onChange(of: state.associateOID) { _, value in
                if !associateOIDFocused { associateOIDText = value }
            }
            .onChange(of: associateOIDFocused) { _, focused in
                if !focused { commitAssociateOID() }
            }

            Text(state.strings.associateOIDHint)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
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

    /// Auto sign-in always needs a stored pair. The first toggle stays disabled
    /// with an explanation until one exists. Background sign-in only applies
    /// once auto sign-in is on. Turning auto sign-in off also clears background
    /// sign-in, so the next enable never starts invisible attempts.
    private var credentialRows: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(state.strings.autoLogin, isOn: Binding(
                get: { state.settings.autoLoginEnabled },
                set: { enabled in
                    state.settings.autoLoginEnabled = enabled
                    if !enabled { state.settings.headlessLogin = false }
                }
            ))
            .disabled(!state.hasStoredCredential)

            if !state.hasStoredCredential {
                Text(state.strings.autoLoginNeedsCredential)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                // Manual sign-in path: the save offer still appears afterwards.
                Button(state.strings.saveCredentialsNow) {
                    state.presentLogin(saveCredential: true)
                }
                .controlSize(.small)
            }

            Toggle(state.strings.autoLoginHeadless, isOn: $state.settings.headlessLogin)
                .disabled(!state.settings.autoLoginEnabled)

            Text(state.strings.autoLoginHeadlessHint)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Actions that apply only when a credential or a session exists. Both
    /// actions share one row. Log Out comes first, then the destructive forget
    /// action in red.
    @ViewBuilder
    private var sessionActions: some View {
        if state.hasStoredCredential || state.isSessionValid {
            HStack(spacing: 16) {
                if state.isSessionValid {
                    Button(state.strings.logout) {
                        state.logout()
                    }
                }

                if state.hasStoredCredential {
                    Button(state.strings.forgetCredentials, role: .destructive) {
                        showForgetConfirmation = true
                    }
                    .foregroundStyle(.red)
                }
            }
        }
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

    // MARK: - About

    /// Version stamp and the update check. The update row is hidden when this
    /// build cannot update itself (DEBUG or keyless).
    private var aboutSection: some View {
        Section {
            versionRow

            if updates.isAvailable {
                updateRow
            }
        } header: {
            Text(state.strings.aboutSection)
        }
    }

    /// Build stamp, e.g. "Version 1.3 (44)".
    private var versionRow: some View {
        Text(state.strings.versionLabel(Self.appVersion))
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityLabel(state.strings.versionLabel(Self.appVersion))
    }

    /// Caption, check button and one status line. Sparkle owns the dialogs, so
    /// nothing here opens a window.
    private var updateRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(state.strings.updatesTitle)

                Spacer(minLength: 12)

                Button(updates.isChecking ? state.strings.updatesChecking : state.strings.updatesCheck) {
                    updates.checkForUpdates()
                }
                .disabled(!updates.isAvailable || !updates.canCheck || updates.isChecking)
            }

            Text(updateStatusLine)
                .font(.caption)
                .foregroundStyle(updateStatusColor)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, 4)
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
        case .updateAvailable: return .green
        case .failed, .moveToApplications: return .red
        case .idle, .upToDate, .unavailable: return .secondary
        }
    }

    /// "14:05" when the check happened today, "01/12" otherwise.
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

    /// "1.3 (44)" from the bundle, or "dev" outside one (previews, bare binary).
    private static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String
        let build = info?["CFBundleVersion"] as? String
        if let short, let build {
            return "\(short) (\(build))"
        }
        return "dev"
    }
}

// MARK: - Value stepper

/// Value text on the left followed by the native stepper arrows on the right.
/// The stepper keeps the VoiceOver label and reads the value text.
private struct ValueStepper: View {

    let valueText: String
    let accessibilityLabel: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    var step: Int = 1

    var body: some View {
        HStack(spacing: 4) {
            Text(valueText)
                .monospacedDigit()

            Stepper("", value: $value, in: range, step: step)
                .labelsHidden()
                .accessibilityLabel(accessibilityLabel)
                .accessibilityValue(valueText)
        }
    }
}

// MARK: - Window controllers

/// Hosts `SettingsView` in one reusable window.
/// The app is a menu bar accessory, so `show(state:)` activates the app to bring
/// the window to the front. Closing the window never quits the app.
@MainActor
final class SettingsWindowController {

    static let shared = SettingsWindowController()

    private(set) var window: NSWindow?
    private var cancellables = Set<AnyCancellable>()

    private init() {}

    /// Shows the settings window. The first call creates the window and centers
    /// it. Later calls reuse the same window. Posts `.adpSettingsDidOpen` so the
    /// delegate closes the popover.
    func show(state: AppState) {
        let isNewWindow = window == nil
        let window = self.window ?? makeWindow(state: state)
        self.window = window
        let wasVisible = window.isVisible

        window.title = state.strings.settingsWindowTitle
        NotificationCenter.default.post(name: .adpSettingsDidOpen, object: nil)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        if isNewWindow {
            window.center()
        }
        // Only clear focus when the window opens. A show of the visible window
        // keeps the current focus, so it does not interrupt the user.
        guard !wasVisible else { return }
        // AppKit selects the first key view when the window becomes key. Clear
        // the first responder so no text field has focus on open.
        window.makeFirstResponder(nil)
        // AppKit can select a key view again during the show. Clear the first
        // responder again on the next main run loop turn.
        DispatchQueue.main.async { [weak window] in
            window?.makeFirstResponder(nil)
        }
    }

    /// Builds the window. `preferredContentSize` lets the window fit the SwiftUI
    /// content. The window follows the system appearance.
    private func makeWindow(state: AppState) -> NSWindow {
        let hosting = NSHostingController(rootView: SettingsView().environmentObject(state))
        hosting.sizingOptions = [.preferredContentSize]

        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.fullScreenNone)

        // The title follows the language setting while the window is open.
        state.$settings
            .map { Strings(lang: $0.lang).settingsWindowTitle }
            .removeDuplicates()
            .sink { [weak self] title in self?.window?.title = title }
            .store(in: &cancellables)
        return window
    }
}

// MARK: - Previews

#Preview("Settings") {
    SettingsView().environmentObject(previewState(punchesAgo: [180]))
}
