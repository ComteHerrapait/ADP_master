// SettingsView.swift — SwiftUI `Settings` scene, persisted immediately to
// UserDefaults through `SettingsStore` (AppState.settings.didSet).
//
// Changes apply live: AppState recomputes the day whenever settings change, so
// the popover and the menu-bar label follow without a restart.

import AppKit
import ADPCore
import ServiceManagement
import SwiftUI

struct SettingsView: View {

    @EnvironmentObject private var state: AppState

    /// Window bounds are edited as text (validated) so an invalid range is
    /// rejected instead of silently clamped.
    @State private var windowStart = ""
    @State private var windowEnd = ""
    @State private var showsWindowError = false

    /// Set when `SMAppService.mainApp.register()` throws or needs approval.
    @State private var launchAtLoginError: String?

    /// `SMAppService.mainApp` only works for a bundled app: `swift run` must not
    /// pretend it can add a login item.
    private var isBundledApp: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    var body: some View {
        Form {
            Section {
                LabeledContent(state.strings.targetLabel) {
                    HStack(spacing: 12) {
                        Stepper(value: $state.settings.targetHours, in: 0...23) {
                            Text("\(state.settings.targetHours) h").monospacedDigit()
                        }
                        Stepper(value: $state.settings.targetMinutes, in: 0...59) {
                            Text("\(state.settings.targetMinutes) \(state.strings.minutesShort)")
                                .monospacedDigit()
                        }
                        Text(state.settings.targetDisplay)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }

                LabeledContent(state.strings.lunchLabel) {
                    HStack(spacing: 12) {
                        Stepper(value: $state.settings.lunchMinutes, in: 0...180, step: 5) {
                            Text("\(state.settings.lunchMinutes) \(state.strings.minutesShort)")
                                .monospacedDigit()
                        }
                        Text(DayCore.formatDuration(state.settings.lunchMinutes))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }

                LabeledContent(state.strings.windowLabel) {
                    HStack(spacing: 6) {
                        TextField("", text: $windowStart)
                            .frame(width: 56)
                            .multilineTextAlignment(.center)
                            .monospacedDigit()
                            .onSubmit { validateWindow(showError: true) }
                        Text("–")
                        TextField("", text: $windowEnd)
                            .frame(width: 56)
                            .multilineTextAlignment(.center)
                            .monospacedDigit()
                            .onSubmit { validateWindow(showError: true) }
                    }
                }

                if showsWindowError {
                    Text(state.strings.invalidWindow)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section {
                LabeledContent(state.strings.langLabel) {
                    Picker("", selection: $state.settings.lang) {
                        ForEach(Strings.Lang.allCases, id: \.rawValue) { lang in
                            Text(lang.label).tag(lang.rawValue)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 180)
                }
            }

            Section {
                // Both toggles are live since M4 (see AppState.evaluateNotifications).
                Toggle(state.strings.notifyLabel, isOn: $state.settings.notifyEnabled)
                Toggle(state.strings.lunchReminderLabel, isOn: $state.settings.lunchReminderEnabled)
            }

            Section {
                Toggle(state.strings.launchAtLoginLabel, isOn: launchAtLoginBinding)
                    .disabled(!isBundledApp)

                if !isBundledApp {
                    Text(state.strings.launchAtLoginNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let launchAtLoginError {
                    Text(launchAtLoginError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .onAppear {
            syncWindowFields()
            syncLaunchAtLogin()
            // An accessory app has no Dock icon to click: make the window key
            // even when SettingsLink/AppKit did not activate us.
            NSApp.activate(ignoringOtherApps: true)
        }
        .onChange(of: windowStart) { _, _ in validateWindow(showError: false) }
        .onChange(of: windowEnd) { _, _ in validateWindow(showError: false) }
        .onChange(of: state.settings.lunchWindowStart) { _, _ in syncWindowFields() }
        .onChange(of: state.settings.lunchWindowEnd) { _, _ in syncWindowFields() }
    }

    // MARK: - Launch at login

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { state.settings.launchAtLogin },
            set: { setLaunchAtLogin($0) }
        )
    }

    /// Registers/unregisters the login item, then reconciles the toggle with
    /// what macOS actually recorded (`.requiresApproval` still counts as
    /// registered, but the user has to allow it in System Settings).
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
            state.settings.launchAtLogin = enabled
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

    /// The system is the source of truth; the persisted flag only seeds the UI
    /// before the first check.
    private func syncLaunchAtLogin() {
        guard isBundledApp else { return }
        let status = SMAppService.mainApp.status
        let registered = status == .enabled || status == .requiresApproval
        if state.settings.launchAtLogin != registered {
            state.settings.launchAtLogin = registered
        }
        if status == .requiresApproval {
            launchAtLoginError = state.strings.launchAtLoginError
        }
    }

    // MARK: - Window validation

    private func syncWindowFields() {
        windowStart = state.settings.lunchWindowStart
        windowEnd = state.settings.lunchWindowEnd
    }

    /// Persists only a valid, strictly increasing window. `showError` is true on
    /// submit (explicit rejection); typing stays silent until the text parses.
    private func validateWindow(showError: Bool) {
        guard let start = AppSettings.parseHHMM(windowStart),
              let end = AppSettings.parseHHMM(windowEnd),
              end > start
        else {
            if showError { showsWindowError = true }
            return
        }

        showsWindowError = false
        let normalizedStart = AppSettings.formatHHMM(start)
        let normalizedEnd = AppSettings.formatHHMM(end)
        if state.settings.lunchWindowStart != normalizedStart {
            state.settings.lunchWindowStart = normalizedStart
        }
        if state.settings.lunchWindowEnd != normalizedEnd {
            state.settings.lunchWindowEnd = normalizedEnd
        }
    }
}
