// UpdateController.swift — in-app auto-update (Sparkle 2).
//
// The app ships ad-hoc signed and outside the App Store, so Sparkle does the
// update work: it reads `SUFeedURL` from the bundle, verifies the appcast and
// the download against `SUPublicEDKey`, then swaps the bundle in place and
// relaunches. Updates are user-confirmed only: `SUAutomaticallyUpdate` /
// `SUAllowsAutomaticUpdates` are deliberately absent from Info.plist.
//
// The user driver is Sparkle's standard one, used with `userDriverDelegate:
// nil` on purpose: the app is a menu-bar item (LSUIElement) with no Dock icon,
// so gentle scheduled reminders (`requestUserAttention`, Dock badge) would be
// invisible. A scheduled check (once a day) therefore surfaces through
// Sparkle's own standard alert, and nothing installs without the user saying
// yes in that dialog.
//
// The updater is created lazily and stays INERT unless both hold:
//   • the build is not DEBUG (a dev build has no feed to trust),
//   • `SUPublicEDKey` is present and non-empty (a keyless build must not
//     accept unsigned updates).
//
// The controller exposes keys only (a `Status` case, a `Date`): the popover
// localizes them through `Strings`, so no user-facing text lives here.
//
// Never log feed URLs or any credential: `logLine` is a plain stdout sink.

import Combine
import Foundation
import Sparkle

@MainActor
final class UpdateController: NSObject, ObservableObject {

    /// What the popover's status line should say. The view maps each case to a
    /// `Strings` entry; `checking` is carried by `isChecking` instead.
    enum Status {
        /// No check has completed yet in this session.
        case idle
        /// Sparkle answered "you already run the newest version".
        case upToDate
        /// A newer version is offered to the user.
        case updateAvailable
        /// DEBUG build, or no EdDSA public key in the bundle.
        case unavailable
        /// The bundle runs from a mounted volume Sparkle cannot replace.
        case moveToApplications
        /// The check aborted (network, feed, or signature failure).
        case failed
    }

    // MARK: - Published state

    /// False when this build must not update itself (see the file header).
    @Published private(set) var isAvailable: Bool
    /// True between `checkForUpdates()` and the end of the update cycle.
    @Published private(set) var isChecking = false
    /// Sparkle's own `lastUpdateCheckDate`, persisted across launches.
    @Published private(set) var lastCheckDate: Date?
    /// Mirrors `SPUUpdater.canCheckForUpdates` (false while a check runs).
    @Published private(set) var canCheck = false
    /// Localization key for the status line.
    @Published private(set) var statusText: Status = .idle

    // MARK: - Private state

    /// One updater per process. `SPUStandardUpdaterController` must not be
    /// started twice, and SwiftUI may recreate the popover's view hierarchy
    /// between openings — the shared instance keeps `startUpdater()` and the
    /// published state single. Created by `AppDelegate` at launch so scheduled
    /// checks run even if the popover is never opened.
    static let shared = UpdateController()

    /// nil in an inert build: no Sparkle object is even allocated there.
    private var controller: SPUStandardUpdaterController?
    private var cancellables: Set<AnyCancellable> = []

    /// Read-only volume check: Sparkle can download an update but can never
    /// replace the running bundle there, so the attempt is refused up front.
    private static let readOnlyVolumePrefix = "/Volumes/"

    // MARK: - Lifecycle

    override private init() {
        isAvailable = Self.isConfigured
        super.init()

        guard isAvailable else {
            statusText = .unavailable
            logLine("[update] updater inert: \(Self.inertReason)")
            return
        }

        // `startingUpdater: false` then an explicit `startUpdater()`: the
        // delegate is already wired when the first (scheduled) check runs.
        // `userDriverDelegate: nil` keeps Sparkle's standard user driver: the
        // app has no Dock icon, so gentle reminders would go unseen.
        let controller = SPUStandardUpdaterController(
            startingUpdater: false,
            updaterDelegate: self,
            userDriverDelegate: nil
        )
        self.controller = controller
        controller.startUpdater()

        lastCheckDate = controller.updater.lastUpdateCheckDate
        canCheck = controller.updater.canCheckForUpdates

        // KVO → @Published, so the SwiftUI button follows Sparkle's own state
        // (it turns false while a check is in flight).
        controller.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main)
            .sink { [weak self] value in self?.canCheck = value }
            .store(in: &cancellables)

        controller.updater.publisher(for: \.lastUpdateCheckDate)
            .receive(on: RunLoop.main)
            .sink { [weak self] date in self?.lastCheckDate = date }
            .store(in: &cancellables)

        logLine("[update] updater started (scheduled checks enabled)")
    }

    // MARK: - Actions

    /// User-initiated check. Refuses before Sparkle sees the request when the
    /// app runs from a mounted volume.
    func checkForUpdates() {
        guard isAvailable, let controller else { return }

        if isRunningFromReadOnlyVolume {
            statusText = .moveToApplications
            logLine("[update] check refused: bundle is on a read-only volume")
            return
        }

        // `canCheckForUpdates` is false while another check is in flight.
        guard controller.updater.canCheckForUpdates else { return }

        isChecking = true
        statusText = .idle
        controller.checkForUpdates(nil)
    }

    // MARK: - Configuration

    /// Both conditions of the header, in one place, so `isAvailable` and the
    /// log line can never disagree.
    private static var isConfigured: Bool {
        #if DEBUG
        return false
        #else
        return !publicKey.isEmpty
        #endif
    }

    private static var publicKey: String {
        (Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String) ?? ""
    }

    private static var inertReason: String {
        #if DEBUG
        return "debug build"
        #else
        return "SUPublicEDKey missing from Info.plist"
        #endif
    }

    /// `/Volumes/...` is a DMG or an external disk: Sparkle's installer needs a
    /// writable parent directory.
    private var isRunningFromReadOnlyVolume: Bool {
        Bundle.main.bundleURL.path.hasPrefix(Self.readOnlyVolumePrefix)
    }
}

// MARK: - Sparkle delegates

extension UpdateController: SPUUpdaterDelegate {

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        // Version strings only: the enclosure URL may carry a token.
        logLine("[update] valid update found: \(item.displayVersionString)")
        statusText = .updateAvailable
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
        statusText = Self.status(forNoUpdateFound: error)
    }

    /// Splits "nothing to install" from "the check failed".
    ///
    /// Sparkle reports every un-installable appcast here, with the reason in
    /// `SPUNoUpdateFoundReasonKey`. Only "already on the latest version" (and
    /// the benign "running newer than the feed") may claim `.upToDate`: before
    /// the first release lands, `SUFeedURL` answers 404 and the row must not
    /// read "Up to date". A missing or unreadable reason keeps `.upToDate`
    /// rather than inventing a failure.
    private static func status(forNoUpdateFound error: Error) -> Status {
        let userInfo = (error as NSError).userInfo
        guard let raw = userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber,
              let reason = SPUNoUpdateFoundReason(rawValue: raw.int32Value)
        else { return .upToDate }

        switch reason {
        case .onLatestVersion, .onNewerThanLatestVersion:
            return .upToDate
        default:
            // Unknown reason, OS too old/new, hardware unsupported: there IS a
            // newer version, this Mac just cannot install it.
            return .failed
        }
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        isChecking = false
        lastCheckDate = updater.lastUpdateCheckDate
        if error == nil {
            logLine("[update] update cycle finished")
        } else {
            logLine("[update] update cycle finished with an error")
        }
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        // The user cancelling an install lands here too: keep a status the user
        // already saw rather than overwriting it with a failure.
        if statusText != .upToDate && statusText != .updateAvailable {
            statusText = .failed
        }
    }
}
