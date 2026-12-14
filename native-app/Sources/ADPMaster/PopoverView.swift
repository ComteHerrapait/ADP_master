// PopoverView.swift — the menu-bar popover (fixed 340 pt wide).
//
// The visual language comes from docs/designs/punch-assist-revised-popover.html.
// The card is always dark on the fixed `Palette` (ADPCore/Theme.swift). It holds
// a 112 pt ring hero, a thin day timeline, the day's punches (open by default),
// a split punch button with the live state under it, the lunch and balance
// lines, and the settings inline. There is no separate Settings window.
//
// Order: status line, ring hero, day timeline, punches, punch button and state
// line, divider, debit/credit balance, settings (collapsed), footer.
//
// The view is forced dark. The design has one appearance, so system light mode
// must not recolor it.
//
// All text comes from `state.strings` (FR default, EN toggle in the settings
// section).
//
// The visualizations are pure derived views of the same `DayResult`. They
// recompute no rule. The per-row durations only feed the timeline labels; they
// mirror `DayCore.computeDay` arithmetic and do not replace it. The lunch gap
// comes from `DayResult.lunchGapIndex`.

import ADPCore
import AppKit
import ServiceManagement
import SwiftUI

struct PopoverView: View {

    @EnvironmentObject private var state: AppState

    /// Inline punch-time editor. It replaces the Pointer button. The popover is
    /// the app's only manual punch path.
    @State private var isEditingPunchTime = false
    @State private var punchTimeText = "HH:MM"
    @FocusState private var timeFieldFocused: Bool

    /// Text buffer for the account-id row. The user edits it freely. It commits
    /// on submit or when the field loses focus, never on every keystroke, because
    /// each commit refreshes the status.
    @State private var associateOIDText = ""
    @FocusState private var associateOIDFocused: Bool

    // MARK: - Inline settings state (absorbed from the former SettingsView)

    /// Mirror of `SMAppService.mainApp.status`. The system is the source of
    /// truth; nothing is persisted. `syncLaunchAtLogin()` refreshes it.
    @State private var launchAtLogin = false
    /// Set when `SMAppService.mainApp.register()` throws or needs approval.
    @State private var launchAtLoginError: String?

    /// Punches are open by default, because the design shows the day's punches.
    /// Settings stay collapsed, so the popover only grows for the detail the user
    /// asks for.
    @State private var showsPunches = true
    @State private var showsSettings = false

    /// Sparkle-backed updater. It is inert in a DEBUG build (no feed, no key), so
    /// previews and dev runs never hit the network. This is `@ObservedObject`,
    /// not `@StateObject`: the app delegate owns the single instance and the view
    /// only observes it.
    @ObservedObject private var updates = UpdateController.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header

            saveCredentialBanner

            if state.isSessionValid, let day = state.day {
                dayContent(day)
            } else if state.isOutage {
                outageContent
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

    /// The design's single separator color. Every rule in the card uses it.
    private var divider: some View {
        Rectangle()
            .fill(Palette.border)
            .frame(height: 1)
    }

    // MARK: - Header

    /// Header row: status dot, merged status line, and refresh button.
    /// The status line joins the session title and the last-sync time.
    /// It shows only the title when no sync time exists.
    private var header: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(headerDotColor)
                .frame(width: 8, height: 8)

            if state.lastSyncAt != nil {
                headerStatusText
                    .lineLimit(1)
                    .help(state.strings.lastSyncHelp)
            } else {
                headerStatusText
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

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

    /// Merged status line: title, then sync time when available.
    private var headerStatusText: Text {
        let title = Text(headerTitle)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Palette.textPrimary)
        guard let lastSyncAt = state.lastSyncAt else {
            return title
        }
        let separator = Text(" · ")
            .font(.system(size: 12))
            .foregroundStyle(Palette.textSecondary)
        let sync = Text(state.strings.lastSync(
            DayCore.formatTime(DayCore.minutesSinceMidnight(
                lastSyncAt,
                calendar: .current,
                timeZone: .current
            ))
        ))
        .font(.system(size: 12))
        .foregroundStyle(Palette.textSecondary)
        .monospacedDigit()
        return title + separator + sync
    }

    /// Green ready, orange outage, red expired (also before the first probe).
    private var headerDotColor: Color {
        switch state.sessionState {
        case .valid: return Palette.green
        case .unavailable: return Palette.orange
        case .expired, .unknown: return Palette.danger
        }
    }

    private var headerTitle: String {
        switch state.sessionState {
        case .valid: return state.strings.ready
        case .unavailable: return state.strings.outageTitle(state.status?.httpStatus ?? 0)
        case .expired, .unknown: return state.strings.sessionExpired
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
                lunchReturnRow(day)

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

            if state.debitCredit != nil {
                divider
                debitCreditRow
            }
        }
    }

    /// Ring on the left. On the right, the end-of-day time is the headline with
    /// the worked/target line underneath. The direction chip now sits under the
    /// punch button.
    private func heroRow(_ day: DayResult) -> some View {
        HStack(alignment: .center, spacing: 16) {
            ringGauge(day)

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(state.strings.endOfDayLabel)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(1)

                    Text(endOfDayText(day))
                        .font(.system(size: 22, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Palette.textPrimary)
                        .lineLimit(1)
                }

                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(DayCore.formatDuration(day.worked))
                        .font(.system(size: 13, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Palette.textPrimary)
                        .lineLimit(1)

                    Text(state.strings.workedOverTarget(DayCore.formatDuration(day.target)))
                        .font(.system(size: 13))
                        .monospacedDigit()
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 0)
        }
    }

    /// Suggested clock-out (or last punch) as "HH:MM". "--:--" until there is one.
    private func endOfDayText(_ day: DayResult) -> String {
        DayCore.endOfDayMinutes(day).map(DayCore.formatTime) ?? state.strings.endOfDayUnknown
    }

    // MARK: - Ring gauge (worked vs target)

    private static let ringDiameter: CGFloat = 112
    private static let ringStroke: CGFloat = 7

    /// Worked/target ratio as a 112 pt ring, starting at 12 o'clock. `target == 0`
    /// means `remaining` is always 0 (DayCore), so the ring reads as full and the
    /// target counts as reached from the start.
    ///
    /// The center pairs a duration figure with its caption. Within 10 min of the
    /// target, the caption is "Atteint". Otherwise it is "Restant" while work
    /// remains, and "Supplémentaire" (green) once done.
    /// `day.remaining` is never negative while work remains. `max(0,)` covers the
    /// exact-target edge, so both branches feed `formatDuration` a non-negative
    /// value.
    private func ringGauge(_ day: DayResult) -> some View {
        let progress = DayCore.ringProgress(
            worked: day.worked,
            target: day.target,
            remaining: day.remaining
        )
        let value = progress.done
            ? DayCore.formatDuration(max(0, day.worked - day.target))
            : DayCore.formatDuration(day.remaining)
        let nearTarget = abs(day.worked - day.target) <= 10
        let caption = nearTarget
            ? state.strings.reached
            : progress.done ? state.strings.overtime : state.strings.remaining
        let detail = "\(state.strings.worked) \(DayCore.formatDuration(day.worked)) / "
            + "\(state.strings.target) \(DayCore.formatDuration(day.target))"

        return Ring(
            fraction: progress.fraction,
            done: progress.done,
            diameter: Self.ringDiameter,
            lineWidth: Self.ringStroke,
            label: value,
            font: .system(size: 18, weight: .bold),
            labelPadding: 8,
            subtitle: caption
        )
        // A new `fraction` on each refresh drives the animation.
        .animation(.easeInOut(duration: 0.4), value: progress.fraction)
        .help(detail)
        .accessibilityLabel(detail)
    }

    // MARK: - Day timeline (first punch → now while open)

    /// Thin wrapper. The timeline lives in `DayTimelineView`, a self-contained
    /// view derived from the `DayResult` plus the injected clock minute.
    private func dayTimeline(_ day: DayResult) -> some View {
        DayTimelineView(
            day: day,
            lunchMinutes: state.settings.lunchMinutes,
            strings: state.strings,
            now: DayCore.minutesSinceMidnight(Date())
        )
    }

    // MARK: - Collapsible section header

    /// Full-width clickable header shared by both collapsible sections. A plain
    /// `DisclosureGroup` animated the popover resize, and SwiftUI then
    /// re-evaluated `minimumScaleFactor` on neighbouring texts (visible rescaling).
    /// A hand-drawn header with `if isExpanded` avoids that layout pass and lets
    /// the whole row toggle the section.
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

    /// Today's punches, expanded by default because the design shows them.
    /// Trailing durations are display-only: pair duration after a clock-out, break
    /// duration before a clock-in. Both use the same wrap arithmetic as
    /// `computeDay`.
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
    /// break length before a clock-in. The first row has none.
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

    // MARK: - Punch (immediate, or inline time editor)

    /// Split primary action, or the inline editor that replaces it. The editor
    /// stays in the popover to avoid a second window. The punch path itself is
    /// untouched (`state.punch(at:nextAction:)`).
    @ViewBuilder
    private func punchSection(_ day: DayResult) -> some View {
        Group {
            if isEditingPunchTime {
                inlinePunchEditor(day)
            } else {
                splitPunchButton(day)
            }
        }
        .animation(.easeInOut(duration: 0.15), value: isEditingPunchTime)
    }

    /// Primary action split in two. The wide segment punches at `Date()` now. The
    /// 36 pt clock segment opens the HH:MM editor. 32 pt is the standard macOS
    /// control height. The shared surface keeps the gradient, inner highlight and
    /// soft shadow of the former single button.
    private func splitPunchButton(_ day: DayResult) -> some View {
        let title = punchButtonTitle(day)
        return HStack(spacing: 0) {
            Button {
                Task { await state.punch(at: Date(), nextAction: day.nextAction) }
            } label: {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PunchSegmentStyle())
            .disabled(state.isPunching)
            .accessibilityLabel(title)

            Rectangle()
                .fill(Color.white.opacity(0.15))
                .frame(width: 1, height: 18)

            Button {
                punchTimeText = DayCore.formatTime(DayCore.minutesSinceMidnight(Date()))
                isEditingPunchTime = true
                // Next run-loop turn: the field exists only after the section swaps.
                DispatchQueue.main.async { timeFieldFocused = true }
            } label: {
                Image(systemName: "clock")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PunchSegmentStyle())
            .disabled(state.isPunching)
            .help(state.strings.choosePunchTime)
            .accessibilityLabel(state.strings.choosePunchTime)
        }
        .frame(height: 32)
        .background(PunchButtonSurface())
        .opacity(state.isPunching ? 0.6 : 1)
    }

    /// Title of the main punch segment. It shows the busy state while punching.
    /// Otherwise it shows the action and the next direction.
    private func punchButtonTitle(_ day: DayResult) -> String {
        if state.isPunching { return state.strings.punching }
        let direction = day.nextAction == "in" ? state.strings.subIn : state.strings.subOut
        return "\(state.strings.punchIn) · \(direction)"
    }

    /// One-row editor: editable HH:MM, an optional warning glyph, Pointer and a
    /// compact Annuler. The primary button's enabled state carries validation, so
    /// the row needs no second or third line.
    /// The row only restyles the controls of the previous popover: dark field,
    /// palette icons and a tinted primary.
    private func inlinePunchEditor(_ day: DayResult) -> some View {
        HStack(spacing: 8) {
            TextField("HH:MM", text: $punchTimeText)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .multilineTextAlignment(.center)
                .foregroundStyle(Palette.textPrimary)
                .frame(width: 80)
                .focused($timeFieldFocused)

            // Fixed-width slot. The warning appears and disappears without moving
            // the buttons or changing the row height.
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

    /// Close the editor first, then punch. The popover must be back to its normal
    /// state before `AppState` reports progress or feedback.
    private func confirmPunch(_ day: DayResult) {
        guard let date = chosenPunchDate else { return }
        let nextAction = day.nextAction
        isEditingPunchTime = false
        timeFieldFocused = false
        Task { await state.punch(at: date, nextAction: nextAction) }
    }

    /// Punch state under the button. It shows the elapsed time since the open punch
    /// while a period is open ("Au travail depuis 5h40"). It shows "Pause"
    /// otherwise. This is the state, not the next punch direction.
    private func punchStateLine(_ day: DayResult) -> some View {
        HStack(spacing: 4) {
            Text(punchStateText(day))
                .fontWeight(.semibold)
                .foregroundStyle(Palette.textPrimary)
        }
        .font(.system(size: 12))
        .lineLimit(1)
        .frame(maxWidth: .infinity)
    }

    private func punchStateText(_ day: DayResult) -> String {
        guard day.open, let openStart = day.openStart else {
            return state.strings.clockedOut
        }
        let elapsed = DayCore.wrapMinutes(
            DayCore.minutesSinceMidnight(Date()) - openStart
        )
        return state.strings.clockedInFor(DayCore.formatDuration(elapsed))
    }

    // MARK: - Lunch return

    /// Hint shown after a lunch clock-out. The rule lives in `ADPCore`.
    /// The row keeps one line, so the popover width stays stable.
    @ViewBuilder
    private func lunchReturnRow(_ day: DayResult) -> some View {
        if let returnMinute = DayCore.lunchReturnMinutes(
            day,
            lunchMinutes: state.settings.lunchMinutes
        ) {
            let time = DayCore.formatTime(returnMinute)
            let isFuture = returnMinute > DayCore.minutesSinceMidnight(Date())

            HStack(spacing: 6) {
                Image(systemName: "fork.knife")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.orange)

                Text(isFuture
                     ? state.strings.lunchReturnAt(time)
                     : state.strings.lunchReturnPast(time))
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if isFuture {
                    lunchReminderControl(returnMinute: returnMinute, dayKey: day.today)
                }
            }
        }
    }

    /// Trailing control of the lunch return row: schedule the reminder, or show
    /// the scheduled time with a small cancel button.
    @ViewBuilder
    private func lunchReminderControl(returnMinute: Int, dayKey: String) -> some View {
        if state.lunchReminderAt == returnMinute {
            HStack(spacing: 4) {
                Text(state.strings.reminderScheduled(DayCore.formatTime(returnMinute)))
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)

                Button {
                    state.dismissLunchReminder()
                } label: {
                    Image(systemName: "xmark.circle")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Palette.textSecondary)
                .help(state.strings.reminderCancel)
            }
        } else {
            Button {
                Task { await state.scheduleLunchReminder(at: returnMinute, dayKey: dayKey) }
            } label: {
                Label(state.strings.remindMe, systemImage: "bell")
                    .font(.system(size: 12))
                    .lineLimit(1)
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .tint(Palette.buttonBlue)
            .fixedSize()
        }
    }

    /// ADP "débit/crédit" balance, only after a valid refresh reports one.
    /// The right side shows the days left in the pay period.
    @ViewBuilder
    private var debitCreditRow: some View {
        if let balance = state.debitCredit {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(state.strings.debitCreditLabel + ":")
                        .foregroundStyle(Palette.textPrimary)
                        .lineLimit(1)

                    Text(balance.text)
                        .monospacedDigit()
                        .foregroundStyle(debitCreditColor(balance.tone))
                        .lineLimit(1)
                }
                .font(.system(size: 13))

                Spacer(minLength: 8)

                Text(periodEndText)
                    .font(.system(size: 13))
                    .monospacedDigit()
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
            }
        }
    }

    /// Deficit is red, balanced is green, surplus is the normal text color.
    private func debitCreditColor(_ tone: DebitCredit.Tone) -> Color {
        switch tone {
        case .deficit: return Palette.danger
        case .balanced: return Palette.green
        case .surplus: return Palette.textPrimary
        }
    }

    /// Days left in the current pay period, in the current language.
    private var periodEndText: String {
        let days = PayPeriod.daysRemaining(now: Date(), calendar: .current)
        switch days {
        case 0: return state.strings.periodEndsToday
        case 1: return state.strings.periodEndsTomorrow
        default: return state.strings.periodEndsIn(days)
        }
    }

    // MARK: - ADP outage

    /// 5xx / timeout: explain, offer a manual retry, never a login button. The
    /// header already carries the orange dot and "ADP indisponible (code)".
    private var outageContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(state.strings.outageDetail(state.status?.httpStatus ?? 0))
                .font(.system(size: 13))
                .foregroundStyle(Palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                Task { await state.refreshNow() }
            } label: {
                HStack(spacing: 6) {
                    if state.isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Palette.textPrimary)
                    }
                    Label(state.strings.retry, systemImage: "arrow.clockwise")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(Palette.buttonBlue)
            .controlSize(.large)
            .disabled(state.isRefreshing)
            .opacity(state.isRefreshing ? 0.7 : 1)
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
            // Deliberately NOT disabled. While a (possibly headless) flow runs, a
            // click must still reveal the in-progress window. A disabled button
            // would make the popover look inactive.
            .opacity(state.isLoggingIn ? 0.7 : 1)
        }
    }

    // MARK: - Save-credential offer

    /// Shown once after a successful MANUAL login. The pair was observed on the
    /// page. Nothing is stored until the user answers.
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
    /// Bindings go through `$state.settings`. Its `didSet` persists and recomputes
    /// the day, so changes stay live.
    private var settingsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            collapsibleHeader(title: state.strings.settings, isExpanded: $showsSettings)

            if showsSettings {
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
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
            }
        }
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

    /// "14:05" when the check happened today, "01/12" otherwise. The row must stay
    /// one line in a 308 pt card.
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

    /// Small, non-interactive build stamp at the end of the settings section. A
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

    /// Opens the ADP landing page (mon.adp.com redbox).
    private func openADP() {
        guard let url = URL(string: AdpClient.referer) else { return }
        NSWorkspace.shared.open(url)
    }
}

// MARK: - Button visuals

/// Surface of the split punch button: continuous corners, a subtle top highlight,
/// a white hairline and a soft shadow. It reads as a real push button on the
/// always-dark card. It is drawn once behind both segments.
private struct PunchButtonSurface: View {
    var body: some View {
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
    }
}

/// One segment of the split punch button. The container owns the surface, so the
/// style only provides the pressed feedback.
private struct PunchSegmentStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.88 : 1)
            .brightness(configuration.isPressed ? -0.05 : 0)
    }
}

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

#Preview("Popover – no punches") {
    PopoverView().environmentObject(previewState())
}

#Preview("Overtime") {
    PopoverView().environmentObject(previewState(punchesAgo: [500, 60, 30]))
}
