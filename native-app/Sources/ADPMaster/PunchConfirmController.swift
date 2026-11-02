// PunchConfirmController.swift — transient confirmation window for a punch.
//
// The popover's Pointer button no longer punches straight away: it opens this
// ~380×200 window, which shows the predicted direction (Entrée / Sortie) and an
// editable HH:MM defaulting to "now". ADP stores whatever `entryDateTime` is
// sent (truncated to the minute), so editing the time corrects a forgotten,
// early or late punch.
//
// Reusable by design: `AppState.startPunchFlow()` calls it today; the macOS
// widget's confirm-gated Punch button will call the exact same controller.
//
// No ADP call happens here — the controller only composes a `Date` and hands it
// back, so `AppState` keeps a single punch path (success / reconcile / login).

import ADPCore
import AppKit
import SwiftUI

/// What the user did with the confirmation window.
enum PunchDecision: Equatable {
    /// Chosen instant (today's local date + the edited HH:MM, seconds = 0).
    case confirm(Date)
    /// Annuler, Esc, or closing the window.
    case cancel
}

@MainActor
final class PunchConfirmController: NSObject, NSWindowDelegate {

    private static let contentSize = NSSize(width: 380, height: 200)

    /// "in" / "out" — the direction predicted when the window opened.
    private let direction: String
    /// Initial text of the time field, "HH:MM" local.
    private let initialTime: String
    /// Raw ISO of the last punch of the day (warning anchor), nil on a fresh day.
    private let lastPunchISO: String?
    private let strings: Strings
    private let completion: (PunchDecision?) -> Void

    private var window: NSWindow?
    /// Finish runs at most once (confirm, cancel, or manual close).
    private var didComplete = false

    // MARK: - Init

    init(
        direction: String,
        initialTime: String,
        lastPunchISO: String?,
        strings: Strings,
        completion: @escaping (PunchDecision?) -> Void
    ) {
        self.direction = direction
        self.initialTime = initialTime
        self.lastPunchISO = lastPunchISO
        self.strings = strings
        self.completion = completion
        super.init()
    }

    // MARK: - Presentation

    func show() {
        guard !didComplete else { return }
        if window != nil {
            bringToFront()
            return
        }

        let view = PunchConfirmView(
            direction: direction,
            initialTime: initialTime,
            lastPunchISO: lastPunchISO,
            strings: strings,
            onConfirm: { [weak self] date in
                self?.finish(.confirm(date))
            },
            onCancel: { [weak self] in
                self?.finish(.cancel)
            }
        )

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.contentSize),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = strings.confirmPunchTitle
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.delegate = self
        self.window = window

        NSApp.activate(ignoringOtherApps: true)
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    /// Already open (Pointer pressed twice): just raise it.
    func bringToFront() {
        guard let window else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: - Date composition

    /// Today's local date + `minutes` since midnight, seconds zeroed.
    ///
    /// The date is always *today*: an HH:MM later than the current time is still
    /// applied to today (no "yesterday" guessing) — deliberately simple, and
    /// consistent with what the server stores (`entryDateTime` verbatim,
    /// truncated to the minute). DST gaps can make a wall-clock time
    /// non-existent; `Calendar` then yields nil and the view keeps rejecting it.
    static func composeDate(
        minutes: Int,
        now: Date = Date(),
        calendar: Calendar = .current,
        timeZone: TimeZone = .current
    ) -> Date? {
        guard (0...1439).contains(minutes) else { return nil }
        var cal = calendar
        cal.timeZone = timeZone
        var parts = cal.dateComponents([.year, .month, .day], from: now)
        parts.hour = minutes / 60
        parts.minute = minutes % 60
        parts.second = 0
        parts.nanosecond = 0
        return cal.date(from: parts)
    }

    // MARK: - Teardown

    private func finish(_ decision: PunchDecision?) {
        guard !didComplete else { return }
        didComplete = true

        // Close first: the punch must start only after the window is gone.
        if let window {
            window.delegate = nil
            window.orderOut(nil)
            window.close()
        }
        window = nil

        let completion = self.completion
        // Async: let this controller unwind (and be released) before AppState reacts.
        DispatchQueue.main.async {
            completion(decision)
        }
    }

    func windowWillClose(_ notification: Notification) {
        // Manual close = cancel.
        finish(.cancel)
    }
}

// MARK: - View

/// Small form: direction line, editable HH:MM, inline validation/warning, and
/// Pointer / Annuler. All text comes from `Strings` (FR default, EN toggle).
struct PunchConfirmView: View {

    let direction: String
    let lastPunchISO: String?
    let strings: Strings
    let onConfirm: (Date) -> Void
    let onCancel: () -> Void

    @State private var timeText: String
    /// The window closes on confirm, so this only guards a double-click race.
    @State private var isSubmitting = false
    @FocusState private var timeFocused: Bool

    init(
        direction: String,
        initialTime: String,
        lastPunchISO: String?,
        strings: Strings,
        onConfirm: @escaping (Date) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.direction = direction
        self.lastPunchISO = lastPunchISO
        self.strings = strings
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        _timeText = State(initialValue: initialTime)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(strings.confirmPunchDirection(direction))
                .font(.headline)

            HStack(spacing: 10) {
                Text(strings.punchTimeLabel)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 12)
                TextField("HH:MM", text: $timeText)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .multilineTextAlignment(.center)
                    .frame(width: 80)
                    .focused($timeFocused)
                    .onSubmit(confirmIfPossible)
            }

            messageLine

            Spacer(minLength: 0)

            HStack(spacing: 10) {
                Spacer()
                Button(strings.cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(strings.punchIn) {
                    confirmIfPossible()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(chosenDate == nil || isSubmitting)
            }
        }
        .padding(18)
        .frame(width: 380, height: 200, alignment: .topLeading)
        .onAppear {
            // Next run-loop turn: the controller orders the window front right
            // after installing this view, and focus only sticks on a key window.
            DispatchQueue.main.async { timeFocused = true }
        }
    }

    // MARK: - Validation

    /// Strict "HH:MM" → minutes since midnight (settings-grade parser).
    private var parsedMinutes: Int? {
        AppSettings.parseHHMM(timeText)
    }

    private var chosenDate: Date? {
        guard let minutes = parsedMinutes else { return nil }
        return PunchConfirmController.composeDate(minutes: minutes)
    }

    /// True when the chosen instant precedes the last punch of the day. Compares
    /// instants, so it stays correct across the midnight/DST edge cases the
    /// minute arithmetic would miss.
    private var isBeforeLastPunch: Bool {
        guard let chosenDate,
              let lastPunchISO,
              let lastPunch = DayCore.parseISO(lastPunchISO)
        else { return false }
        return chosenDate < lastPunch
    }

    /// One fixed-height row: red error, orange non-blocking warning, or nothing.
    @ViewBuilder
    private var messageLine: some View {
        Group {
            if chosenDate == nil {
                Text(strings.invalidTime)
                    .foregroundStyle(.red)
            } else if isBeforeLastPunch {
                Text(strings.timeBeforeLastWarning)
                    .foregroundStyle(.orange)
            } else {
                Color.clear
            }
        }
        .font(.caption)
        .frame(height: 16, alignment: .leading)
    }

    private func confirmIfPossible() {
        guard !isSubmitting, let date = chosenDate else { return }
        isSubmitting = true
        onConfirm(date)
    }
}
