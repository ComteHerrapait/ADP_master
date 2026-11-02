// DebugSidebarView.swift — offline control panel for debug mode.
//
// Compiled out of release builds (`#if DEBUG_MODE`; the flag is defined for the
// ADPMaster target in the debug configuration only — see `Package.swift`).
//
// Two jobs:
//   • freeze the clock at any instant (and step it) so every state of the day
//     can be inspected without waiting;
//   • create / edit / delete fake punches on that day.
//
// In/out is never chosen by hand: `DayCore.computeDay` pairs entries by sorted
// position, so the sidebar shows the parity that results from the times and
// re-sorts after every change. Nothing here calls ADP.

#if DEBUG_MODE
import ADPCore
import SwiftUI

struct DebugSidebarView: View {

    @EnvironmentObject private var state: AppState

    /// Draft clock value. Applied explicitly: binding the picker straight to
    /// `simulatedNow` would freeze the clock on the first redraw.
    @State private var draftDate = Date()

    /// Add-punch field ("HH:MM") and its validation flag.
    @State private var newPunchText = ""
    @State private var showsInvalidNewTime = false

    /// Inline row editor: index being edited + its "HH:MM" text.
    @State private var editingIndex: Int?
    @State private var editingText = ""

    private var strings: Strings { state.strings }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                clockSection
                separator
                punchesSection
                separator
                seedSection
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(DebugPalette.background)
        .onAppear { draftDate = state.currentDate() }
        .onChange(of: state.simulatedNow) { _, newValue in
            // Keep the picker in sync with the step buttons / reset.
            draftDate = newValue ?? Date()
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "ladybug.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(DebugPalette.orange)
                Text(strings.debugModeTitle)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(DebugPalette.textPrimary)
            }

            Text(strings.debugOfflineNote)
                .font(.system(size: 11))
                .foregroundStyle(DebugPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var separator: some View {
        Rectangle()
            .fill(DebugPalette.border)
            .frame(height: 1)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 10, weight: .bold))
            .tracking(0.6)
            .foregroundStyle(DebugPalette.textSecondary)
    }

    // MARK: - Clock

    private var clockSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle(strings.debugClockSection)

            HStack(spacing: 6) {
                Circle()
                    .fill(state.simulatedNow == nil ? DebugPalette.textSecondary : DebugPalette.green)
                    .frame(width: 7, height: 7)

                Text(clockSummary)
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(DebugPalette.textPrimary)
                    .lineLimit(1)
            }

            if state.simulatedNow != nil {
                Text(strings.debugFrozenNote)
                    .font(.system(size: 10))
                    .foregroundStyle(DebugPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            DatePicker(
                strings.debugSimulatedActive,
                selection: $draftDate,
                displayedComponents: [.date, .hourAndMinute]
            )
            .datePickerStyle(.field)
            .labelsHidden()
            .font(.system(size: 11))
            .foregroundStyle(DebugPalette.textPrimary)

            HStack(spacing: 6) {
                Button(strings.debugSetTime) {
                    state.debugSetSimulatedNow(draftDate)
                }
                .controlSize(.small)

                Button(strings.debugResetTime) {
                    state.debugSetSimulatedNow(nil)
                }
                .controlSize(.small)
                .disabled(state.simulatedNow == nil)
            }

            HStack(spacing: 6) {
                stepButton(strings.debugMinus30, minutes: -30)
                stepButton(strings.debugMinus1, minutes: -1)
                stepButton(strings.debugPlus1, minutes: 1)
                stepButton(strings.debugPlus30, minutes: 30)
            }
        }
    }

    private var clockSummary: String {
        let time = DayCore.formatTime(DayCore.minutesSinceMidnight(state.currentDate()))
        guard state.simulatedNow != nil else { return strings.debugRealTime }
        return "\(strings.debugSimulatedActive) · \(time)"
    }

    /// Steps from the *current* value: with no simulated clock yet, the first
    /// step freezes real time plus the delta.
    private func stepButton(_ title: String, minutes: Int) -> some View {
        Button(title) {
            state.debugSetSimulatedNow(
                state.currentDate().addingTimeInterval(Double(minutes) * 60)
            )
        }
        .controlSize(.small)
    }

    // MARK: - Punches

    private var punchesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                sectionTitle(strings.debugPunchesSection)
                Spacer(minLength: 0)
                Text("\(state.debugEntries.count)")
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(DebugPalette.textSecondary)
            }

            if state.debugEntries.isEmpty {
                Text(strings.debugNoPunches)
                    .font(.system(size: 11))
                    .foregroundStyle(DebugPalette.textSecondary)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(state.debugEntries.enumerated()), id: \.offset) { index, entry in
                        punchRow(index: index, entry: entry)
                    }
                }
            }

            Text(strings.debugParityNote)
                .font(.system(size: 10))
                .foregroundStyle(DebugPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            addPunchEditor
        }
    }

    private func punchRow(index: Int, entry: ClockEntry) -> some View {
        let isClockIn = index % 2 == 0
        let time = DayCore.formatTime(DayCore.toMinutes(iso: entry.entryDateTime))

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: isClockIn ? "arrow.right" : "arrow.left")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isClockIn ? DebugPalette.green : DebugPalette.danger)

                Text(time)
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(DebugPalette.textPrimary)
                    .frame(width: 44, alignment: .leading)

                Text(isClockIn ? strings.subIn : strings.subOut)
                    .font(.system(size: 11))
                    .foregroundStyle(DebugPalette.textSecondary)

                Spacer(minLength: 0)

                Button {
                    beginEdit(index: index, time: time)
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .foregroundStyle(DebugPalette.link)
                .help(strings.debugEdit)

                Button {
                    // Row indices shift on removal: drop any inline editor.
                    cancelEdit()
                    state.debugRemove(at: index)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .foregroundStyle(DebugPalette.danger)
                .help(strings.debugDelete)
            }

            if editingIndex == index {
                editRow(index: index)
            }
        }
        .padding(.vertical, 5)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(DebugPalette.border)
                .frame(height: 1)
        }
    }

    private func editRow(index: Int) -> some View {
        HStack(spacing: 6) {
            TextField("HH:MM", text: $editingText)
                .textFieldStyle(.roundedBorder)
                .font(.system(.caption, design: .monospaced))
                .multilineTextAlignment(.center)
                .foregroundStyle(DebugPalette.textPrimary)
                .frame(width: 64)
                .onSubmit { saveEdit(at: index) }

            Button(strings.debugSave) { saveEdit(at: index) }
                .controlSize(.small)
                .disabled(AppSettings.parseHHMM(editingText) == nil)

            Button(strings.cancel) { cancelEdit() }
                .controlSize(.small)
        }
        .padding(.leading, 19)
    }

    private func beginEdit(index: Int, time: String) {
        editingIndex = index
        editingText = time
        showsInvalidNewTime = false
    }

    private func cancelEdit() {
        editingIndex = nil
        editingText = ""
    }

    /// Edit = change the HH:MM only; the store is re-sorted, so parity (in/out)
    /// can move to another row, which the list shows immediately.
    private func saveEdit(at index: Int) {
        guard let minutes = AppSettings.parseHHMM(editingText) else { return }
        state.debugUpdate(at: index, minutes: minutes)
        cancelEdit()
    }

    private var addPunchEditor: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                TextField("HH:MM", text: $newPunchText)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.caption, design: .monospaced))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(DebugPalette.textPrimary)
                    .frame(width: 64)
                    .onSubmit(addPunch)

                Button(strings.debugAdd) { addPunch() }
                    .controlSize(.small)
                    .disabled(AppSettings.parseHHMM(newPunchText) == nil)

                Spacer(minLength: 0)
            }

            if showsInvalidNewTime {
                Text(strings.invalidTime)
                    .font(.system(size: 10))
                    .foregroundStyle(DebugPalette.danger)
            }
        }
    }

    /// New punch = insert at the chosen time; its in/out label follows from the
    /// sorted position, so the list shows the resulting parity.
    private func addPunch() {
        guard let minutes = AppSettings.parseHHMM(newPunchText) else {
            showsInvalidNewTime = true
            return
        }
        showsInvalidNewTime = false
        // Insertion re-sorts the list: an open row editor would point at the
        // wrong row afterwards.
        cancelEdit()
        state.debugAdd(minutes: minutes)
        newPunchText = ""
    }

    // MARK: - Seeds

    private var seedSection: some View {
        HStack(spacing: 8) {
            Button(strings.debugLoadSample) { state.debugLoadSampleDay() }
                .controlSize(.small)

            Button(strings.debugClearAll) { state.debugClear() }
                .controlSize(.small)
                .disabled(state.debugEntries.isEmpty)

            Spacer(minLength: 0)
        }
    }
}

// MARK: - Palette

/// Same always-dark look as the popover, kept separate so the popover's own
/// palette stays private to it. Debug builds only.
enum DebugPalette {
    /// Canvas behind the popover card in the right pane.
    static let canvas = Color(red: 0.07, green: 0.07, blue: 0.08)
    static let background = Color(red: 0.11, green: 0.11, blue: 0.12)
    static let border = Color(red: 0.17, green: 0.17, blue: 0.19)
    static let textPrimary = Color(red: 0.95, green: 0.95, blue: 0.96)
    static let textSecondary = Color(red: 0.66, green: 0.66, blue: 0.70)
    static let green = Color(red: 0.20, green: 0.78, blue: 0.35)
    static let danger = Color(red: 1.0, green: 0.54, blue: 0.48)
    static let orange = Color(red: 0.96, green: 0.65, blue: 0.14)
    static let link = Color(red: 0.43, green: 0.66, blue: 1.0)
}
#endif
