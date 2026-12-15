// DayTimelineView.swift — the day timeline.
//
// The axis runs from the first punch to the advertised "Fin de journée" while the
// day is open. That end is the suggested clock-out until the target is reached.
// Once the target is reached, the axis ends at now. The axis runs from the first
// punch to the last punch once the day is closed.
//
// The file holds the track geometry, the segment types and the fixed-clock
// previews. `PopoverView.dayTimeline(_:)` is the only caller. It passes the live
// `DayResult`, the lunch setting and `now` in minutes since midnight.
//
// This is a pure derived view of `DayResult`. It recomputes no rule. The per-row
// durations only feed the labels; they mirror `DayCore.computeDay` arithmetic
// and do not replace it. The lunch gap comes from `DayResult.lunchGapIndex`.
//
// Hovering a segment shows its length in a floating capsule over the track.
// The capsule sits on the segment midpoint and stays inside the track width.

import ADPCore
import SwiftUI

// MARK: - Day timeline

/// The day timeline, self-contained for previews without an `AppState`.
///
/// The axis start is the first punch. The axis end comes from
/// `DayCore.timelineEndMinutes`: the suggested clock-out while the day is open
/// and short of target, now once the target is reached, the last punch once the
/// day is closed. `now` is injected in minutes since midnight, so previews stay
/// deterministic.
///
/// While open and short of target, the work done runs solid blue to now. The
/// remaining span to the axis end shows as a faded blue projection.
///
/// The view renders only when punches exist. It skips degenerate axes
/// (`end <= start`). Times are rebuilt from `day.entries` with
/// `DayCore.toMinutes`.
struct DayTimelineView: View {

    let day: DayResult
    let lunchMinutes: Int
    let strings: Strings
    /// Minutes since midnight.
    let now: Int

    /// Segment under the pointer. Nil when no segment is hovered.
    @State private var hovered: TimelineHover?

    private static let timelineTrackHeight: CGFloat = 8
    /// Fixed width for the hover duration capsule. It fits durations like "12h34".
    private static let durationPillWidth: CGFloat = 56
    private static let durationPillHeight: CGFloat = 18
    private static let timelineLabelHeight: CGFloat = 14
    /// Reserved width for every timeline caption. The leading edge can then be
    /// clamped without measuring text at runtime.
    private static let timelineLabelWidth: CGFloat = 80
    /// Room kept free on the right of the top row. It keeps centered times clear
    /// of the trailing last-punch label when the day is closed.
    private static let timelineEndLabelReserve: CGFloat = 44
    /// Room kept free on the left of the top row for the clock-in time.
    private static let timelineStartLabelReserve: CGFloat = 40
    /// Slot for one centered top-row time. Wide enough for "HH:MM" at 11 pt.
    private static let timelineTimeWidth: CGFloat = 40
    /// Minimum space between two centered top-row time slots.
    private static let timelineTimeGap: CGFloat = 4

    var body: some View {
        let times = day.entries.map { DayCore.toMinutes(iso: $0.iso) }
        if let start = times.first {
            let last = times.last ?? start
            // The advertised end of day. It falls back to the last punch when
            // `timelineEndMinutes` has no answer.
            let end = DayCore.timelineEndMinutes(day, nowMinutes: now) ?? last
            if end > start {
                timelineTrack(times: times, start: start, end: end)
            }
        }
    }

    private func timelineTrack(
        times: [Int],
        start: Int,
        end: Int
    ) -> some View {
        let segments = timelineSegments(times: times, start: start, end: end)
        let breaks = breakSpans(times: times)
        let virtualBreak = virtualBreakRange(times: times, start: start, end: end)
        let span = Double(max(end - start, 1))
        let last = times.last ?? start
        // Closed: the last punch is a clock-out on an even entry count. It is a
        // clock-in on an odd count, with the same parity as `computeDay`.
        // While open it is always a clock-in.
        let lastPunchLabel = times.count.isMultiple(of: 2) ? strings.subOut : strings.subIn
        let startHelp = times.count >= 2
            ? pairTooltip(inMinute: start, outMinute: times[1])
            : "\(strings.subIn) \(DayCore.formatTime(start))"
                + durationSuffix(openWorkedMinutes(from: start, end: end))
        let openLastHelp = "\(strings.subIn) \(DayCore.formatTime(last))"
            + durationSuffix(openWorkedMinutes(from: last, end: end))
        let closedLastHelp = closedLastTooltip(
            times: times,
            end: end,
            fallbackLabel: lastPunchLabel
        )

        func fraction(_ t: Int) -> Double {
            min(max(Double(t - start) / span, 0), 1)
        }

        // While open, the last punch is no longer the axis end. It joins the
        // centered time slots. When closed, it keeps the trailing label. A single
        // open punch is already the leading clock-in label, so it is not repeated.
        let centeredMinutes = breaks.map { $0.minute }
            + (day.open && last > start ? [last] : [])

        return VStack(alignment: .leading, spacing: 4) {
            // Times above the bar: clock-in (leading), every break start centered
            // on its x, and the last punch (centered while open, trailing when
            // closed).
            GeometryReader { geo in
                let width = geo.size.width
                let centers = timeLabelCenters(
                    centeredMinutes.map { width * CGFloat(fraction($0)) },
                    width: width,
                    reserve: day.open ? 0 : Self.timelineEndLabelReserve
                )
                ZStack(alignment: .topLeading) {
                    // Fills the band so the offsets below are stable.
                    Color.clear

                    Text(DayCore.formatTime(start))
                        .help(startHelp)

                    ForEach(breaks) { breakSpan in
                        let center = centers[breakSpan.id]
                        Text(DayCore.formatTime(breakSpan.minute))
                            .lineLimit(1)
                            .foregroundStyle(Palette.textSecondary)
                            .frame(width: Self.timelineTimeWidth, alignment: .center)
                            .offset(x: center - Self.timelineTimeWidth / 2)
                            .help(breakTooltip(
                                outMinute: breakSpan.minute,
                                inMinute: breakSpan.endMinute
                            ))
                    }

                    if day.open {
                        // A single open punch already has its leading label.
                        if last > start {
                            let center = centers[breaks.count]
                            Text(DayCore.formatTime(last))
                                .lineLimit(1)
                                .frame(width: Self.timelineTimeWidth, alignment: .center)
                                .offset(x: center - Self.timelineTimeWidth / 2)
                                .help(openLastHelp)
                        }
                    } else {
                        Text(DayCore.formatTime(end))
                            .frame(width: width, alignment: .trailing)
                            .help(closedLastHelp)
                    }
                }
                .frame(width: width, height: Self.timelineLabelHeight, alignment: .topLeading)
            }
            .frame(height: Self.timelineLabelHeight)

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
                                .accessibilityLabel(segment.tooltip)
                        }
                    }

                    // Automatic (not punched) lunch minutes: hatched orange. The
                    // punched lunch gap stays solid orange.
                    if let virtualBreak {
                        HatchedBlock(color: Palette.orange)
                            .frame(
                                width: width * CGFloat(virtualBreak.to - virtualBreak.from),
                                height: Self.timelineTrackHeight
                            )
                            .offset(x: width * CGFloat(virtualBreak.from))
                            .contentShape(Rectangle())
                            .help(virtualBreak.tooltip)
                            .accessibilityLabel(virtualBreak.tooltip)
                    }

                    // Hover readout: the hovered segment length over the track.
                    if let readout = hoverReadout(in: segments, virtualBreak: virtualBreak) {
                        durationPill(color: readout.color, duration: readout.duration)
                            .frame(
                                width: Self.durationPillWidth,
                                height: Self.durationPillHeight
                            )
                            .offset(
                                x: pillX(
                                    midpoint: width * CGFloat((readout.from + readout.to) / 2),
                                    width: width
                                ),
                                y: (Self.timelineTrackHeight - Self.durationPillHeight) / 2
                            )
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                }
                .frame(width: width, height: Self.timelineTrackHeight, alignment: .topLeading)
                .contentShape(Rectangle())
                .onContinuousHover(coordinateSpace: .local) { phase in
                    switch phase {
                    case .active(let location):
                        let target = hoverTarget(
                            atX: location.x,
                            width: width,
                            segments: segments,
                            virtualBreak: virtualBreak
                        )
                        if target != hovered { hovered = target }
                    case .ended:
                        if hovered != nil { hovered = nil }
                    }
                }
                .animation(.easeInOut(duration: 0.12), value: hovered)
            }
            .frame(height: Self.timelineTrackHeight)

            // Durations below the bar, each at its break's start x.
            GeometryReader { geo in
                let width = geo.size.width
                ZStack(alignment: .topLeading) {
                    Color.clear

                    ForEach(breaks) { breakSpan in
                        timelineCaption(
                            DayCore.formatDuration(breakSpan.duration),
                            color: breakSpan.isLunch ? Palette.orange : Palette.textSecondary
                        )
                        .offset(x: clampedLabelX(
                            width * CGFloat(fraction(breakSpan.minute)),
                            width: width
                        ))
                    }

                    if let virtualBreak, virtualBreak.showsCaption {
                        timelineCaption(
                            strings.virtualLunch,
                            color: Palette.orange
                        )
                        .offset(x: clampedLabelX(
                            width * CGFloat((virtualBreak.from + virtualBreak.to) / 2),
                            width: width
                        ))
                    }
                }
                .frame(width: width, height: Self.timelineLabelHeight, alignment: .topLeading)
            }
            .frame(height: Self.timelineLabelHeight)
        }
        .font(.system(size: 11))
        .monospacedDigit()
        .foregroundStyle(Palette.textSecondary)
        .accessibilityLabel(strings.punches)
    }

    /// Resolves the hover target from the pointer x inside the track. The
    /// hatched auto-lunch block sits on top, so it wins where it overlaps a
    /// segment. Segments cover the rest of the axis.
    private func hoverTarget(
        atX x: CGFloat,
        width: CGFloat,
        segments: [TimelineSegment],
        virtualBreak: VirtualBreak?
    ) -> TimelineHover? {
        guard width > 0 else { return nil }
        let fraction = min(max(Double(x / width), 0), 1)
        if let virtualBreak,
           contains(fraction, from: virtualBreak.from, to: virtualBreak.to) {
            return .virtualBreak
        }
        if let segment = segments.first(where: {
            contains(fraction, from: $0.from, to: $0.to)
        }) {
            return .segment(segment.id)
        }
        if fraction >= 1, let last = segments.last {
            return .segment(last.id)
        }
        return nil
    }

    /// Half-open segment match, except at the right edge where the last span
    /// must stay reachable.
    private func contains(_ value: Double, from: Double, to: Double) -> Bool {
        value >= from && (value < to || (value == 1 && to == 1))
    }

    /// Readout under the pointer. The auto-lunch block reuses the capsule with
    /// its visible duration and the orange dot.
    private func hoverReadout(
        in segments: [TimelineSegment],
        virtualBreak: VirtualBreak?
    ) -> HoverReadout? {
        switch hovered {
        case .segment(let id):
            guard let segment = segments.first(where: { $0.id == id }) else { return nil }
            return HoverReadout(
                from: segment.from,
                to: segment.to,
                color: segment.color,
                duration: segment.duration
            )
        case .virtualBreak:
            guard let virtualBreak else { return nil }
            return HoverReadout(
                from: virtualBreak.from,
                to: virtualBreak.to,
                color: Palette.orange,
                duration: virtualBreak.duration
            )
        case nil:
            return nil
        }
    }

    /// Leading x of the duration capsule. The capsule centers on the segment
    /// midpoint and stays inside the track width.
    private func pillX(midpoint: CGFloat, width: CGFloat) -> CGFloat {
        let half = Self.durationPillWidth / 2
        let center = min(max(midpoint, half), max(half, width - half))
        return center - half
    }

    /// Floating capsule with a segment-colored dot and the segment length.
    private func durationPill(color: Color, duration: Int) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 5, height: 5)
            Text(DayCore.formatDuration(duration))
                .font(.system(size: 10, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .frame(width: Self.durationPillWidth, height: Self.durationPillHeight)
        .background(
            Capsule()
                .fill(Palette.surfaceRaised)
                .overlay(
                    Capsule()
                        .strokeBorder(Palette.border, lineWidth: 1)
                )
        )
    }

    /// One label under the bar. The label is leading-aligned in a fixed slot, so
    /// its x can be clamped without measuring it.
    private func timelineCaption(_ text: String, color: Color) -> some View {
        Text(text)
            .lineLimit(1)
            .foregroundStyle(color)
            .frame(width: Self.timelineLabelWidth, alignment: .leading)
    }

    /// Keeps a caption inside the track. Its leading edge sits on `x`, unless
    /// that would push it past the right edge minus an optional reserve.
    private func clampedLabelX(
        _ x: CGFloat,
        width: CGFloat,
        reserve: CGFloat = 0
    ) -> CGFloat {
        min(max(x, 0), max(0, width - Self.timelineLabelWidth - reserve))
    }

    /// Tooltip for a paired clock-in → clock-out span, with its duration.
    private func pairTooltip(inMinute: Int, outMinute: Int) -> String {
        let duration = DayCore.wrapMinutes(outMinute - inMinute)
        return "\(strings.subIn) \(DayCore.formatTime(inMinute)) → "
            + "\(strings.subOut) \(DayCore.formatTime(outMinute)) · "
            + DayCore.formatDuration(duration)
    }

    /// Tooltip for a break start: clock-out → clock-in, with its duration.
    private func breakTooltip(outMinute: Int, inMinute: Int) -> String {
        let duration = DayCore.wrapMinutes(inMinute - outMinute)
        return "\(strings.subOut) \(DayCore.formatTime(outMinute)) → "
            + "\(strings.subIn) \(DayCore.formatTime(inMinute)) · "
            + DayCore.formatDuration(duration)
    }

    /// Tooltip for the trailing label of a closed day: the last pair.
    private func closedLastTooltip(
        times: [Int],
        end: Int,
        fallbackLabel: String
    ) -> String {
        guard times.count >= 2 else {
            return "\(fallbackLabel) \(DayCore.formatTime(end))"
        }
        return pairTooltip(inMinute: times[times.count - 2], outMinute: end)
    }

    /// Worked minutes of the open period, clamped to the axis end.
    private func openWorkedMinutes(from last: Int, end: Int) -> Int {
        let workedEnd = min(max(now, last), end)
        return DayCore.wrapMinutes(workedEnd - last)
    }

    /// Optional " · duration" suffix for direction + time tooltips.
    private func durationSuffix(_ minutes: Int) -> String {
        minutes > 0 ? " · \(DayCore.formatDuration(minutes))" : ""
    }

    /// Collision-free centers for the top-row time labels.
    ///
    /// `ideals` holds the exact x positions in points, in chronological order:
    /// break starts, then the last punch while open.
    /// `reserve` is free space kept on the right for the trailing label.
    /// Each center is clamped between the clock-in and the reserve.
    /// Neighbours then move right or left to keep `timelineTimeGap`.
    /// The order is preserved.
    private func timeLabelCenters(
        _ ideals: [CGFloat],
        width: CGFloat,
        reserve: CGFloat
    ) -> [CGFloat] {
        guard !ideals.isEmpty else { return [] }

        let half = Self.timelineTimeWidth / 2
        let minCenter = Self.timelineStartLabelReserve + half
        let maxCenter = max(minCenter, width - reserve - half)
        let step = Self.timelineTimeWidth + Self.timelineTimeGap

        var centers = ideals.map { min(max($0, minCenter), maxCenter) }

        // Forward pass: each slot clears its left neighbour.
        for i in 1..<centers.count {
            centers[i] = max(centers[i], centers[i - 1] + step)
        }

        // Overflow past the right reserve: pin the last slot and walk back.
        if let last = centers.last, last > maxCenter {
            centers[centers.count - 1] = maxCenter
            for i in stride(from: centers.count - 2, through: 0, by: -1) {
                centers[i] = min(centers[i], centers[i + 1] - step)
            }
        }

        return centers
    }

    /// Colored spans of the timeline, as fractions of the whole axis.
    ///
    /// The spans mirror `computeDay`: the same pair parity, the same out→in gap
    /// scan and the same open period. The open period runs solid to now. It then
    /// continues as a faded projection to the axis end while the target is not
    /// reached. Overnight spans (end < start) are skipped, not wrapped. DayCore
    /// splits the day at midnight, so the UI has the same limitation.
    private func timelineSegments(
        times: [Int],
        start: Int,
        end: Int
    ) -> [TimelineSegment] {
        let lunchGap = day.lunchGapIndex
        let span = Double(max(end - start, 1))
        func fraction(_ t: Int) -> Double {
            min(max(Double(t - start) / span, 0), 1)
        }

        var segments: [TimelineSegment] = []

        // Completed in→out pairs (i = 0, 2, 4…). Solid blue marks work done.
        for i in stride(from: 0, to: times.count - 1, by: 2) {
            let minutes = DayCore.wrapMinutes(times[i + 1] - times[i])
            segments.append(TimelineSegment(
                id: segments.count,
                from: fraction(times[i]),
                to: fraction(times[i + 1]),
                color: Palette.blue,
                duration: minutes,
                tooltip: pairTooltip(inMinute: times[i], outMinute: times[i + 1])
            ))
        }

        // Out→in gaps (i = 1, 3, 5…). Orange marks the detected lunch. Neutral
        // gray marks any other break.
        for g in stride(from: 1, to: times.count - 1, by: 2) {
            let minutes = DayCore.wrapMinutes(times[g + 1] - times[g])
            segments.append(TimelineSegment(
                id: segments.count,
                from: fraction(times[g]),
                to: fraction(times[g + 1]),
                color: g == lunchGap ? Palette.orange : Palette.breakGrey,
                duration: minutes,
                tooltip: breakTooltip(outMinute: times[g], inMinute: times[g + 1])
            ))
        }

        // Open period (odd count): the last punch → now is solid. The rest of the
        // axis shows as a faded projection to the advertised end of day. The end
        // equals now once the target is reached, so no projection is drawn then.
        if day.open, let last = times.last {
            let workedEnd = min(max(now, last), end)
            if workedEnd > last {
                let minutes = DayCore.wrapMinutes(workedEnd - last)
                segments.append(TimelineSegment(
                    id: segments.count,
                    from: fraction(last),
                    to: fraction(workedEnd),
                    color: Palette.blue,
                    duration: minutes,
                    tooltip: "\(strings.subIn) \(DayCore.formatTime(last)) · "
                        + DayCore.formatDuration(minutes)
                ))
            }
            if end > workedEnd {
                let minutes = DayCore.wrapMinutes(end - workedEnd)
                segments.append(TimelineSegment(
                    id: segments.count,
                    from: fraction(workedEnd),
                    to: fraction(end),
                    color: Palette.blue.opacity(0.35),
                    duration: minutes,
                    tooltip: "\(strings.subIn) \(DayCore.formatTime(last)) · "
                        + "\(strings.projection) · \(DayCore.formatDuration(minutes))"
                ))
            }
        }

        return segments
    }

    /// Out→in breaks of the day, with the start minute and length the labels
    /// need. The pair parity matches `timelineSegments`. Zero-length gaps are
    /// skipped because they have nothing to show.
    private func breakSpans(times: [Int]) -> [BreakSpan] {
        var spans: [BreakSpan] = []
        for g in stride(from: 1, to: times.count - 1, by: 2) {
            let duration = DayCore.wrapMinutes(times[g + 1] - times[g])
            guard duration > 0 else { continue }
            spans.append(BreakSpan(
                id: spans.count,
                minute: times[g],
                endMinute: times[g + 1],
                duration: duration,
                isLunch: g == day.lunchGapIndex
            ))
        }
        return spans
    }

    /// The automatic (never punched) lunch minutes, as a hatched orange block
    /// clamped into the axis.
    ///
    /// The block is drawn when the day deducts lunch the user did not punch
    /// (`lunchAdjust > 0`). It is also drawn while the morning is open and the
    /// axis reaches past 12:00, when that deduction is anticipated (the same rule
    /// as `computeDay`'s `anticipatedLunch`). The block is derived from
    /// `DayResult` and the settings; it is not recomputed here.
    ///
    /// - A punched lunch shorter than `lunchMinutes`: the missing minutes sit
    ///   right after the detected gap (`times[lunchGapIndex + 1]`).
    /// - No punched lunch at all: assume one at 12:00 for `lunchMinutes`.
    ///
    /// Only one case can apply, so a single block is enough. A block that would
    /// run past the axis end is clipped. The "Pause auto" caption is kept for the
    /// no-punch case only. The short-lunch complement stays unlabelled to avoid
    /// clutter.
    private func virtualBreakRange(
        times: [Int],
        start: Int,
        end: Int
    ) -> VirtualBreak? {
        let anticipation = day.lunchDetected == nil && day.open
            && day.startedBeforeLunch && now < DayCore.lunchEndMinutes
        guard lunchMinutes > 0, (day.lunchAdjust > 0 || anticipation) else { return nil }

        let blockStart: Int
        let blockEnd: Int
        if let gap = day.lunchGapIndex {
            // Short lunch: the complement starts when work resumes.
            let resumed = gap + 1
            guard resumed < times.count else { return nil }
            blockStart = times[resumed]
            blockEnd = blockStart + day.lunchAdjust
        } else {
            blockStart = 12 * 60
            blockEnd = blockStart + lunchMinutes
        }

        // No overlap with the drawn axis → nothing to show.
        guard blockEnd > start, blockStart < end else { return nil }

        let span = Double(max(end - start, 1))
        let visibleStart = max(blockStart, start)
        let visibleEnd = min(blockEnd, end)
        let from = min(max(Double(visibleStart - start) / span, 0), 1)
        let to = min(max(Double(visibleEnd - start) / span, 0), 1)
        guard to > from else { return nil }
        return VirtualBreak(
            from: from,
            to: to,
            duration: visibleEnd - visibleStart,
            showsCaption: day.lunchGapIndex == nil,
            tooltip: "\(DayCore.formatTime(visibleStart)) → \(DayCore.formatTime(visibleEnd)) · "
                + "\(strings.virtualLunch) · \(DayCore.formatDuration(visibleEnd - visibleStart))"
        )
    }
}

/// Hover target under the pointer on the track.
private enum TimelineHover: Equatable {
    case segment(Int)
    case virtualBreak
}

/// Values the hover capsule needs for one target.
private struct HoverReadout {
    let from: Double
    let to: Double
    let color: Color
    let duration: Int
}

/// One colored span of the day timeline. Its bounds are fractions (0…1) of the
/// whole time axis, so the view stays resolution-independent.
private struct TimelineSegment: Identifiable {
    let id: Int
    let from: Double
    let to: Double
    let color: Color
    /// Segment length in minutes. The hover capsule shows it.
    let duration: Int
    /// Accessibility text: direction, the two punch times and the segment length.
    let tooltip: String
}

/// One out→in break of the day, in absolute minutes: its start (where the labels
/// sit) and its length.
private struct BreakSpan: Identifiable {
    let id: Int
    let minute: Int
    let endMinute: Int
    let duration: Int
    let isLunch: Bool
}

/// The automatic lunch break, as fractions (0…1) of the time axis.
private struct VirtualBreak {
    let from: Double
    let to: Double
    /// Visible length in minutes. The hover capsule shows it.
    let duration: Int
    /// Kept for the full auto-lunch only. The short-lunch complement stays bare.
    let showsCaption: Bool
    /// Hover text built from the clamped visible bounds.
    let tooltip: String
}

/// Diagonal stripes on a light tint. The block stands apart from the solid orange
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

// MARK: - Timeline previews (fixed clock)

/// "Today" for timeline previews: 2026-11-02, Europe/Paris.
private let previewTimelineTimeZone = TimeZone(identifier: "Europe/Paris")!
private let previewTimelineCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = previewTimelineTimeZone
    return calendar
}()

/// Builds a `DayResult` for fixed (hour, minute) punches and a fixed "now". This
/// keeps timeline previews independent of the machine clock.
@MainActor private func previewDay(_ punches: [(Int, Int)], now: (Int, Int)) -> DayResult {
    func fixedDate(_ hm: (Int, Int)) -> Date {
        previewTimelineCalendar.date(from: DateComponents(
            year: 2026,
            month: 11,
            day: 2,
            hour: hm.0,
            minute: hm.1
        )) ?? Date(timeIntervalSince1970: 0)
    }

    let entries = punches.map {
        ClockEntry(entryDateTime: DayCore.localISO(
            date: fixedDate($0),
            calendar: previewTimelineCalendar,
            timeZone: previewTimelineTimeZone
        ))
    }
    return DayCore.computeDay(
        entries: entries,
        now: fixedDate(now),
        settings: .defaults,
        calendar: previewTimelineCalendar,
        timeZone: previewTimelineTimeZone
    )
}

/// `now` feeds both `DayCore.computeDay` and the view's axis (first punch →
/// advertised end of day while open).
@MainActor private func previewTimeline(_ punches: [(Int, Int)], now: (Int, Int)) -> some View {
    DayTimelineView(
        day: previewDay(punches, now: now),
        lunchMinutes: 45,
        strings: Strings(lang: "fr"),
        now: now.0 * 60 + now.1
    )
    .padding(16)
    .frame(width: 340)
    .background(Palette.background)
    .preferredColorScheme(.dark)
}

#Preview("Timeline – standard day") {
    previewTimeline([(9, 2), (12, 30), (13, 15), (17, 48)], now: (18, 5))
}

#Preview("Timeline – open, axis to suggested clock-out") {
    // The axis now reaches the suggested clock-out (17:09) instead of now.
    previewTimeline([(9, 0), (12, 30), (13, 15)], now: (15, 0))
}

#Preview("Timeline – open, target reached") {
    // Worked exceeds the target, so the axis ends at now and the projection
    // band is not drawn.
    previewTimeline([(8, 0), (12, 0), (12, 45)], now: (17, 0))
}

#Preview("Timeline – open, auto lunch") {
    previewTimeline([(9, 0)], now: (13, 0))
}

#Preview("Timeline – closed, no lunch punch") {
    previewTimeline([(9, 0), (17, 30)], now: (18, 0))
}

#Preview("Timeline – smoke breaks") {
    previewTimeline(
        [(8, 30), (10, 0), (10, 10), (12, 0), (12, 45), (15, 0), (15, 10), (17, 30)],
        now: (17, 45)
    )
}

#Preview("Timeline – short lunch") {
    previewTimeline([(9, 0), (12, 15), (12, 35), (17, 0)], now: (17, 10))
}

#Preview("Timeline – afternoon only") {
    previewTimeline([(13, 30), (17, 30)], now: (17, 45))
}

#Preview("Timeline – morning only") {
    previewTimeline([(8, 30), (12, 0)], now: (12, 10))
}

#Preview("Timeline – just clocked in") {
    previewTimeline([(9, 0)], now: (9, 5))
}
