// PopoverView.swift — the menu-bar popover (fixed ~330 pt wide).
//
// Visual language is shared with the WidgetKit extension (see
// Sources/ADPMasterWidget/ADPMasterWidget.swift): hourglass label row with a
// direction chip, hero figure that turns green and shows the over-time once the
// day is complete, a 6 pt progress bar, an info row pairing worked/target with
// the last punch, and a full-width primary `clock.arrow.circlepath` button.
//
// Order: status line, remaining header + figure, progress bar, info row, day
// timeline, suggested punch-out, punch button, today's punches, lunch line,
// footer.
// All text comes from `state.strings` (FR default, EN toggle in Settings).
//
// The visualizations are pure derived views of the same `DayResult`: no rule is
// recomputed here beyond the lunch-gap identification the timeline needs (that
// helper mirrors `DayCore.computeDay` arithmetic, it does not replace it).

import ADPCore
import AppKit
import SwiftUI

struct PopoverView: View {

    @EnvironmentObject private var state: AppState

    /// Inline punch-time editor, shown in place of the Pointer button. The
    /// separate confirmation window is still used by the widget's deep link;
    /// this popover keeps everything in place.
    @State private var isEditingPunchTime = false
    @State private var punchTimeText = "HH:MM"
    @FocusState private var timeFieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            if state.isSessionValid, let day = state.day {
                dayContent(day)
            } else {
                sessionExpiredContent
            }

            Divider()
            footer
        }
        .padding(14)
        .frame(width: 330, alignment: .leading)
        .onAppear {
            // Bootstraps the app if the launch notification was missed, and
            // refreshes whenever the popover is opened.
            state.start()
            Task { await state.refreshStatus() }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(state.isSessionValid ? Color.green : Color.red)
                .frame(width: 8, height: 8)

            Text(state.isSessionValid ? state.strings.ready : state.strings.sessionExpired)
                .font(.subheadline.weight(.medium))

            Spacer()

            if let lastSyncAt = state.lastSyncAt {
                Text(state.strings.lastSync(
                    DayCore.formatTime(DayCore.minutesSinceMidnight(
                        lastSyncAt,
                        calendar: .current,
                        timeZone: .current
                    ))
                ))
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .help(state.strings.lastSyncHelp)
            }

            Button {
                Task { await state.refreshNow() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.plain)
            .help(state.strings.refresh)
            .disabled(state.isRefreshing || state.isPunching)
        }
    }

    // MARK: - Valid session

    private func dayContent(_ day: DayResult) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            remainingHeader(day)
            remainingFigure(day)
            progressBar(day)
            infoRow(day)

            if day.count > 0 {
                dayTimeline(day)
            }

            if day.open, day.remaining > 0, let suggested = day.suggestedClockOut {
                Text(state.strings.suggestLine(DayCore.formatTime(suggested)))
                    .font(.callout)
            }

            punchSection(day)

            if let feedback = state.punchFeedback {
                Text(feedback)
                    .font(.caption)
                    .foregroundStyle(state.punchFeedbackIsError ? Color.red : Color.green)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            punchesSection(day)
            lunchSection(day)
        }
    }

    /// "Restant" (hourglass) on the left, next-punch direction chip on the right —
    /// the same header the widget's medium family uses. Once the target is
    /// reached the label switches to over-time ("Heures sup."). The chip only
    /// makes sense for a live session, so it is hidden otherwise.
    @ViewBuilder
    private func remainingHeader(_ day: DayResult) -> some View {
        HStack(spacing: 6) {
            Label(
                day.remaining <= 0 ? state.strings.overtimeLabel : state.strings.remaining,
                systemImage: day.remaining <= 0 ? "clock.badge.checkmark" : "hourglass"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)

            Spacer(minLength: 4)

            if state.isSessionValid {
                HStack(spacing: 3) {
                    Image(systemName: directionSymbol(day))
                        .font(.system(size: 10, weight: .semibold))
                    Text(directionLabel(day))
                        .font(.caption2)
                        .lineLimit(1)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(.quaternary))
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// Remaining time as the hero figure, or the over-time ("+0h 12m") once the
    /// target is reached; green then, as a positive "done" cue (same rule as the
    /// widget).
    private func remainingFigure(_ day: DayResult) -> some View {
        let done = day.remaining <= 0
        let text = done
            ? "+" + DayCore.formatDuration(max(0, day.worked - day.target))
            : DayCore.formatDuration(day.remaining)
        return Text(text)
            .font(.system(size: 30, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(done ? Color.green : Color.primary)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }

    /// "Travaillé 4h 12m / cible 7h 24m" on the left, last punch time on the
    /// right (nothing on the right when the day has no punch yet).
    private func infoRow(_ day: DayResult) -> some View {
        let lastPunch = day.entries.last
            .map { DayCore.formatTime(DayCore.toMinutes(iso: $0.iso)) }
        return HStack(spacing: 6) {
            Text(state.strings.workedTarget(
                worked: DayCore.formatDuration(day.worked),
                target: DayCore.formatDuration(day.target)
            ))
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.75)

            Spacer(minLength: 4)

            if let lastPunch {
                Text("→ \(lastPunch)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityLabel(state.strings.punchRow(
                        time: lastPunch,
                        isClockIn: (day.entries.count - 1) % 2 == 0
                    ))
            }
        }
    }

    // MARK: - Progress bar (worked vs target)

    /// Worked/target ratio as a 6 pt bar (same height as the widget's).
    /// `target == 0` means `remaining` is always 0 (DayCore), so the bar reads as
    /// full — "target reached" from the start.
    private func progressBar(_ day: DayResult) -> some View {
        let raw = Double(day.worked) / Double(max(day.target, 1))
        let fraction = day.target == 0 ? 1 : min(max(raw, 0), 1)
        let done = day.remaining <= 0
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.secondary.opacity(0.15))

                RoundedRectangle(cornerRadius: 3)
                    .fill(done ? Color.green : Color.blue)
                    .frame(width: geo.size.width * fraction)

                // 2 pt tick at 100 %: "cible atteinte" / target reached.
                Rectangle()
                    .fill(Color.secondary)
                    .frame(width: 2)
                    .offset(x: max(0, geo.size.width - 2))
            }
        }
        .frame(height: 6)
        // Recomputed `fraction` on each refresh drives the animation.
        .animation(.easeInOut(duration: 0.4), value: fraction)
        .help("\(state.strings.worked) \(DayCore.formatDuration(day.worked)) / "
              + "\(state.strings.target) \(DayCore.formatDuration(day.target))")
        .accessibilityLabel("\(state.strings.worked) \(DayCore.formatDuration(day.worked)) / "
                            + "\(state.strings.target) \(DayCore.formatDuration(day.target))")
    }

    // MARK: - Day timeline (first punch → end of track)

    private static let timelineTrackHeight: CGFloat = 14
    private static let timelineFlagHeight: CGFloat = 10

    /// Renders only when punches exist; skips degenerate axes (`end <= start`).
    /// Times are rebuilt from `day.entries` with `DayCore.toMinutes`, so ADPCore
    /// stays untouched.
    @ViewBuilder
    private func dayTimeline(_ day: DayResult) -> some View {
        let times = day.entries.map { DayCore.toMinutes(iso: $0.iso) }
        if let start = times.first {
            let now = DayCore.minutesSinceMidnight(Date())
            let last = times.last ?? start
            let suggested = day.suggestedClockOut ?? 0
            // Include the suggestion so its flag is always inside the axis.
            let end = max(max(last, now), suggested)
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
        // Flag only while the suggestion is actionable (same guard as the text line).
        let flag = (day.open && day.remaining > 0) ? day.suggestedClockOut : nil

        func fraction(_ t: Int) -> Double {
            let span = Double(max(end - start, 1))
            let raw = Double(t - start) / span
            // Clamp: a now-cursor or suggestion past `end` would overflow the track.
            return min(max(raw, 0), 1)
        }

        return VStack(alignment: .leading, spacing: 2) {
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    if let flag {
                        Image(systemName: "flag.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(Color.secondary)
                            .offset(x: max(0, geo.size.width * fraction(flag) - 4))
                    }

                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color.secondary.opacity(0.12))

                        ForEach(segments) { segment in
                            if segment.to > segment.from {
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(segment.color)
                                    .frame(
                                        width: geo.size.width * (segment.to - segment.from),
                                        height: Self.timelineTrackHeight
                                    )
                                    .offset(x: geo.size.width * segment.from)
                            }
                        }

                        // "Now" cursor.
                        if now >= start, now <= end {
                            Rectangle()
                                .fill(Color.secondary)
                                .frame(width: 1.5, height: Self.timelineTrackHeight)
                                .offset(x: geo.size.width * fraction(now) - 0.75)
                        }
                    }
                    .frame(height: Self.timelineTrackHeight)
                    .offset(y: Self.timelineFlagHeight)
                }
            }
            .frame(height: Self.timelineFlagHeight + Self.timelineTrackHeight)
            .help(flag.map { state.strings.suggestLine(DayCore.formatTime($0)) }
                  ?? state.strings.punches)
            .accessibilityLabel(state.strings.punches)

            HStack {
                Text(DayCore.formatTime(start))
                Spacer()
                Text(DayCore.formatTime(end))
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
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
                color: .blue
            ))
        }

        // Out→in gaps (i = 1, 3, 5…): orange for the detected lunch, neutral
        // gray for any other break.
        for g in stride(from: 1, to: times.count - 1, by: 2) {
            segments.append(TimelineSegment(
                id: segments.count,
                from: fraction(times[g]),
                to: fraction(times[g + 1]),
                color: g == lunchGap
                    ? Color.orange.opacity(0.85)
                    : Color.secondary.opacity(0.25)
            ))
        }

        // Open period (odd count): last punch → now, lighter blue.
        if day.open, let last = times.last, now > last {
            segments.append(TimelineSegment(
                id: segments.count,
                from: fraction(last),
                to: fraction(now),
                color: Color.blue.opacity(0.45)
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

    /// Full-width primary action. The direction ("Entrée" / "Sortie") now lives
    /// in the header chip, so the button carries a single line + SF Symbol.
    /// Clicking it opens the inline editor with the current local time.
    private func punchButton() -> some View {
        Button {
            punchTimeText = DayCore.formatTime(DayCore.minutesSinceMidnight(Date()))
            isEditingPunchTime = true
            // Next run-loop turn: the field only exists once the section swapped.
            DispatchQueue.main.async { timeFieldFocused = true }
        } label: {
            Label(state.isPunching ? state.strings.punching : state.strings.punchIn,
                  systemImage: "clock.arrow.circlepath")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(state.isPunching)
    }

    /// One-row editor: editable HH:MM, an optional warning glyph, Pointer and a
    /// compact Annuler. The direction already lives in the header chip, and
    /// validation is carried by the primary button's enabled state, so nothing
    /// here needs a second or third line.
    ///
    /// Height stability is structural rather than hard-coded: the tallest
    /// element of the row is the primary button, which is literally the same
    /// `.borderedProminent` + `.controlSize(.large)` control as `punchButton()`,
    /// so the HStack is exactly as tall as the button it replaces and the
    /// popover never resizes. The icon-only Cancel button, the 12 pt warning
    /// slot and the `.roundedBorder` field all stay below that height.
    private func inlinePunchEditor(_ day: DayResult) -> some View {
        HStack(spacing: 8) {
            TextField("HH:MM", text: $punchTimeText)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .multilineTextAlignment(.center)
                .frame(width: 80)
                .focused($timeFieldFocused)

            // Fixed-width slot: the warning must appear/disappear without
            // moving the buttons or changing the row height.
            ZStack {
                if isBeforeLastPunch {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                        .help(state.strings.timeBeforeLastWarning)
                }
            }
            .frame(width: 12, height: 12)

            Spacer(minLength: 0)

            Button {
                confirmPunch(day)
            } label: {
                Label(state.isPunching ? state.strings.punching : state.strings.punchIn,
                      systemImage: "clock.arrow.circlepath")
            }
            .buttonStyle(.borderedProminent)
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
            .foregroundStyle(.secondary)
            .keyboardShortcut(.cancelAction)
            .help(state.strings.cancel)
        }
    }

    /// Strict "HH:MM" → today's local instant (same composition as the window).
    private var chosenPunchDate: Date? {
        guard let minutes = AppSettings.parseHHMM(punchTimeText) else { return nil }
        return PunchConfirmController.composeDate(minutes: minutes)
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

    /// Next punch direction, as an SF Symbol + short label (widget parity).
    private func directionSymbol(_ day: DayResult) -> String {
        day.nextAction == "out" ? "arrow.down.circle.fill" : "arrow.up.circle.fill"
    }

    private func directionLabel(_ day: DayResult) -> String {
        day.nextAction == "out" ? state.strings.subOut : state.strings.subIn
    }

    private func punchesSection(_ day: DayResult) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(state.strings.punches)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            if day.entries.isEmpty {
                Text(state.strings.noPunches)
                    .font(.callout)
            } else {
                ForEach(Array(day.entries.enumerated()), id: \.offset) { index, entry in
                    Text(state.strings.punchRow(time: entry.time, isClockIn: index % 2 == 0))
                        .font(.callout)
                        .monospacedDigit()
                }
            }
        }
    }

    private func lunchSection(_ day: DayResult) -> some View {
        Group {
            if let detected = day.lunchDetected {
                let base = state.strings.lunchDetected(DayCore.formatDuration(detected))
                let adjustment = day.lunchAdjust > 0
                    ? state.strings.lunchAdjusted(DayCore.formatDuration(day.lunchAdjust))
                    : ""
                Text(base + adjustment)
                    .font(.callout)
            } else {
                Text(state.strings.lunchNotDetected)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Invalid session

    private var sessionExpiredContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(state.lastError ?? state.strings.noSession)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                state.presentLogin()
            } label: {
                Label(state.strings.connect, systemImage: "person.crop.circle.badge.exclamationmark")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(state.isLoggingIn)
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 12) {
            SettingsLink {
                Text(state.strings.settingsEllipsis)
            }
            .buttonStyle(.link)

            Spacer()

            Button {
                openADP()
            } label: {
                Text(state.strings.openAdp)
            }
            .buttonStyle(.link)
            .help(state.strings.openAdp)

            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "power")
            }
            .buttonStyle(.plain)
            .help(state.strings.quit)
        }
        .font(.callout)
    }

    /// Same landing page the extension uses (mon.adp.com redbox).
    private func openADP() {
        guard let url = URL(string: AdpClient.referer) else { return }
        NSWorkspace.shared.open(url)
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
