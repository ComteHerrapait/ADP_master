// PopoverHostView.swift — root of the menu-bar popover: page routing, motion
// and content-height measurement.
//
// Pages drill in from Main: Main → Settings → ADP account. The router owns the
// active page and the slide transition. Forward navigation slides the new page
// in from the trailing edge. Back navigation reverses the slide. The outgoing
// page slides away and fades.
//
// A transition has two phases. `preparing` lays out the new page offscreen and
// measures its height. `sliding` animates the slide and reports the measured
// height to the app delegate in the same update. The delegate bridges that
// height to `NSPopover.contentSize` with the same duration. Reduce Motion
// replaces the slide with a short cross-fade.

import ADPCore
import AppKit
import SwiftUI

/// Fixed dimensions shared by the popover host and the settings pages.
enum PopoverMetrics {
    static let width: CGFloat = 340
}

/// Pages reachable inside the popover.
enum PopoverPage: Hashable {
    case main
    case settings
    case account

    /// Page depth. A higher depth is a forward navigation.
    var depth: Int {
        switch self {
        case .main: return 0
        case .settings: return 1
        case .account: return 2
        }
    }
}

/// Direction of the current page transition.
enum PopoverDirection {
    case forward
    case back
}

/// Phase of a page transition.
enum PopoverTransitionPhase: Equatable {
    /// No transition runs. The active page is settled.
    case idle
    /// The new page is laid out offscreen for height measurement.
    case preparing
    /// Slide, fade and popover height resize run together.
    case sliding
}

/// Motion tuning shared by SwiftUI and AppKit.
enum PopoverMotion {
    /// One tuning constant for the slide, the fade and the AppKit resize.
    static let duration: Double = 0.35
    /// Reduced Motion uses a short cross-fade.
    static let reduceMotionDuration: Double = duration * 0.5

    /// Smooth curve without bounce for the slide.
    static var slide: Animation {
        .smooth(duration: duration)
    }

    /// Animation for a page change.
    static func animation(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: reduceMotionDuration) : slide
    }

    /// Duration for `NSPopover.contentSize` animation.
    static func resolvedDuration(reduceMotion: Bool) -> TimeInterval {
        reduceMotion ? reduceMotionDuration : duration
    }
}

/// Navigation state of the popover. The app delegate owns the router for the
/// current popover. Views call the navigation methods.
@MainActor
final class PopoverRouter: ObservableObject {

    /// Active page.
    @Published private(set) var page: PopoverPage
    /// Previous page while its exit animation runs.
    @Published private(set) var outgoing: PopoverPage?
    /// Direction of the active transition.
    @Published private(set) var direction: PopoverDirection = .forward
    /// Phase of the active transition.
    @Published private(set) var phase: PopoverTransitionPhase = .idle
    /// True while the inline punch-time editor is open on Main. Esc cancels
    /// that editor before it closes the popover.
    @Published var isEditingPunchTime = false

    /// Serial for the active transition. Stale completion work checks it.
    private var transitionToken = 0

    init(page: PopoverPage = .main) {
        self.page = page
    }

    /// Moves to `target`. Deeper targets slide forward. Shallower targets slide
    /// back. A same-page call does nothing.
    func navigate(to target: PopoverPage) {
        guard target != page else { return }

        // Retire an unfinished transition before starting the next one.
        transitionToken += 1
        outgoing = nil
        phase = .idle

        let previous = page
        direction = target.depth > previous.depth ? .forward : .back
        outgoing = previous
        page = target
        phase = .preparing
    }

    /// Starts the slide after the new page has a measured height. The host
    /// calls this once the preparing layout reports the new height. Only this
    /// phase change animates; preparing and completion are immediate, so the
    /// removed page cannot cross-fade again at the end.
    func beginSlide(reduceMotion: Bool) {
        guard phase == .preparing else { return }
        withAnimation(PopoverMotion.animation(reduceMotion: reduceMotion)) {
            phase = .sliding
        }

        let token = transitionToken
        let duration = PopoverMotion.resolvedDuration(reduceMotion: reduceMotion)
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            guard let self, self.transitionToken == token, self.phase == .sliding else {
                return
            }
            self.outgoing = nil
            self.phase = .idle
        }
    }

    /// Moves one level back. Main has no parent.
    func goBack() {
        switch page {
        case .main:
            break
        case .settings:
            navigate(to: .main)
        case .account:
            navigate(to: .settings)
        }
    }
}

/// Root view hosted by the popover.
struct PopoverHostView: View {

    @ObservedObject var router: PopoverRouter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Reports the active page height to the app delegate.
    let onHeightChange: (CGFloat) -> Void

    /// Last measured height of the active page.
    @State private var measuredHeight: CGFloat = 0

    var body: some View {
        ZStack(alignment: .top) {
            Palette.background

            if let outgoing = router.outgoing {
                pageView(outgoing)
                    .offset(x: outgoingOffset)
                    .opacity(outgoingOpacity)
                    .allowsHitTesting(false)
            }

            pageView(router.page)
                .offset(x: currentOffset)
                .opacity(currentOpacity)
                .allowsHitTesting(router.phase == .idle)
        }
        .frame(width: PopoverMetrics.width, alignment: .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
        .preferredColorScheme(.dark)
        .environmentObject(router)
        .onPreferenceChange(PageHeightKey.self) { heights in
            guard let height = heights[router.page] else { return }
            measuredHeight = height
            switch router.phase {
            case .preparing:
                // The new page has its layout. Start the slide on the next
                // run-loop turn so the preparing frame is committed first.
                let page = router.page
                DispatchQueue.main.async {
                    guard router.page == page else { return }
                    router.beginSlide(reduceMotion: reduceMotion)
                }
            case .sliding, .idle:
                onHeightChange(height)
            }
        }
        .onChange(of: router.phase) { _, phase in
            guard phase == .sliding, measuredHeight > 0 else { return }
            onHeightChange(measuredHeight)
        }
    }

    /// Page content, wrapped with its height reporter.
    @ViewBuilder
    private func pageView(_ page: PopoverPage) -> some View {
        measured(page) {
            switch page {
            case .main:
                PopoverView()
            case .settings:
                SettingsView()
            case .account:
                AccountSettingsView()
            }
        }
        .frame(width: PopoverMetrics.width, alignment: .top)
    }

    /// Adds a background geometry reader. The reader reports the page height
    /// without changing the page layout.
    private func measured<Content: View>(
        _ page: PopoverPage,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: PageHeightKey.self,
                        value: [page: proxy.size.height]
                    )
                }
            )
    }

    // MARK: - Slide and fade offsets

    /// Incoming page starts offscreen on the trailing edge for forward
    /// navigation, or the leading edge for back navigation.
    private var currentOffset: CGFloat {
        guard !reduceMotion, router.phase == .preparing else { return 0 }
        return router.direction == .forward ? PopoverMetrics.width : -PopoverMetrics.width
    }

    /// Reduce Motion cross-fades the incoming page in.
    private var currentOpacity: Double {
        reduceMotion && router.phase == .preparing ? 0 : 1
    }

    /// Outgoing page exits on the opposite edge while it fades out.
    private var outgoingOffset: CGFloat {
        guard !reduceMotion, router.phase == .sliding else { return 0 }
        return router.direction == .forward ? -PopoverMetrics.width : PopoverMetrics.width
    }

    /// The outgoing page fades out as it slides away, in both directions.
    private var outgoingOpacity: Double {
        router.phase == .sliding ? 0 : 1
    }
}

/// Height of each rendered page, keyed by page.
private struct PageHeightKey: PreferenceKey {
    static var defaultValue: [PopoverPage: CGFloat] { [:] }

    static func reduce(
        value: inout [PopoverPage: CGFloat],
        nextValue: () -> [PopoverPage: CGFloat]
    ) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}
