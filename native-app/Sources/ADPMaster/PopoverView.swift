// PopoverView.swift — the menu-bar popover (fixed 340 pt wide).
//
// Visual language comes from docs/designs/punch-assist-revised-popover.html
// ("Punch Assist – revised popover"): an always-dark card on the fixed palette
// below, a 112 pt ring hero, a thin day timeline, the day's punches (open by
// default), a full-width primary punch button with the next direction under it,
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
// recomputed here beyond the lunch-gap identification and the per-row durations
// the timeline needs (those helpers mirror `DayCore.computeDay` arithmetic, they
// do not replace it).

import ADPCore
import AppKit
import ServiceManagement
import SwiftUI

struct PopoverView: View {

    @EnvironmentObject private var state: AppState

    /// Inline punch-time editor, shown in place of the Pointer button. The
    /// separate confirmation window is still used by the widget's deep link;
    /// this popover keeps everything in place.
    @State private var isEditingPunchTime = false
    @State private var punchTimeText = "HH:MM"
    @FocusState private var timeFieldFocused: Bool

    // MARK: - Inline settings state (absorbed from the former SettingsView)

    /// Window bounds are edited as text (validated) so an invalid range is
    /// rejected instead of silently clamped.
    @State private var windowStart = ""
    @State private var windowEnd = ""
    @State private var showsWindowError = false

    /// Set when `SMAppService.mainApp.register()` throws or needs approval.
    @State private var launchAtLoginError: String?

    /// Punches are open by default (the design shows the day's punches), while
    /// the settings stay collapsed: the popover only grows for the detail the
    /// user asks for.
    @State private var showsPunches = true
    @State private var showsSettings = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header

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
        .background(PopoverPalette.background)
        .preferredColorScheme(.dark)
        .onAppear {
            // Bootstraps the app if the launch notification was missed, and
            // refreshes whenever the popover is opened.
            state.start()
            Task { await state.refreshStatus() }
        }
    }

    /// The design's single separator color, used for every rule in the card.
    private var divider: some View {
        Rectangle()
            .fill(PopoverPalette.border)
            .frame(height: 1)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(state.isSessionValid ? PopoverPalette.green : PopoverPalette.danger)
                .frame(width: 8, height: 8)

            Text(state.isSessionValid ? state.strings.ready : state.strings.sessionExpired)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(PopoverPalette.textPrimary)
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
                .foregroundStyle(PopoverPalette.textSecondary)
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
            .foregroundStyle(PopoverPalette.textSecondary)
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
                nextPunchLine(day)

                if let feedback = state.punchFeedback {
                    Text(feedback)
                        .font(.system(size: 12))
                        .foregroundStyle(
                            state.punchFeedbackIsError ? PopoverPalette.danger : PopoverPalette.green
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
                    .foregroundStyle(PopoverPalette.textPrimary)
                    .lineLimit(1)

                Text(state.strings.workedOverTarget(DayCore.formatDuration(day.target)))
                    .font(.system(size: 13))
                    .monospacedDigit()
                    .foregroundStyle(PopoverPalette.textSecondary)
                    .lineLimit(1)

                if let minutes = endOfDayMinutes(day) {
                    Text(state.strings.endOfDay(DayCore.formatTime(minutes)))
                        .font(.system(size: 13))
                        .monospacedDigit()
                        .foregroundStyle(PopoverPalette.textSecondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 0)
        }
    }

    /// The time the hero column advertises as "end of day": the actionable
    /// suggestion while the day is still open and short of its target, otherwise
    /// the last punch. nil when there is nothing to show (no punch, no
    /// suggestion).
    private func endOfDayMinutes(_ day: DayResult) -> Int? {
        if day.open, day.remaining > 0, let suggested = day.suggestedClockOut {
            return suggested
        }
        return day.entries.last.map { DayCore.toMinutes(iso: $0.iso) }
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
        let raw = Double(day.worked) / Double(max(day.target, 1))
        let fraction = CGFloat(day.target == 0 ? 1 : min(max(raw, 0), 1))
        let done = day.remaining <= 0
        let figure = done
            ? "+" + DayCore.formatDuration(day.worked - day.target)
            : "-" + DayCore.formatDuration(day.remaining)
        let detail = "\(state.strings.worked) \(DayCore.formatDuration(day.worked)) / "
            + "\(state.strings.target) \(DayCore.formatDuration(day.target))"

        return ZStack {
            Circle()
                .stroke(PopoverPalette.border, lineWidth: Self.ringStroke)

            Circle()
                .trim(from: 0, to: fraction)
                .stroke(
                    done ? PopoverPalette.green : PopoverPalette.blue,
                    style: StrokeStyle(lineWidth: Self.ringStroke, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))

            Text(figure)
                .font(.system(size: 18, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(done ? PopoverPalette.green : PopoverPalette.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .padding(.horizontal, 8)
        }
        .frame(width: Self.ringDiameter, height: Self.ringDiameter)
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
            let now = DayCore.minutesSinceMidnight(state.currentDate())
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
        let lunchGap = lunchGapIndex(times: times, detected: day.lunchDetected)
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
                        .fill(PopoverPalette.border)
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
                            color: PopoverPalette.orange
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
                .foregroundStyle(PopoverPalette.textSecondary)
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
        let lunchGap = lunchGapIndex(times: times, detected: day.lunchDetected)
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
                color: PopoverPalette.blue
            ))
        }

        // Out→in gaps (i = 1, 3, 5…): orange for the detected lunch, neutral
        // gray for any other break.
        for g in stride(from: 1, to: times.count - 1, by: 2) {
            segments.append(TimelineSegment(
                id: segments.count,
                from: fraction(times[g]),
                to: fraction(times[g + 1]),
                color: g == lunchGap ? PopoverPalette.orange : PopoverPalette.breakGrey
            ))
        }

        // Open period (odd count): last punch → now.
        if day.open, let last = times.last, now > last {
            segments.append(TimelineSegment(
                id: segments.count,
                from: fraction(last),
                to: fraction(now),
                color: PopoverPalette.blue
            ))
        }

        return segments
    }

    /// Index (in `times`) of the out→in gap DayCore kept as lunch: the longest
    /// gap whose start **or** end falls inside the lunch window. Same arithmetic
    /// as `computeDay`; the result is only cross-checked against
    /// `day.lunchDetected` so the UI can never invent a lunch.
    private func lunchGapIndex(times: [Int], detected: Int?) -> Int? {
        guard let detected, times.count >= 3 else { return nil }
        let windowStart = DayCore.parseHHMM(state.settings.lunchWindowStart)
        let windowEnd = DayCore.parseHHMM(state.settings.lunchWindowEnd)

        var best: (index: Int, duration: Int)?
        for g in stride(from: 1, to: times.count - 1, by: 2) {
            let gapStart = times[g]
            let gapEnd = times[g + 1]
            let duration = DayCore.wrapMinutes(gapEnd - gapStart)
            let touches = (gapStart >= windowStart && gapStart <= windowEnd)
                || (gapEnd >= windowStart && gapEnd <= windowEnd)
            guard touches else { continue }
            if let current = best {
                if duration > current.duration { best = (g, duration) }
            } else {
                best = (g, duration)
            }
        }

        guard let best, best.duration == detected else { return nil }
        return best.index
    }

    /// The automatic (never punched) lunch break, anchored at 12:00 and clamped
    /// into the axis. Drawn only when no break was detected and the day either
    /// already deducts the minimum lunch (`lunchAdjust > 0`) or is still expected
    /// to: the morning-anticipation branch of `computeDay` (`open`,
    /// `startedBeforeLunch`, before the window end). Derived from `DayResult` and
    /// the settings only — no day arithmetic is redone here.
    private func virtualBreakRange(_ day: DayResult, start: Int, end: Int) -> VirtualBreak? {
        guard day.lunchDetected == nil, state.settings.lunchMinutes > 0 else { return nil }

        let now = DayCore.minutesSinceMidnight(state.currentDate())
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
                    .foregroundStyle(PopoverPalette.textSecondary)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(PopoverPalette.textSecondary)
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
    /// arithmetic as `computeDay` (see `lunchGapIndex`).
    private func punchesSection(_ day: DayResult) -> some View {
        let times = day.entries.map { DayCore.toMinutes(iso: $0.iso) }

        return VStack(alignment: .leading, spacing: 0) {
            collapsibleHeader(title: state.strings.punches, isExpanded: $showsPunches)

            if showsPunches {
                VStack(alignment: .leading, spacing: 0) {
                    if day.entries.isEmpty {
                        Text(state.strings.noPunches)
                            .font(.system(size: 12))
                            .foregroundStyle(PopoverPalette.textSecondary)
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
                .foregroundStyle(isClockIn ? PopoverPalette.green : PopoverPalette.danger)

            Text(entry.time)
                .font(.system(size: 14, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(PopoverPalette.textPrimary)
                .frame(width: 46, alignment: .leading)

            Text(isClockIn ? state.strings.subIn : state.strings.subOut)
                .font(.system(size: 14))
                .foregroundStyle(PopoverPalette.textPrimary)
                .lineLimit(1)

            Spacer(minLength: 0)

            punchTrailing(index: index, times: times)
        }
        .padding(.vertical, 7)
        // The design separates every row, the first one included.
        .overlay(alignment: .top) {
            Rectangle()
                .fill(PopoverPalette.border)
                .frame(height: 1)
        }
    }

    /// Trailing duration of a punch row: the elapsed pair after a clock-out, the
    /// break length before a clock-in (none on the very first row).
    @ViewBuilder
    private func punchTrailing(index: Int, times: [Int]) -> some View {
        if index > 0, index < times.count {
            let delta = DayCore.wrapMinutes(times[index] - times[index - 1])
            if index % 2 == 1 {
                Text(DayCore.formatDuration(delta))
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(PopoverPalette.textSecondary)
                    .lineLimit(1)
            } else {
                Text(DayCore.formatDuration(delta))
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(PopoverPalette.orange)
                    .lineLimit(1)
            }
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

    /// Full-width primary action, drawn by hand so it matches the design (44 pt,
    /// 10 pt radius, #2f6fed). Clicking it opens the inline editor with the
    /// current local time.
    private func punchButton() -> some View {
        Button {
            punchTimeText = DayCore.formatTime(DayCore.minutesSinceMidnight(state.currentDate()))
            isEditingPunchTime = true
            // Next run-loop turn: the field only exists once the section swapped.
            DispatchQueue.main.async { timeFieldFocused = true }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "clock")
                    .font(.system(size: 16, weight: .semibold))
                Text(state.isPunching ? state.strings.punching : state.strings.punchIn)
                    .font(.system(size: 15, weight: .semibold))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(PopoverPalette.buttonBlue)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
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
                .foregroundStyle(PopoverPalette.textPrimary)
                .frame(width: 80)
                .focused($timeFieldFocused)

            // Fixed-width slot: the warning must appear/disappear without
            // moving the buttons or changing the row height.
            ZStack {
                if isBeforeLastPunch {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(PopoverPalette.orange)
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
            .tint(PopoverPalette.buttonBlue)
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
            .foregroundStyle(PopoverPalette.textSecondary)
            .keyboardShortcut(.cancelAction)
            .help(state.strings.cancel)
        }
    }

    /// Strict "HH:MM" → today's local instant (same composition as the window).
    private var chosenPunchDate: Date? {
        guard let minutes = AppSettings.parseHHMM(punchTimeText) else { return nil }
        return PunchConfirmController.composeDate(minutes: minutes, now: state.currentDate())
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

    /// "Prochain pointage : Entrée" under the button — the direction chip that
    /// used to sit in the header, now centered and colored.
    private func nextPunchLine(_ day: DayResult) -> some View {
        HStack(spacing: 4) {
            Text(state.strings.nextPunchLabel)
                .foregroundStyle(PopoverPalette.textSecondary)

            Text(day.nextAction == "out" ? state.strings.subOut : state.strings.subIn)
                .fontWeight(.semibold)
                .foregroundStyle(PopoverPalette.green)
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
                .foregroundStyle(PopoverPalette.textSecondary)
                .lineLimit(1)
        }
    }

    // MARK: - Invalid session

    private var sessionExpiredContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(state.lastError ?? state.strings.noSession)
                .font(.system(size: 13))
                .foregroundStyle(PopoverPalette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                state.presentLogin()
            } label: {
                Label(state.strings.connect, systemImage: "person.crop.circle.badge.exclamationmark")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(PopoverPalette.buttonBlue)
            .controlSize(.large)
            .disabled(state.isLoggingIn)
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
                VStack(alignment: .leading, spacing: 9) {
                    targetRow
                    lunchMinutesRow
                    windowRow

                    if showsWindowError {
                        Text(state.strings.invalidWindow)
                            .font(.caption)
                            .foregroundStyle(PopoverPalette.danger)
                    }

                    langRow

                    VStack(alignment: .leading, spacing: 4) {
                        Toggle(state.strings.notifyLabel, isOn: $state.settings.notifyEnabled)
                        Toggle(state.strings.lunchReminderLabel,
                               isOn: $state.settings.lunchReminderEnabled)
                    }
                    .font(.caption)
                    .toggleStyle(.switch)
                    .controlSize(.mini)

                    launchAtLoginRow
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
                .tint(PopoverPalette.buttonBlue)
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

    private var targetRow: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(state.strings.targetLabel)
                    .font(.caption)
                    .foregroundStyle(PopoverPalette.textSecondary)
                Spacer(minLength: 4)
                Text(state.settings.targetDisplay)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(PopoverPalette.textSecondary)
            }

            HStack(spacing: 10) {
                Stepper(value: $state.settings.targetHours, in: 0...23) {
                    Text("\(state.settings.targetHours) h")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(PopoverPalette.textPrimary)
                }
                Stepper(value: $state.settings.targetMinutes, in: 0...59) {
                    Text("\(state.settings.targetMinutes) \(state.strings.minutesShort)")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(PopoverPalette.textPrimary)
                }
            }
            .controlSize(.small)
        }
    }

    private var lunchMinutesRow: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(state.strings.lunchLabel)
                    .font(.caption)
                    .foregroundStyle(PopoverPalette.textSecondary)
                Spacer(minLength: 4)
                Text(DayCore.formatDuration(state.settings.lunchMinutes))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(PopoverPalette.textSecondary)
            }

            Stepper(value: $state.settings.lunchMinutes, in: 0...180, step: 5) {
                Text("\(state.settings.lunchMinutes) \(state.strings.minutesShort)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(PopoverPalette.textPrimary)
            }
            .controlSize(.small)
        }
    }

    private var windowRow: some View {
        HStack(spacing: 6) {
            Text(state.strings.windowLabel)
                .font(.caption)
                .foregroundStyle(PopoverPalette.textSecondary)

            Spacer(minLength: 4)

            TextField("", text: $windowStart)
                .textFieldStyle(.roundedBorder)
                .font(.system(.caption, design: .monospaced))
                .multilineTextAlignment(.center)
                .foregroundStyle(PopoverPalette.textPrimary)
                .frame(width: 52)
                .onSubmit { validateWindow(showError: true) }

            Text("–")
                .font(.caption)
                .foregroundStyle(PopoverPalette.textSecondary)

            TextField("", text: $windowEnd)
                .textFieldStyle(.roundedBorder)
                .font(.system(.caption, design: .monospaced))
                .multilineTextAlignment(.center)
                .foregroundStyle(PopoverPalette.textPrimary)
                .frame(width: 52)
                .onSubmit { validateWindow(showError: true) }
        }
    }

    private var langRow: some View {
        HStack(spacing: 6) {
            Text(state.strings.langLabel)
                .font(.caption)
                .foregroundStyle(PopoverPalette.textSecondary)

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
        VStack(alignment: .leading, spacing: 3) {
            Toggle(state.strings.launchAtLoginLabel, isOn: launchAtLoginBinding)
                .font(.caption)
                .foregroundStyle(PopoverPalette.textSecondary)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .disabled(!isBundledApp)

            if !isBundledApp {
                Text(state.strings.launchAtLoginNote)
                    .font(.caption2)
                    .foregroundStyle(PopoverPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let launchAtLoginError {
                Text(launchAtLoginError)
                    .font(.caption2)
                    .foregroundStyle(PopoverPalette.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Launch at login

    /// `SMAppService.mainApp` only works for a bundled app: `swift run` must not
    /// pretend it can add a login item.
    private var isBundledApp: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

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

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 12) {
            Spacer()

            Button {
                openADP()
            } label: {
                Text(state.strings.openAdp)
                    .font(.system(size: 13))
                    .foregroundStyle(PopoverPalette.link)
            }
            .buttonStyle(.plain)
            .help(state.strings.openAdp)

            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "power")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(PopoverPalette.textSecondary)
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

// MARK: - Fixed palette (docs/designs/punch-assist-revised-popover.html)

/// The mockup's colors, independent of the system appearance: the popover is
/// always dark, so nothing here reads a semantic system color.
private enum PopoverPalette {
    /// The popover card itself (the mockup's #0d0d0f is only the canvas).
    static let background = Color(hex: 0x1D1D20)
    /// Dividers, row separators, timeline track.
    static let border = Color(hex: 0x2C2C30)
    static let textPrimary = Color(hex: 0xF2F2F4)
    static let textSecondary = Color(hex: 0xA9A9B2)
    /// Ring arc and worked segments.
    static let blue = Color(hex: 0x4F9BFF)
    /// Primary button fill.
    static let buttonBlue = Color(hex: 0x2F6FED)
    /// Footer link.
    static let link = Color(hex: 0x6EA8FF)
    static let green = Color(hex: 0x34C759)
    static let orange = Color(hex: 0xF5A524)
    /// Clock-out arrow, error text, expired dot.
    static let danger = Color(hex: 0xFF8A7A)
    /// Non-lunch break segment in the timeline.
    static let breakGrey = Color(hex: 0x35353A)
}

private extension Color {
    /// 0xRRGGBB → sRGB color.
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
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
