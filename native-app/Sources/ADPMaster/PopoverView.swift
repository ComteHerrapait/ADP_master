// PopoverView.swift — the menu-bar popover (fixed 340 pt wide).
//
// The visual language comes from docs/designs/punch-assist-revised-popover.html.
// The card is always dark on the fixed `Palette` (ADPCore/Theme.swift). It holds
// a 112 pt ring hero, a thin day timeline, a split punch button with the live
// state under it, the lunch return and balance lines, and a footer.
// Settings open as drill-in pages in the same popover (SettingsView.swift).
//
// Order: status line, save banner, ring hero, day timeline, punch button and
// state line, lunch return row, debit/credit balance, footer.
//
// The view is forced dark. The design has one appearance, so system light mode
// must not recolor it.
//
// All text comes from `state.strings` (FR default, EN toggle in Settings).
//
// The visualizations are pure derived views of the same `DayResult`. They
// recompute no rule. The per-row durations only feed the timeline labels; they
// mirror `DayCore.computeDay` arithmetic and do not replace it. The lunch gap
// comes from `DayResult.lunchGapIndex`.

import ADPCore
import AppKit
import SwiftUI

struct PopoverView: View {

    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var router: PopoverRouter

    /// Inline punch-time editor. It replaces the Pointer button. The popover is
    /// the app's only manual punch path.
    @State private var isEditingPunchTime = false
    @State private var punchTimeText = "HH:MM"
    @FocusState private var timeFieldFocused: Bool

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

            footer
        }
        .padding(16)
        .frame(width: PopoverMetrics.width, alignment: .leading)
        .background(Palette.background)
        .preferredColorScheme(.dark)
        .onAppear {
            router.isEditingPunchTime = isEditingPunchTime
        }
        .onChange(of: isEditingPunchTime) { _, editing in
            router.isEditingPunchTime = editing
        }
        .onDisappear {
            router.isEditingPunchTime = false
        }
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
            .accessibilityLabel(state.strings.refresh)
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
            .accessibilityLabel(state.strings.cancel)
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
                .foregroundStyle(Palette.textSecondary)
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
                .accessibilityLabel(state.strings.reminderCancel)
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

    // MARK: - Footer

    /// Footer row: ADP link on the leading edge, ellipsis menu on the trailing
    /// edge. The link opens the ADP landing page with an external-link glyph.
    /// The menu holds Settings and Quit with their shortcuts. The row stays on
    /// one line.
    private var footer: some View {
        HStack(alignment: .center, spacing: 12) {
            Button {
                openADP()
            } label: {
                HStack(spacing: 4) {
                    Text(state.strings.openAdp)
                        .lineLimit(1)
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 11, weight: .medium))
                }
                .font(.system(size: 13))
                .foregroundStyle(Palette.link)
                .fixedSize()
            }
            .buttonStyle(.plain)
            .help(state.strings.openAdp)

            Spacer(minLength: 4)

            Menu {
                Button(state.strings.settingsMenuItem) {
                    router.navigate(to: .settings)
                }
                .keyboardShortcut(",", modifiers: .command)

                Button(state.strings.quit) {
                    NSApp.terminate(nil)
                }
                .keyboardShortcut("q", modifiers: .command)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.textSecondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(state.strings.moreActions)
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

// MARK: - Previews

#Preview("Signed out") {
    PopoverView()
        .environmentObject(previewState(valid: false))
        .environmentObject(PopoverRouter())
}

#Preview("Clocked in") {
    PopoverView()
        .environmentObject(previewState(punchesAgo: [180]))
        .environmentObject(PopoverRouter())
}

#Preview("After lunch") {
    PopoverView()
        .environmentObject(previewState(punchesAgo: [300, 120, 60]))
        .environmentObject(PopoverRouter())
}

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
    PopoverView()
        .environmentObject(previewState())
        .environmentObject(PopoverRouter())
}

#Preview("Overtime") {
    PopoverView()
        .environmentObject(previewState(punchesAgo: [500, 60, 30]))
        .environmentObject(PopoverRouter())
}
