// SettingsView.swift — settings pages inside the menu-bar popover.
//
// Main → Settings → ADP account. Each subpage starts with a back header. The
// views use the always-dark popover palette and native controls. The popover
// fixes the width at 340 pt.
//
// All text comes from `state.strings`. Bindings go through `$state.settings`.
// Its `didSet` persists and recomputes the day, so changes apply immediately.

import ADPCore
import ServiceManagement
import SwiftUI

// MARK: - Settings page

struct SettingsView: View {

    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var router: PopoverRouter

    /// Sparkle-backed updater. It is inert in a DEBUG build, so previews and
    /// dev runs never hit the network. This is `@ObservedObject`, not
    /// `@StateObject`: the app delegate owns the single instance.
    @ObservedObject private var updates = UpdateController.shared

    /// Mirror of `SMAppService.mainApp.status`. The system is the source of
    /// truth. Nothing is persisted. `syncLaunchAtLogin()` refreshes it.
    @State private var launchAtLogin = false
    /// Set when `SMAppService.mainApp.register()` throws or needs approval.
    @State private var launchAtLoginError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PopoverSubpageHeader(
                title: state.strings.settings,
                backLabel: state.strings.back
            ) {
                router.goBack()
            }

            workDaySection
            remindersSection
            generalSection
            accountLink
            aboutSection
        }
        .padding(16)
        .frame(width: PopoverMetrics.width, alignment: .leading)
        .onAppear {
            syncLaunchAtLogin(clearingError: true)
        }
    }

    // MARK: - Work day

    private var workDaySection: some View {
        SettingsSection(title: state.strings.workDaySection) {
            SettingsRow(state.strings.target) {
                HStack(spacing: 10) {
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

            SettingsDivider()

            SettingsRow(state.strings.lunchLabel) {
                ValueStepper(
                    valueText: "\(state.settings.lunchMinutes) \(state.strings.minutesShort)",
                    accessibilityLabel: state.strings.lunchLabel,
                    value: $state.settings.lunchMinutes,
                    range: 0...600,
                    step: 5
                )
            }
        }
    }

    // MARK: - Reminders

    private var remindersSection: some View {
        SettingsSection(title: state.strings.remindersSection) {
            SettingsBlock {
                Toggle(state.strings.notifyLabel, isOn: $state.settings.notifyEnabled)
                    .font(.system(size: 13))
            }

            SettingsDivider()

            SettingsBlock {
                Toggle(state.strings.lunchReminderSetting,
                       isOn: $state.settings.lunchReminderEnabled)
                    .font(.system(size: 13))

                Text(state.strings.lunchReminderSettingHint(state.settings.lunchMinutes))
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - General

    private var generalSection: some View {
        SettingsSection(title: state.strings.generalSection) {
            SettingsBlock {
                Toggle(state.strings.launchAtLoginLabel, isOn: launchAtLoginBinding)
                    .font(.system(size: 13))
                    .disabled(!isBundledApp)

                if !isBundledApp {
                    Text(state.strings.launchAtLoginNote)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let launchAtLoginError {
                    Text(launchAtLoginError)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            SettingsDivider()

            SettingsRow(state.strings.langLabel) {
                Picker(state.strings.langLabel, selection: $state.settings.lang) {
                    Text(state.strings.langSystemDefault).tag("system")
                    ForEach(Strings.Lang.allCases, id: \.rawValue) { lang in
                        Text(lang.label).tag(lang.rawValue)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }

            SettingsDivider()

            // The toggle is the explicit consent for local MCP access.
            SettingsBlock {
                Toggle(state.strings.mcpAccessLabel, isOn: $state.settings.mcpEnabled)
                    .font(.system(size: 13))

                Text(state.strings.mcpAccessHint)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - ADP account drill-in

    private var accountLink: some View {
        SettingsCard {
            Button {
                router.navigate(to: .account)
            } label: {
                HStack(spacing: 8) {
                    Text(state.strings.adpAccountSection)
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.textPrimary)

                    Spacer(minLength: 8)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.textSecondary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(state.strings.adpAccountSection)
        }
    }

    // MARK: - About

    /// Version stamp and the update check. The update row is hidden when this
    /// build cannot update itself (DEBUG or keyless).
    private var aboutSection: some View {
        SettingsSection(title: state.strings.aboutSection) {
            SettingsBlock {
                Text(state.strings.versionLabel(Self.appVersion))
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(Palette.textSecondary)
                    .accessibilityLabel(state.strings.versionLabel(Self.appVersion))
            }

            if updates.isAvailable {
                SettingsDivider()
                updateRow
            }
        }
    }

    /// Caption, check button and one status line. Sparkle owns the dialogs, so
    /// nothing here opens a window.
    private var updateRow: some View {
        SettingsBlock {
            HStack(spacing: 8) {
                Text(state.strings.updatesTitle)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.textPrimary)

                Spacer(minLength: 12)

                Button(updates.isChecking ? state.strings.updatesChecking : state.strings.updatesCheck) {
                    updates.checkForUpdates()
                }
                .controlSize(.small)
                .disabled(!updates.isAvailable || !updates.canCheck || updates.isChecking)
            }

            Text(updateStatusLine)
                .font(.system(size: 11))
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

    /// "1.5.0 (54)" from the bundle, or "dev" outside one (previews, bare binary).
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

        syncLaunchAtLogin(clearingError: true)
    }

    /// Reads the toggle state back from the system, the only source of truth.
    /// `clearingError` drops a stale approval/error line once the system no
    /// longer requires approval; a fresh register/unregister failure keeps its
    /// error because it calls this with the default false.
    private func syncLaunchAtLogin(clearingError: Bool = false) {
        guard isBundledApp else { return }
        let status = SMAppService.mainApp.status
        launchAtLogin = status == .enabled || status == .requiresApproval
        if status == .requiresApproval {
            launchAtLoginError = state.strings.launchAtLoginError
        } else if clearingError {
            launchAtLoginError = nil
        }
    }
}

// MARK: - ADP account subpage

struct AccountSettingsView: View {

    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var router: PopoverRouter

    /// Text buffer for the account-id row. The user edits it freely. It commits
    /// on submit or when the field loses focus, never on every keystroke, because
    /// each commit refreshes the status.
    @State private var associateOIDText = ""
    @FocusState private var associateOIDFocused: Bool

    /// Drives the native confirmation alert of the forget button.
    @State private var showForgetConfirmation = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PopoverSubpageHeader(
                title: state.strings.adpAccountSection,
                backLabel: state.strings.back
            ) {
                commitAssociateOID()
                router.goBack()
            }

            SettingsCard {
                associateOIDRow
                SettingsDivider()
                credentialRows

                if state.hasStoredCredential || state.isSessionValid {
                    SettingsDivider()
                    sessionActions
                }
            }
        }
        .padding(16)
        .frame(width: PopoverMetrics.width, alignment: .leading)
        .alert(state.strings.forgetConfirmTitle, isPresented: $showForgetConfirmation) {
            Button(state.strings.forgetConfirmAction, role: .destructive) {
                state.forgetCredentials()
            }
            Button(state.strings.cancel, role: .cancel) {}
        } message: {
            Text(state.strings.forgetConfirmMessage)
        }
        .onDisappear {
            commitAssociateOID()
        }
    }

    /// The `associateoid` every ADP call uses. The `/self` lookup fills it after a
    /// sign-in. The user can edit it by hand. A stored value takes priority over
    /// `/self`. Emptying the field clears it back to auto-fill.
    private var associateOIDRow: some View {
        SettingsBlock {
            TextField(
                state.strings.associateOIDLabel,
                text: $associateOIDText,
                prompt: Text(state.strings.associateOIDPlaceholder)
            )
            .font(.system(.body, design: .monospaced))
            .focused($associateOIDFocused)
            .onSubmit { commitAssociateOID() }
            .onAppear { associateOIDText = state.associateOID }
            // Publish-side updates (auto-fill from `/self`) reach the buffer only
            // while the user is not typing into it.
            .onChange(of: state.associateOID) { _, value in
                if !associateOIDFocused { associateOIDText = value }
            }
            .onChange(of: associateOIDFocused) { _, focused in
                if !focused { commitAssociateOID() }
            }

            Text(state.strings.associateOIDHint)
                .font(.system(size: 11))
                .foregroundStyle(Palette.textSecondary)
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
        SettingsBlock {
            Toggle(state.strings.autoLogin, isOn: Binding(
                get: { state.settings.autoLoginEnabled },
                set: { enabled in
                    state.settings.autoLoginEnabled = enabled
                    if !enabled { state.settings.headlessLogin = false }
                }
            ))
            .font(.system(size: 13))
            .disabled(!state.hasStoredCredential)

            if !state.hasStoredCredential {
                Text(state.strings.autoLoginNeedsCredential)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                // Manual sign-in path: the save offer still appears afterwards.
                Button(state.strings.saveCredentialsNow) {
                    state.presentLogin(saveCredential: true)
                }
                .controlSize(.small)
            }

            Toggle(state.strings.autoLoginHeadless, isOn: $state.settings.headlessLogin)
                .font(.system(size: 13))
                .disabled(!state.settings.autoLoginEnabled)

            Text(state.strings.autoLoginHeadlessHint)
                .font(.system(size: 11))
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Actions that apply only when a credential or a session exists. Both
    /// actions share one row. Log Out comes first, then the destructive forget
    /// action in red.
    private var sessionActions: some View {
        SettingsBlock {
            HStack(spacing: 12) {
                if state.isSessionValid {
                    Button(state.strings.logout) {
                        state.logout()
                    }
                    .controlSize(.small)
                }

                if state.hasStoredCredential {
                    Button(state.strings.forgetCredentials, role: .destructive) {
                        showForgetConfirmation = true
                    }
                    .controlSize(.small)
                    .foregroundStyle(Palette.danger)
                }

                Spacer(minLength: 0)
            }
        }
    }
}

// MARK: - Subpage header

/// Back chevron and page title. The whole row is clickable.
private struct PopoverSubpageHeader: View {

    let title: String
    let backLabel: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 12, weight: .semibold))
                    .accessibilityHidden(true)

                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)

                Spacer(minLength: 0)
            }
            .foregroundStyle(Palette.textPrimary)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(backLabel)
        .accessibilityLabel("\(backLabel) \(title)")
        .accessibilityHint(backLabel)
    }
}

// MARK: - Grouped settings layout

/// Grouped card with a small semibold section header.
private struct SettingsSection<Content: View>: View {

    let title: String
    private let content: Content

    init(title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.textSecondary)
                .accessibilityAddTraits(.isHeader)

            SettingsCard {
                content
            }
        }
    }
}

/// Raised dark card. Rows inside the card stack vertically.
private struct SettingsCard<Content: View>: View {

    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .fill(Palette.surfaceRaised)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .strokeBorder(Palette.hairline, lineWidth: 1)
        )
    }
}

/// Label on the leading edge and a control on the trailing edge.
private struct SettingsRow<Content: View>: View {

    let title: String
    private let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(Palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 8)

            content
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }
}

/// Leading-aligned content block inside a card.
private struct SettingsBlock<Content: View>: View {

    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            content
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SettingsDivider: View {
    var body: some View {
        Rectangle()
            .fill(Palette.border)
            .frame(height: 1)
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

// MARK: - Previews

#Preview("Settings") {
    SettingsView()
        .environmentObject(previewState(punchesAgo: [180]))
        .environmentObject(PopoverRouter(page: .settings))
        .preferredColorScheme(.dark)
}

#Preview("ADP account") {
    AccountSettingsView()
        .environmentObject(previewState(punchesAgo: [180]))
        .environmentObject(PopoverRouter(page: .account))
        .preferredColorScheme(.dark)
}
