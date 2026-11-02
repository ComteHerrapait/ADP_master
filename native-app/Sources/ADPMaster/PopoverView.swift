// PopoverView.swift — the menu-bar popover (fixed ~330 pt wide).
//
// Visual language is shared with the WidgetKit extension (see
// Sources/ADPMasterWidget/ADPMasterWidget.swift): hourglass label row with a
// direction chip, a circular ring gauge that turns green and shows the over-time
// once the day is complete, an info column pairing worked/target with the last
// punch, a full-width primary `clock.arrow.circlepath` button, and an inline
// settings section (there is no separate Settings window any more).
//
// Order: status line, remaining header, ring gauge + info column, day timeline,
// punches (collapsed), punch button, lunch line, debit/credit balance, footer
// divider, settings (collapsed), footer.
// All text comes from `state.strings` (FR default, EN toggle in the settings
// section).
//
// The visualizations are pure derived views of the same `DayResult`: no rule is
// recomputed here beyond the lunch-gap identification the timeline needs (that
// helper mirrors `DayCore.computeDay` arithmetic, it does not replace it).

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

    /// Both disclosure groups start collapsed: the popover only grows when the
    /// user asks for the detail.
    @State private var showsPunches = false
    @State private var showsSettings = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            if state.isSessionValid, let day = state.day {
                dayContent(day)
            } else {
                sessionExpiredContent
            }

            Divider()
            settingsSection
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
            summaryRow(day)

            if day.count > 0 {
                dayTimeline(day)
            }

            // Directly under the timeline, collapsed: the popover stays short
            // and the punch button below keeps its place.
            punchesSection(day)

            punchSection(day)

            if let feedback = state.punchFeedback {
                Text(feedback)
                    .font(.caption)
                    .foregroundStyle(state.punchFeedbackIsError ? Color.red : Color.green)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            lunchSection(day)
            debitCreditRow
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

    /// Ring gauge on the left, worked/target + last punch + suggestion on the
    /// right. The ring replaced the old hero figure and the linear progress bar.
    private func summaryRow(_ day: DayResult) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 3) {
                ringGauge(day)
                Text(state.strings.targetLegend(DayCore.formatDuration(day.target)))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(width: 84)

            VStack(alignment: .leading, spacing: 3) {
                infoRow(day)

                if day.open, day.remaining > 0, let suggested = day.suggestedClockOut {
                    Text(state.strings.suggestLine(DayCore.formatTime(suggested)))
                        .font(.callout)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }

            Spacer(minLength: 0)
        }
    }

    // MARK: - Ring gauge (worked vs target)

    private static let ringDiameter: CGFloat = 64
    private static let ringStroke: CGFloat = 7

    /// Worked/target ratio as a 64 pt ring. `target == 0` means `remaining` is
    /// always 0 (DayCore), so the ring reads as full — "target reached" from the
    /// start. The center shows the remaining time, or the over-time ("+0h 12m")
    /// in green once the target is reached.
    private func ringGauge(_ day: DayResult) -> some View {
        let raw = Double(day.worked) / Double(max(day.target, 1))
        let fraction = CGFloat(day.target == 0 ? 1 : min(max(raw, 0), 1))
        let done = day.remaining <= 0
        let figure = done
            ? "+" + DayCore.formatDuration(max(0, day.worked - day.target))
            : DayCore.formatDuration(day.remaining)
        let detail = "\(state.strings.worked) \(DayCore.formatDuration(day.worked)) / "
            + "\(state.strings.target) \(DayCore.formatDuration(day.target))"

        return ZStack {
            Circle()
                .stroke(Color.secondary.opacity(0.15), lineWidth: Self.ringStroke)

            Circle()
                .trim(from: 0, to: fraction)
                .stroke(
                    done ? Color.green : Color.blue,
                    style: StrokeStyle(lineWidth: Self.ringStroke, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))

            Text(figure)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(done ? Color.green : Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.55)
                .padding(.horizontal, 5)
        }
        .frame(width: Self.ringDiameter, height: Self.ringDiameter)
        // Recomputed `fraction` on each refresh drives the animation.
        .animation(.easeInOut(duration: 0.4), value: fraction)
        .help(detail)
        .accessibilityLabel(detail)
    }

    /// "Travaillé 4h 12m / cible 7h 24m" then the last punch time (nothing when
    /// the day has no punch yet).
    private func infoRow(_ day: DayResult) -> some View {
        let lastPunch = day.entries.last
            .map { DayCore.formatTime(DayCore.toMinutes(iso: $0.iso)) }
        return VStack(alignment: .leading, spacing: 2) {
            Text(state.strings.workedTarget(
                worked: DayCore.formatDuration(day.worked),
                target: DayCore.formatDuration(day.target)
            ))
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)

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

    // MARK: - Day timeline (first punch → end of track)

    private static let timelineTrackHeight: CGFloat = 14
    private static let timelineFlagHeight: CGFloat = 9
    private static let timelineCaptionHeight: CGFloat = 13
    private static let timelineCaptionWidth: CGFloat = 34
    /// Two punch labels closer than this (in points) would overlap: the later
    /// one is dropped.
    private static let timelineCaptionMinGap: CGFloat = 24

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
        let lunchGap = lunchGapIndex(times: times, detected: day.lunchDetected)
        let virtualBreak = virtualBreakRange(day, start: start, end: end)

        let span = Double(max(end - start, 1))
        func fraction(_ t: Int) -> Double {
            let raw = Double(t - start) / span
            // Clamp: a now-cursor or suggestion past `end` would overflow the track.
            return min(max(raw, 0), 1)
        }

        // Three bands above the axis labels: punch captions (above), suggestion
        // flag, track, punch/lunch captions (below).
        let trackY = Self.timelineCaptionHeight + Self.timelineFlagHeight
        let belowY = trackY + Self.timelineTrackHeight
        let totalHeight = belowY + Self.timelineCaptionHeight

        // Detected lunch: label centered on the orange gap.
        let lunchCenter = lunchGap.map { (times[$0] + times[$0 + 1]) / 2 }
        let lunchLabel = lunchGap.map {
            DayCore.formatDuration(DayCore.wrapMinutes(times[$0 + 1] - times[$0]))
        }

        return VStack(alignment: .leading, spacing: 2) {
            GeometryReader { geo in
                let width = geo.size.width
                let lunchX = lunchCenter.map { width * CGFloat(fraction($0)) }
                let virtualX = virtualBreak.map { width * CGFloat(($0.from + $0.to) / 2) }
                // Labels already occupying a band: punch times must not collide.
                let occupied = [lunchX, virtualX].compactMap { $0 }
                let captions = punchCaptionPlacements(
                    times: times,
                    start: start,
                    end: end,
                    width: width,
                    occupied: occupied
                )

                ZStack(alignment: .topLeading) {
                    // Fills the whole band so the offsets below are stable.
                    Color.clear

                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.secondary.opacity(0.12))
                        .frame(width: width, height: Self.timelineTrackHeight)
                        .offset(y: trackY)

                    ForEach(segments) { segment in
                        if segment.to > segment.from {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(segment.color)
                                .frame(
                                    width: width * CGFloat(segment.to - segment.from),
                                    height: Self.timelineTrackHeight
                                )
                                .offset(x: width * CGFloat(segment.from), y: trackY)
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
                            .offset(x: width * CGFloat(virtualBreak.from), y: trackY)
                            .help(state.strings.virtualLunch)
                    }

                    // "Now" cursor.
                    if now >= start, now <= end {
                        Rectangle()
                            .fill(Color.secondary)
                            .frame(width: 1.5, height: Self.timelineTrackHeight)
                            .offset(x: width * CGFloat(fraction(now)) - 0.75, y: trackY)
                    }

                    if let flag {
                        Image(systemName: "flag.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(Color.secondary)
                            .offset(
                                x: max(0, width * CGFloat(fraction(flag)) - 4),
                                y: Self.timelineCaptionHeight
                            )
                    }

                    if let lunchLabel, let lunchX {
                        timelineCaption(lunchLabel, color: .orange)
                            .offset(x: clampedCaptionX(lunchX, width: width), y: belowY)
                    }

                    if let virtualBreak {
                        timelineCaption(state.strings.virtualLunch, color: .indigo)
                            .offset(
                                x: clampedCaptionX(
                                    width * CGFloat((virtualBreak.from + virtualBreak.to) / 2),
                                    width: width
                                ),
                                y: 0
                            )
                    }

                    ForEach(captions) { caption in
                        timelineCaption(DayCore.formatTime(caption.time), color: .secondary)
                            .offset(
                                x: clampedCaptionX(caption.x, width: width),
                                y: caption.above ? 0 : belowY
                            )
                    }
                }
                .frame(width: width, height: totalHeight, alignment: .topLeading)
            }
            .frame(height: totalHeight)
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

    /// One small caption of the timeline, at a fixed width so its center can be
    /// anchored on a boundary.
    private func timelineCaption(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2)
            .monospacedDigit()
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(width: Self.timelineCaptionWidth, alignment: .center)
    }

    /// Keeps a caption centered on `x` without letting it leave the track.
    private func clampedCaptionX(_ x: CGFloat, width: CGFloat) -> CGFloat {
        min(
            max(x - Self.timelineCaptionWidth / 2, 0),
            max(0, width - Self.timelineCaptionWidth)
        )
    }

    /// Punch times as captions, alternating above/below the track. A label is
    /// dropped when it would sit closer than `timelineCaptionMinGap` points to
    /// the previous one or to an already-placed label (lunch, virtual break).
    private func punchCaptionPlacements(
        times: [Int],
        start: Int,
        end: Int,
        width: CGFloat,
        occupied: [CGFloat]
    ) -> [TimelineCaption] {
        let span = Double(max(end - start, 1))
        func x(_ t: Int) -> CGFloat {
            CGFloat(min(max(Double(t - start) / span, 0), 1)) * width
        }

        var placements: [TimelineCaption] = []
        var lastX: CGFloat?
        for t in times {
            let px = x(t)
            if let lastX, abs(px - lastX) < Self.timelineCaptionMinGap { continue }
            if occupied.contains(where: { abs(px - $0) < Self.timelineCaptionMinGap }) { continue }
            placements.append(TimelineCaption(
                id: placements.count,
                time: t,
                above: placements.count % 2 == 0,
                x: px
            ))
            lastX = px
        }
        return placements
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

    /// Today's punches, collapsed by default so the popover stays short.
    private func punchesSection(_ day: DayResult) -> some View {
        DisclosureGroup(isExpanded: $showsPunches) {
            VStack(alignment: .leading, spacing: 3) {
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
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 3)
        } label: {
            Text(state.strings.punches)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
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

    /// ADP "débit/crédit" balance, only once a valid refresh has reported one.
    @ViewBuilder
    private var debitCreditRow: some View {
        if let balance = state.debitCreditText {
            Text(state.strings.debitCreditLabel + ": " + balance)
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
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

    // MARK: - Settings (inline, collapsed by default)

    /// Everything the former Settings window offered, folded into the popover.
    /// Bindings go through `$state.settings`, whose `didSet` persists and
    /// recomputes the day, so changes stay live.
    private var settingsSection: some View {
        DisclosureGroup(isExpanded: $showsSettings) {
            VStack(alignment: .leading, spacing: 9) {
                targetRow
                lunchMinutesRow
                windowRow

                if showsWindowError {
                    Text(state.strings.invalidWindow)
                        .font(.caption)
                        .foregroundStyle(.red)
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
        } label: {
            Text(state.strings.settings)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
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
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text(state.settings.targetDisplay)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Stepper(value: $state.settings.targetHours, in: 0...23) {
                    Text("\(state.settings.targetHours) h")
                        .font(.caption)
                        .monospacedDigit()
                }
                Stepper(value: $state.settings.targetMinutes, in: 0...59) {
                    Text("\(state.settings.targetMinutes) \(state.strings.minutesShort)")
                        .font(.caption)
                        .monospacedDigit()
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
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text(DayCore.formatDuration(state.settings.lunchMinutes))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Stepper(value: $state.settings.lunchMinutes, in: 0...180, step: 5) {
                Text("\(state.settings.lunchMinutes) \(state.strings.minutesShort)")
                    .font(.caption)
                    .monospacedDigit()
            }
            .controlSize(.small)
        }
    }

    private var windowRow: some View {
        HStack(spacing: 6) {
            Text(state.strings.windowLabel)
                .font(.caption)
                .foregroundStyle(.secondary)

            Spacer(minLength: 4)

            TextField("", text: $windowStart)
                .textFieldStyle(.roundedBorder)
                .font(.system(.caption, design: .monospaced))
                .multilineTextAlignment(.center)
                .frame(width: 52)
                .onSubmit { validateWindow(showError: true) }

            Text("–")
                .font(.caption)
                .foregroundStyle(.secondary)

            TextField("", text: $windowEnd)
                .textFieldStyle(.roundedBorder)
                .font(.system(.caption, design: .monospaced))
                .multilineTextAlignment(.center)
                .frame(width: 52)
                .onSubmit { validateWindow(showError: true) }
        }
    }

    private var langRow: some View {
        HStack(spacing: 6) {
            Text(state.strings.langLabel)
                .font(.caption)
                .foregroundStyle(.secondary)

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
                .toggleStyle(.switch)
                .controlSize(.mini)
                .disabled(!isBundledApp)

            if !isBundledApp {
                Text(state.strings.launchAtLoginNote)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let launchAtLoginError {
                Text(launchAtLoginError)
                    .font(.caption2)
                    .foregroundStyle(.red)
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

/// One punch-time caption of the timeline: its axis position (`x`, in points)
/// and the band it is drawn in.
private struct TimelineCaption: Identifiable {
    let id: Int
    let time: Int
    let above: Bool
    let x: CGFloat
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
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay(
            RoundedRectangle(cornerRadius: 3)
                .strokeBorder(color.opacity(0.7), lineWidth: 1)
        )
    }
}
