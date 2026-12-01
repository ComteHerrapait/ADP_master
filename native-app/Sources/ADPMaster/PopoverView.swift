// PopoverView.swift — the menu-bar popover (fixed 340 pt wide).
//
// Visual language comes from docs/designs/punch-assist-revised-popover.html
// ("Punch Assist – revised popover"): an always-dark card on the fixed palette
// `Palette` (ADPCore/Theme.swift), a 112 pt ring hero, a thin day timeline, the
// day's punches (open by default), a full-width primary punch button with the next direction under it,
// the lunch/balance lines, and an inline settings section (there is no separate
// Settings window any more).
//
// Order: status line, ring hero, day timeline, punches, punch button + next
// direction, divider, debit/credit balance, settings (collapsed), footer.
//
// The view is forced dark on purpose: the design has one appearance, so system
// light mode must not recolor it.
//
// All text comes from `state.strings` (FR default, EN toggle in the settings
// section).
//
// The visualizations are pure derived views of the same `DayResult`: no rule is
// recomputed here beyond the per-row durations the timeline needs (those helpers
// mirror `DayCore.computeDay` arithmetic, they do not replace it). The lunch gap
// comes straight from `DayResult.lunchGapIndex`.

import ADPCore
import AppKit
import ServiceManagement
import SwiftUI

struct PopoverView: View {

    @EnvironmentObject private var state: AppState

    /// Inline punch-time editor, shown in place of the Pointer button — the
    /// popover is the app's only manual punch path.
    @State private var isEditingPunchTime = false
    @State private var punchTimeText = "HH:MM"
    @FocusState private var timeFieldFocused: Bool

    /// Text buffer for the account-id row: edited freely, committed on submit or
    /// when the field loses focus (never on every keystroke — each commit
    /// triggers a status refresh).
    @State private var associateOIDText = ""
    @FocusState private var associateOIDFocused: Bool

    // MARK: - Inline settings state (absorbed from the former SettingsView)

    /// Window bounds are edited as text (validated) so an invalid range is
    /// rejected instead of silently clamped.
    @State private var windowStart = ""
    @State private var windowEnd = ""
    @State private var showsWindowError = false

    /// Mirror of `SMAppService.mainApp.status` (the system is the source of
    /// truth; nothing is persisted). Refreshed by `syncLaunchAtLogin()`.
    @State private var launchAtLogin = false
    /// Set when `SMAppService.mainApp.register()` throws or needs approval.
    @State private var launchAtLoginError: String?

    /// Punches are open by default (the design shows the day's punches), while
    /// the settings stay collapsed: the popover only grows for the detail the
    /// user asks for.
    @State private var showsPunches = true
    @State private var showsSettings = false

    /// Sparkle-backed updater. Inert in a DEBUG build (no feed, no key), so
    /// previews and dev runs never hit the network. `@ObservedObject`, not
    /// `@StateObject`: the app delegate owns the single instance, the view only
    /// observes it.
    @ObservedObject private var updates = UpdateController.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header

            saveCredentialBanner

            if state.isSessionValid, let day = state.day {
                dayContent(day)
            } else {
                sessionExpiredContent
            }

            divider
            settingsSection
            footer
        }
        .padding(16)
        .frame(width: 340, alignment: .leading)
        .background(Palette.background)
        .preferredColorScheme(.dark)
    }

    /// The design's single separator color, used for every rule in the card.
    private var divider: some View {
        Rectangle()
            .fill(Palette.border)
            .frame(height: 1)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(state.isSessionValid ? Palette.green : Palette.danger)
                .frame(width: 8, height: 8)

            Text(state.isSessionValid ? state.strings.ready : state.strings.sessionExpired)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)

            Spacer(minLength: 4)

            if let lastSyncAt = state.lastSyncAt {
                Text(state.strings.lastSync(
                    DayCore.formatTime(DayCore.minutesSinceMidnight(
                        lastSyncAt,
                        calendar: .current,
                        timeZone: .current
                    ))
                ))
                .font(.system(size: 12))
                .foregroundStyle(Palette.textSecondary)
                .monospacedDigit()
                .lineLimit(1)
                .help(state.strings.lastSyncHelp)
            }

            Button {
                Task { await state.refreshNow() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.textSecondary)
            .help(state.strings.refresh)
            .disabled(state.isRefreshing || state.isPunching)
        }
    }

    // MARK: - Valid session

    private func dayContent(_ day: DayResult) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            heroRow(day)

            if day.count > 0 {
                dayTimeline(day)
            }

            punchesSection(day)

            VStack(spacing: 6) {
                punchSection(day)
                punchStateLine(day)

                if let feedback = state.punchFeedback {
                    Text(feedback)
                        .font(.system(size: 12))
                        .foregroundStyle(
                            state.punchFeedbackIsError ? Palette.danger : Palette.green
                        )
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity)
                }
            }

            if state.debitCreditText != nil {
                divider
                debitCreditRow
            }
        }
    }

    /// Ring on the left, worked figure + target + end of day on the right. The
    /// direction chip that used to live here now sits under the punch button.
    private func heroRow(_ day: DayResult) -> some View {
        HStack(alignment: .center, spacing: 16) {
            ringGauge(day)

            VStack(alignment: .leading, spacing: 4) {
                Text(DayCore.formatDuration(day.worked))
                    .font(.system(size: 22, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)

                Text(state.strings.workedOverTarget(DayCore.formatDuration(day.target)))
                    .font(.system(size: 13))
                    .monospacedDigit()
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)

                if let minutes = DayCore.endOfDayMinutes(day) {
                    Text(state.strings.endOfDay(DayCore.formatTime(minutes)))
                        .font(.system(size: 13))
                        .monospacedDigit()
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 0)
        }
    }

    // MARK: - Ring gauge (worked vs target)

    private static let ringDiameter: CGFloat = 112
    private static let ringStroke: CGFloat = 7

    /// Worked/target ratio as a 112 pt ring, starting at 12 o'clock. `target == 0`
    /// means `remaining` is always 0 (DayCore), so the ring reads as full —
    /// "target reached" from the start.
    ///
    /// The center uses signs instead of captions: "-7h 24m" (still to work) or
    /// "+0h 10m" (over-time, green). No "restant"/"d'avance" label.
    private func ringGauge(_ day: DayResult) -> some View {
        let fraction = DayCore.ringProgress(worked: day.worked, target: day.target, remaining: day.remaining).fraction
        let detail = "\(state.strings.worked) \(DayCore.formatDuration(day.worked)) / "
            + "\(state.strings.target) \(DayCore.formatDuration(day.target))"

        return Ring(
            worked: day.worked,
            target: day.target,
            remaining: day.remaining,
            diameter: Self.ringDiameter,
            lineWidth: Self.ringStroke,
            font: .system(size: 18, weight: .bold),
            labelPadding: 8
        )
        // Recomputed `fraction` on each refresh drives the animation.
        .animation(.easeInOut(duration: 0.4), value: fraction)
        .help(detail)
        .accessibilityLabel(detail)
    }

    // MARK: - Day timeline (first punch → now)

    private static let timelineTrackHeight: CGFloat = 8
    private static let timelineLabelHeight: CGFloat = 14
    /// Reserved width for the lunch / auto-break label so its leading edge can
    /// be clamped without measuring text at runtime.
    private static let timelineLabelWidth: CGFloat = 80

    /// Renders only when punches exist; skips degenerate axes (`end <= start`).
    /// Times are rebuilt from `day.entries` with `DayCore.toMinutes`, so ADPCore
    /// stays untouched.
    @ViewBuilder
    private func dayTimeline(_ day: DayResult) -> some View {
        let times = day.entries.map { DayCore.toMinutes(iso: $0.iso) }
        if let start = times.first {
            let now = DayCore.minutesSinceMidnight(Date())
            let last = times.last ?? start
            let end = max(last, now)
            if end > start {
                timelineTrack(day, times: times, start: start, end: end, now: now)
            }
        }
    }

    private func timelineTrack(
        _ day: DayResult,
        times: [Int],
        start: Int,
        end: Int,
        now: Int
    ) -> some View {
        let segments = timelineSegments(day, times: times, start: start, end: end, now: now)
        let lunchGap = day.lunchGapIndex
        let virtualBreak = virtualBreakRange(day, start: start, end: end)
        let span = Double(max(end - start, 1))

        func fraction(_ t: Int) -> Double {
            min(max(Double(t - start) / span, 0), 1)
        }

        return VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                let width = geo.size.width
                ZStack(alignment: .topLeading) {
                    // Fills the band so the offsets below are stable.
                    Color.clear

                    RoundedRectangle(cornerRadius: 4)
                        .fill(Palette.border)
                        .frame(width: width, height: Self.timelineTrackHeight)

                    ForEach(segments) { segment in
                        if segment.to > segment.from {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(segment.color)
                                .frame(
                                    width: width * CGFloat(segment.to - segment.from),
                                    height: Self.timelineTrackHeight
                                )
                                .offset(x: width * CGFloat(segment.from))
                        }
                    }

                    // Automatic (not punched) lunch break: hatched, so it can
                    // never be mistaken for the orange detected gap.
                    if let virtualBreak {
                        HatchedBlock(color: .indigo)
                            .frame(
                                width: width * CGFloat(virtualBreak.to - virtualBreak.from),
                                height: Self.timelineTrackHeight
                            )
                            .offset(x: width * CGFloat(virtualBreak.from))
                            .help(state.strings.virtualLunch)
                    }
                }
                .frame(width: width, height: Self.timelineTrackHeight, alignment: .topLeading)
            }
            .frame(height: Self.timelineTrackHeight)

            GeometryReader { geo in
                let width = geo.size.width
                ZStack(alignment: .topLeading) {
                    Color.clear

                    Text(DayCore.formatTime(start))

                    if let lunchGap {
                        timelineCaption(
                            DayCore.formatDuration(
                                DayCore.wrapMinutes(times[lunchGap + 1] - times[lunchGap])
                            ),
                            color: Palette.orange
                        )
                        .offset(x: clampedLabelX(width * CGFloat(fraction(times[lunchGap])), width: width))
                    }

                    if let virtualBreak {
                        timelineCaption(
                            state.strings.virtualLunch,
                            color: .indigo
                        )
                        .offset(x: clampedLabelX(
                            width * CGFloat((virtualBreak.from + virtualBreak.to) / 2),
                            width: width
                        ))
                    }

                    Text(DayCore.formatTime(now) + " · " + state.strings.nowMarker)
                        .frame(width: width, alignment: .trailing)
                }
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(Palette.textSecondary)
                .frame(width: width, height: Self.timelineLabelHeight, alignment: .topLeading)
            }
            .frame(height: Self.timelineLabelHeight)
            .accessibilityLabel(state.strings.punches)
        }
    }

    /// One label under the bar: leading-aligned in a fixed slot so its x can be
    /// clamped without measuring it.
    private func timelineCaption(_ text: String, color: Color) -> some View {
        Text(text)
            .lineLimit(1)
            .foregroundStyle(color)
            .frame(width: Self.timelineLabelWidth, alignment: .leading)
    }

    /// Keeps a caption inside the track: its leading edge sits on `x` unless
    /// that would push the label past the right edge.
    private func clampedLabelX(_ x: CGFloat, width: CGFloat) -> CGFloat {
        min(max(x, 0), max(0, width - Self.timelineLabelWidth))
    }

    /// Colored spans of the timeline, as fractions of the whole axis.
    ///
    /// Mirrors `computeDay`: same pair parity, same out→in gap scan, same open
    /// period. Overnight spans (end < start) are skipped, not wrapped — DayCore
    /// splits the day at midnight, so the UI has the same limitation.
    private func timelineSegments(
        _ day: DayResult,
        times: [Int],
        start: Int,
        end: Int,
        now: Int
    ) -> [TimelineSegment] {
        let lunchGap = day.lunchGapIndex
        let span = Double(max(end - start, 1))
        func fraction(_ t: Int) -> Double {
            min(max(Double(t - start) / span, 0), 1)
        }

        var segments: [TimelineSegment] = []

        // Completed in→out pairs (i = 0, 2, 4…): solid blue, i.e. work done.
        for i in stride(from: 0, to: times.count - 1, by: 2) {
            segments.append(TimelineSegment(
                id: segments.count,
                from: fraction(times[i]),
                to: fraction(times[i + 1]),
                color: Palette.blue
            ))
        }

        // Out→in gaps (i = 1, 3, 5…): orange for the detected lunch, neutral
        // gray for any other break.
        for g in stride(from: 1, to: times.count - 1, by: 2) {
            segments.append(TimelineSegment(
                id: segments.count,
                from: fraction(times[g]),
                to: fraction(times[g + 1]),
                color: g == lunchGap ? Palette.orange : Palette.breakGrey
            ))
        }

        // Open period (odd count): last punch → now.
        if day.open, let last = times.last, now > last {
            segments.append(TimelineSegment(
                id: segments.count,
                from: fraction(last),
                to: fraction(now),
                color: Palette.blue
            ))
        }

        return segments
    }

    /// The automatic (never punched) lunch break, anchored at 12:00 and clamped
    /// into the axis. Drawn only when no break was detected and the day either
    /// already deducts the minimum lunch (`lunchAdjust > 0`) or is still expected
    /// to: the morning-anticipation branch of `computeDay` (`open`,
    /// `startedBeforeLunch`, before the window end). Derived from `DayResult` and
    /// the settings only — no day arithmetic is redone here.
    private func virtualBreakRange(_ day: DayResult, start: Int, end: Int) -> VirtualBreak? {
        guard day.lunchDetected == nil, state.settings.lunchMinutes > 0 else { return nil }

        let now = DayCore.minutesSinceMidnight(Date())
        let windowEnd = DayCore.parseHHMM(state.settings.lunchWindowEnd)
        let anticipation = day.open && day.startedBeforeLunch && now < windowEnd
        guard day.lunchAdjust > 0 || anticipation else { return nil }

        let blockStart = 12 * 60
        let blockEnd = blockStart + state.settings.lunchMinutes
        // No overlap with the drawn axis → nothing to show.
        guard blockEnd > start, blockStart < end else { return nil }

        let span = Double(max(end - start, 1))
        let from = min(max(Double(max(blockStart, start) - start) / span, 0), 1)
        let to = min(max(Double(min(blockEnd, end) - start) / span, 0), 1)
        guard to > from else { return nil }
        return VirtualBreak(from: from, to: to)
    }

    // MARK: - Collapsible section header

    /// Full-width clickable header used by both collapsible sections. A plain
    /// `DisclosureGroup` animated the popover resize in a way that made SwiftUI
    /// re-evaluate `minimumScaleFactor` on neighbouring texts (visible rescaling);
    /// a hand-drawn header + `if isExpanded` avoids that layout pass entirely and
    /// lets the whole row, title included, toggle the section.
    private func collapsibleHeader(title: String, isExpanded: Binding<Bool>) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.15)) { isExpanded.wrappedValue.toggle() }
        } label: {
            HStack {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.textSecondary)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Palette.textSecondary)
                    .rotationEffect(.degrees(isExpanded.wrappedValue ? 0 : -90))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Punches (open by default)

    /// Today's punches, expanded by default (the design shows them). Durations
    /// on the trailing edge are display-only: pair duration after a clock-out,
    /// break duration before a clock-in, both rebuilt with the same wrap
    /// arithmetic as `computeDay`.
    private func punchesSection(_ day: DayResult) -> some View {
        let times = day.entries.map { DayCore.toMinutes(iso: $0.iso) }

        return VStack(alignment: .leading, spacing: 0) {
            collapsibleHeader(title: state.strings.punches, isExpanded: $showsPunches)

            if showsPunches {
                VStack(alignment: .leading, spacing: 0) {
                    if day.entries.isEmpty {
                        Text(state.strings.noPunches)
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 6)
                    } else {
                        ForEach(Array(day.entries.enumerated()), id: \.offset) { index, entry in
                            punchRow(index: index, entry: entry, times: times)
                        }
                    }
                }
                .padding(.top, 4)
            }
        }
    }

    private func punchRow(index: Int, entry: DayEntry, times: [Int]) -> some View {
        let isClockIn = index % 2 == 0

        return HStack(spacing: 10) {
            Image(systemName: isClockIn ? "arrow.right" : "arrow.left")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(isClockIn ? Palette.green : Palette.danger)

            Text(entry.time)
                .font(.system(size: 14, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Palette.textPrimary)
                .frame(width: 46, alignment: .leading)

            Text(isClockIn ? state.strings.subIn : state.strings.subOut)
                .font(.system(size: 14))
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)

            Spacer(minLength: 0)

            punchTrailing(index: index, times: times)
        }
        .padding(.vertical, 7)
        // The design separates every row, the first one included.
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Palette.border)
                .frame(height: 1)
        }
    }

    /// Trailing duration of a punch row: the elapsed pair after a clock-out, the
    /// break length before a clock-in (none on the very first row).
    @ViewBuilder
    private func punchTrailing(index: Int, times: [Int]) -> some View {
        if index > 0, index < times.count {
            let delta = DayCore.wrapMinutes(times[index] - times[index - 1])
            Text(DayCore.formatDuration(delta))
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(index % 2 == 1 ? Palette.textSecondary : Palette.orange)
                .lineLimit(1)
        }
    }

    // MARK: - Punch (inline confirmation)

    /// Pointer button, or the inline editor it swaps in. Keeping the editor in
    /// the popover avoids a second window; the punch path itself is untouched
    /// (`state.punch(at:nextAction:)`).
    @ViewBuilder
    private func punchSection(_ day: DayResult) -> some View {
        if isEditingPunchTime {
            inlinePunchEditor(day)
        } else {
            punchButton()
        }
    }

    /// Full-width primary action. 32 pt is the standard macOS control height;
    /// the gradient + inner highlight + soft shadow keep it from reading as a
    /// flat rectangle on the dark card.
    private func punchButton() -> some View {
        Button {
            punchTimeText = DayCore.formatTime(DayCore.minutesSinceMidnight(Date()))
            isEditingPunchTime = true
            // Next run-loop turn: the field only exists once the section swapped.
            DispatchQueue.main.async { timeFieldFocused = true }
        } label: {
            Label(state.isPunching ? state.strings.punching : state.strings.punchIn,
                  systemImage: "clock")
        }
        .buttonStyle(PunchButtonStyle())
        .disabled(state.isPunching)
        .opacity(state.isPunching ? 0.6 : 1)
    }

    /// One-row editor: editable HH:MM, an optional warning glyph, Pointer and a
    /// compact Annuler. Validation is carried by the primary button's enabled
    /// state, so nothing here needs a second or third line.
    ///
    /// The row is only restyled (dark field, palette icons, tinted primary): the
    /// controls themselves are the ones the previous popover used.
    private func inlinePunchEditor(_ day: DayResult) -> some View {
        HStack(spacing: 8) {
            TextField("HH:MM", text: $punchTimeText)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .multilineTextAlignment(.center)
                .foregroundStyle(Palette.textPrimary)
                .frame(width: 80)
                .focused($timeFieldFocused)

            // Fixed-width slot: the warning must appear/disappear without
            // moving the buttons or changing the row height.
            ZStack {
                if isBeforeLastPunch {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(Palette.orange)
                        .help(state.strings.timeBeforeLastWarning)
                }
            }
            .frame(width: 12, height: 12)

            Spacer(minLength: 0)

            Button {
                confirmPunch(day)
            } label: {
                Label(state.isPunching ? state.strings.punching : state.strings.punchIn,
                      systemImage: "clock")
            }
            .buttonStyle(.borderedProminent)
            .tint(Palette.buttonBlue)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(chosenPunchDate == nil || state.isPunching)

            Button {
                isEditingPunchTime = false
                timeFieldFocused = false
            } label: {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.textSecondary)
            .keyboardShortcut(.cancelAction)
            .help(state.strings.cancel)
        }
    }

    /// Strict "HH:MM" → today's local instant.
    private var chosenPunchDate: Date? {
        guard let minutes = DayCore.parseStrictHHMM(punchTimeText) else { return nil }
        return DayCore.composeDate(minutes: minutes, now: Date())
    }

    /// True when the chosen instant precedes the day's last punch.
    private var isBeforeLastPunch: Bool {
        guard let chosen = chosenPunchDate,
              let lastISO = state.day?.entries.last?.iso,
              let last = DayCore.parseISO(lastISO)
        else { return false }
        return chosen < last
    }

    /// Close the editor first, then punch — the popover must be back to its
    /// normal state before `AppState` starts reporting progress/feedback.
    private func confirmPunch(_ day: DayResult) {
        guard let date = chosenPunchDate else { return }
        let nextAction = day.nextAction
        isEditingPunchTime = false
        timeFieldFocused = false
        Task { await state.punch(at: date, nextAction: nextAction) }
    }

    /// Current punch state under the button: "Travail"/"Clocked in" while a
    /// period is open, "Pause"/"Clocked out" otherwise — state, not the
    /// next punch direction.
    private func punchStateLine(_ day: DayResult) -> some View {
        HStack(spacing: 4) {
            Text(day.open ? state.strings.clockedIn : state.strings.clockedOut)
                .fontWeight(.semibold)
                .foregroundStyle(Palette.green)
        }
        .font(.system(size: 12))
        .lineLimit(1)
        .frame(maxWidth: .infinity)
    }

    /// ADP "débit/crédit" balance, only once a valid refresh has reported one.
    @ViewBuilder
    private var debitCreditRow: some View {
        if let balance = state.debitCreditText {
            Text(state.strings.debitCreditLabel + ": " + balance)
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(1)
        }
    }

    // MARK: - Invalid session

    private var sessionExpiredContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(state.lastError ?? state.strings.noSession)
                .font(.system(size: 13))
                .foregroundStyle(Palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                state.presentLogin()
            } label: {
                HStack(spacing: 6) {
                    if state.isLoggingIn {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Palette.textPrimary)
                    }
                    Label(state.strings.connect, systemImage: "person.crop.circle.badge.exclamationmark")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(Palette.buttonBlue)
            .controlSize(.large)
            // Deliberately NOT disabled: while a (possibly headless) flow runs,
            // a click must still reveal the in-progress window — a disabled
            // button would leave the popover looking dead.
            .opacity(state.isLoggingIn ? 0.7 : 1)
        }
    }

    // MARK: - Save-credential offer

    /// Shown once after a successful MANUAL login: the pair was observed on the
    /// page, nothing is stored until the user answers.
    @ViewBuilder
    private var saveCredentialBanner: some View {
        if state.saveCredentialOffer != nil {
            VStack(alignment: .leading, spacing: 8) {
                Text(state.strings.saveOfferTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.textPrimary)

                Text(state.strings.saveOfferBody)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Button {
                        state.saveOfferedCredential()
                    } label: {
                        Text(state.strings.saveYes)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Palette.buttonBlue)
                    .controlSize(.small)

                    Button {
                        state.dismissCredentialOffer()
                    } label: {
                        Text(state.strings.saveNo)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                    .fill(Palette.surfaceRaised)
            )
        }
    }

    // MARK: - Settings (inline, collapsed by default)

    /// Everything the former Settings window offered, folded into the popover.
    /// Bindings go through `$state.settings`, whose `didSet` persists and
    /// recomputes the day, so changes stay live.
    private var settingsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            collapsibleHeader(title: state.strings.settings, isExpanded: $showsSettings)

            if showsSettings {
                VStack(alignment: .leading, spacing: 10) {
                    targetRow
                    lunchMinutesRow
                    windowRow

                    if showsWindowError {
                        Text(state.strings.invalidWindow)
                            .font(.caption)
                            .foregroundStyle(Palette.danger)
                    }

                    langRow

                    toggleRow(state.strings.notifyLabel,
                              isOn: $state.settings.notifyEnabled)

                    launchAtLoginRow
                    associateOIDRow
                    credentialRows
                    sessionActionsRow
                    updateRow
                    versionRow
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
            }
        }
        .onAppear {
            syncWindowFields()
            syncLaunchAtLogin()
        }
        .onChange(of: windowStart) { _, _ in validateWindow(showError: false) }
        .onChange(of: windowEnd) { _, _ in validateWindow(showError: false) }
        .onChange(of: state.settings.lunchWindowStart) { _, _ in syncWindowFields() }
        .onChange(of: state.settings.lunchWindowEnd) { _, _ in syncWindowFields() }
    }

    /// System Settings-style row: caption label pinned to the leading edge,
    /// switch pinned to the trailing edge of the same full-width row.
    /// Disabling dims the whole row: a bright label next to a greyed switch
    /// reads as a broken control.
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

    /// Input-only row: the steppers are the single place the value is shown,
    /// the caption just names the setting (no duplicated readout line).
    private var targetRow: some View {
        HStack(spacing: 8) {
            Text(state.strings.targetLabel)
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

    private var windowRow: some View {
        HStack(spacing: 6) {
            Text(state.strings.windowLabel)
                .font(.caption)
                .foregroundStyle(Palette.textSecondary)

            Spacer(minLength: 4)

            TextField("", text: $windowStart)
                .textFieldStyle(.roundedBorder)
                .font(.system(.caption, design: .monospaced))
                .multilineTextAlignment(.center)
                .foregroundStyle(Palette.textPrimary)
                .frame(width: 52)
                .onSubmit { validateWindow(showError: true) }

            Text("–")
                .font(.caption)
                .foregroundStyle(Palette.textSecondary)

            TextField("", text: $windowEnd)
                .textFieldStyle(.roundedBorder)
                .font(.system(.caption, design: .monospaced))
                .multilineTextAlignment(.center)
                .foregroundStyle(Palette.textPrimary)
                .frame(width: 52)
                .onSubmit { validateWindow(showError: true) }
        }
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

    /// The `associateoid` every ADP call is built with. Filled by the `/self`
    /// lookup after a sign-in, editable by hand (a stored value always wins over
    /// `/self`), and cleared back to auto-fill by emptying the field.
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

    /// Commits the buffer; an unchanged value is a no-op (a commit refreshes).
    private func commitAssociateOID() {
        let trimmed = associateOIDText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != state.associateOID else {
            associateOIDText = trimmed
            return
        }
        state.setAssociateOID(trimmed)
    }

    // MARK: - Saved credentials (zero-input auto sign-in)

    /// Auto sign-in always needs a stored pair, so the first toggle is disabled
    /// (with an explanation) until one exists; headless only makes sense once
    /// auto sign-in is on. The trailing credential/logout buttons live in
    /// `sessionActionsRow`, on a single line shared with the log-out action.
    private var credentialRows: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Row + its explanation/action stay tight; the setting rows
            // themselves use the same 10 pt rhythm as the rest of the section.
            VStack(alignment: .leading, spacing: 4) {
                toggleRow(state.strings.autoLogin,
                          isOn: Binding(
                              get: { state.settings.autoLoginEnabled },
                              set: { enabled in
                                  state.settings.autoLoginEnabled = enabled
                                  // Headless is a sub-option of auto sign-in: turning
                                  // the parent off must not leave it armed, or the
                                  // next enable would silently start invisible
                                  // login attempts.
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

    /// Single trailing action row for the credential section: "Forget saved
    /// credentials" (destructive, danger tint) and "Log out" (neutral — the
    /// stored pair survives) share one line. Each button only appears when it
    /// applies; the row renders nothing when neither does.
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

    /// One compact row before the version stamp: caption on the left, the
    /// check button on the right (same quiet style as the other settings
    /// actions), and a single status line underneath. Sparkle owns the dialogs
    /// — nothing here opens a window of its own.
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

    /// Status line under the button: the controller exposes a case, the text
    /// comes from `Strings` only.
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

    /// "14:05" when the check happened today, "01/12" otherwise: the row must
    /// stay one line in a 308 pt card.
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

    /// Small, non-interactive build stamp at the end of the settings section, so
    /// a deployed app can be identified at a glance.
    private var versionRow: some View {
        Text(state.strings.versionLabel(Self.appVersion))
            .font(.system(size: 10))
            .foregroundStyle(Palette.textSecondary.opacity(0.8))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 2)
            .accessibilityLabel(state.strings.versionLabel(Self.appVersion))
    }

    /// "1.0 (3)" from the bundle, or "dev" when running outside one
    /// (previews / bare `swift run` binary).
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

    /// `SMAppService.mainApp` only works for a bundled app: `swift run` must not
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

    // MARK: - Window validation

    private func syncWindowFields() {
        windowStart = state.settings.lunchWindowStart
        windowEnd = state.settings.lunchWindowEnd
    }

    /// Persists only a valid, strictly increasing window. `showError` is true on
    /// submit (explicit rejection); typing stays silent until the text parses.
    private func validateWindow(showError: Bool) {
        guard let window = DayCore.lunchWindow(start: windowStart, end: windowEnd) else {
            if showError { showsWindowError = true }
            return
        }

        showsWindowError = false
        // `AppState.settings.didSet` already skips unchanged values.
        state.settings.lunchWindowStart = window.start
        state.settings.lunchWindowEnd = window.end
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 12) {
            Spacer()

            Button {
                openADP()
            } label: {
                Text(state.strings.openAdp)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.link)
            }
            .buttonStyle(.plain)
            .help(state.strings.openAdp)

            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "power")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Palette.textSecondary)
            }
            .buttonStyle(.plain)
            .help(state.strings.quit)
        }
    }

    /// Same landing page the extension uses (mon.adp.com redbox).
    private func openADP() {
        guard let url = URL(string: AdpClient.referer) else { return }
        NSWorkspace.shared.open(url)
    }
}

// MARK: - Button visuals

/// Primary punch action: standard macOS control height, continuous corners, a
/// subtle top highlight and a soft shadow so it reads as a real push button on
/// the always-dark card.
private struct PunchButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 32)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                        .fill(Palette.buttonBlue)
                    RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color.white.opacity(0.18), .clear],
                                startPoint: .top,
                                endPoint: .center
                            )
                        )
                    RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                }
                .compositingGroup()
                .shadow(color: .black.opacity(0.35), radius: 4, x: 0, y: 2)
            )
            .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .opacity(configuration.isPressed ? 0.88 : 1)
            .brightness(configuration.isPressed ? -0.05 : 0)
    }
}

/// Bespoke settings action: a quiet tinted surface with a hairline border that
/// presses in place. The stock bordered style picks system colors, which do
/// not belong on the popover's always-dark palette.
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

/// One colored span of the day timeline, expressed as fractions (0…1) of the
/// whole time axis so the view stays resolution-independent.
private struct TimelineSegment: Identifiable {
    let id: Int
    let from: Double
    let to: Double
    let color: Color
}

/// The automatic lunch break, as fractions (0…1) of the time axis.
private struct VirtualBreak {
    let from: Double
    let to: Double
}

/// Diagonal stripes on a light tint: visually distinct from the solid orange
/// gap used for a punched lunch break.
private struct HatchedBlock: View {
    let color: Color

    var body: some View {
        Canvas { context, size in
            var stripes = Path()
            let step: CGFloat = 4
            var x = -size.height
            while x < size.width + size.height {
                stripes.move(to: CGPoint(x: x, y: size.height))
                stripes.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += step
            }
            context.stroke(stripes, with: .color(color.opacity(0.85)), lineWidth: 1.5)
        }
        .background(color.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(color.opacity(0.7), lineWidth: 1)
        )
    }
}

// MARK: - Previews

#Preview("Signed out") { PopoverView().environmentObject(previewState(valid: false)) }
#Preview("Clocked in") { PopoverView().environmentObject(previewState(punchesAgo: [180])) }
#Preview("After lunch") { PopoverView().environmentObject(previewState(punchesAgo: [300, 120, 60])) }

/// Fake state for previews: punches given as minutes before now. The ephemeral
/// session carries no ADP cookie, so a click in a live preview cannot punch.
@MainActor func previewState(punchesAgo: [Int] = [], valid: Bool = true) -> AppState {
    let state = AppState(client: AdpClient(session: URLSession(configuration: .ephemeral)))
    let entries = punchesAgo.sorted(by: >).map {
        ClockEntry(entryDateTime: DayCore.localISO(
            date: Date().addingTimeInterval(-Double($0) * 60), calendar: .current, timeZone: .current))
    }
    state.status = StatusResult(entries: entries, valid: valid, httpStatus: valid ? 200 : 401)
    state.day = valid ? DayCore.computeDay(entries: entries, now: Date(), settings: state.settings.daySettings) : nil
    return state
}
