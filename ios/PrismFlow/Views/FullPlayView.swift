import Observation
import SwiftUI
#if canImport(UIKit)
import QuartzCore
import UIKit
#endif

// MARK: - Next-Vsync Post-Commit Scheduler (120Hz ProMotion Frame-0 Guarantee)

/// Schedules a single-shot `@MainActor` callback strictly on the next display vsync
/// AFTER `kCFRunLoopBeforeWaiting` / `CA::Transaction::commit()` flushes Frame 0 so
/// newly mounted views & overlays always render their start keyframe before springs launch.
@MainActor
internal enum PrismNextFrameScheduler {
    #if canImport(UIKit)
    @MainActor
    private final class DisplayLinkTicket: NSObject {
        private var action: (@MainActor () -> Void)?
        private var displayLink: CADisplayLink?
        private var onComplete: (@MainActor (ObjectIdentifier) -> Void)?

        init(
            action: @escaping @MainActor () -> Void,
            onComplete: @escaping @MainActor (ObjectIdentifier) -> Void
        ) {
            self.action = action
            self.onComplete = onComplete
            super.init()
            let link = CADisplayLink(target: self, selector: #selector(handleFrame(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            self.displayLink = link
        }

        @objc private func handleFrame(_ sender: CADisplayLink) {
            displayLink?.invalidate()
            displayLink = nil
            let callback = action
            action = nil
            let cleanup = onComplete
            onComplete = nil
            cleanup?(ObjectIdentifier(self))
            callback?()
        }
    }

    private static var activeTickets: [ObjectIdentifier: DisplayLinkTicket] = [:]
    #endif

    internal static func schedule(_ action: @escaping @MainActor () -> Void) {
        #if canImport(UIKit)
        let ticket = DisplayLinkTicket(action: action) { id in
            activeTickets.removeValue(forKey: id)
        }
        activeTickets[ObjectIdentifier(ticket)] = ticket
        #else
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 16_000_000)
            action()
        }
        #endif
    }
}

// MARK: - Deterministic Shared FullPlay Cover Layout & Pager Metrics

public struct FullPlayCoverLayout: Equatable, Sendable {
    public let coverSize: CGFloat
    public let topPadding: CGFloat
    public let coverRect: CGRect
}

public enum FullPlayLayoutMetrics {
    public static let headerHeight: CGFloat = 54
    public static let topBreathingPadding: CGFloat = 6

    public static func coverSize(containerSize: CGSize, compact: Bool) -> CGFloat {
        let reserved: CGFloat = compact ? 236 : 356
        return min(
            max(min(containerSize.height - reserved, containerSize.width - 48), 160),
            368
        )
    }

    public static func coverLayout(in rootSize: CGSize, compact: Bool = false) -> FullPlayCoverLayout {
        let headerTotal = topBreathingPadding + headerHeight
        let pageHeight = max(rootSize.height - headerTotal, 300)
        let artSize = coverSize(containerSize: CGSize(width: rootSize.width, height: pageHeight), compact: compact)
        let fixedBelowCover: CGFloat = compact ? 236 : 348
        let topPadding = max(8, min(36, (pageHeight - artSize - fixedBelowCover) * 0.42))
        let x = (rootSize.width - artSize) * 0.5
        let y = headerTotal + topPadding
        return FullPlayCoverLayout(
            coverSize: artSize,
            topPadding: topPadding,
            coverRect: CGRect(x: x, y: y, width: artSize, height: artSize)
        )
    }

    public static func estimatedCoverRect(in rootSize: CGSize) -> CGRect {
        coverLayout(in: rootSize, compact: false).coverRect
    }

    /// Exact resting `FullPlayArtworkView` rect in `"PrismRootSpace"`, matching `FullPlayView`'s
    /// `coverPage` geometry to sub-point precision across SE, Pro, Pro Max, and landscape layouts.
    public static func coverRectInRootSpace(
        rootSize: CGSize,
        safeAreaInsets: EdgeInsets = EdgeInsets(),
        compact: Bool = false
    ) -> CGRect {
        let fullWidth = rootSize.width + safeAreaInsets.leading + safeAreaInsets.trailing
        let fullHeight = rootSize.height + safeAreaInsets.top + safeAreaInsets.bottom
        let isWide = fullWidth >= 560 && fullWidth > fullHeight
        let horizontalInset: CGFloat = isWide ? max(safeAreaInsets.leading, safeAreaInsets.trailing) : 0
        let safeContentWidth = max(fullWidth - horizontalInset * 2, 240)
        let safeContentHeight = max(rootSize.height, 300)
        let pageWidth = compact ? safeContentWidth * 0.49 : safeContentWidth
        let layout = coverLayout(
            in: CGSize(width: pageWidth, height: safeContentHeight),
            compact: compact
        )
        let artSize = layout.coverSize
        let x = (pageWidth - artSize) * 0.5 + (horizontalInset - safeAreaInsets.leading)
        let y = topBreathingPadding + headerHeight + layout.topPadding
        return CGRect(x: x, y: y, width: artSize, height: artSize)
    }

    /// Deterministic fallback rect for `LiquidGlassDock`'s leading-left 44x44 artwork slot
    /// in `"PrismRootSpace"` before the first preference pass reports.
    public static func fallbackDockCoverRectInRootSpace(
        rootSize: CGSize,
        safeAreaInsets: EdgeInsets = EdgeInsets(),
        chromeBottomPadding: CGFloat? = nil
    ) -> CGRect {
        let resolvedBottomPadding = chromeBottomPadding ?? (
            safeAreaInsets.bottom >= 20
                ? PrismMetrics.chromeBottomMarginFaceID
                : PrismMetrics.chromeBottomMarginCompact
        )
        let coverSide: CGFloat = 44
        let x: CGFloat = 26
        let y = rootSize.height
            + safeAreaInsets.bottom
            - resolvedBottomPadding
            - PrismMetrics.navigationHeight
            - PrismMetrics.chromeGap
            - PrismMetrics.dockHeight
            + (PrismMetrics.dockHeight - coverSide) * 0.5
        return CGRect(x: x, y: y, width: coverSide, height: coverSide)
    }
}

// MARK: - Apple Music Shared-Element Hero Cover Flight Metrics (Pure & Testable)

public enum FullPlayHeroCoverMetrics: Sendable {
    /// Fixed analytic shadow parameters kept constant across all 120Hz frames so CoreAnimation
    /// never re-renders the Gaussian blur kernel every 8.3ms; only layer alpha fades (`0.0...1.0`).
    public static let fixedShadowColorOpacity: Double = 0.34
    public static let fixedShadowRadius: CGFloat = 14.0
    public static let fixedShadowY: CGFloat = 7.0

    public struct FrameState: Equatable, Sendable {
        public let centerX: CGFloat
        public let centerY: CGFloat
        public let size: CGFloat
        public let scale: CGFloat
        public let visualCornerRadius: CGFloat
        public let unscaledCornerRadius: CGFloat
        public let shadowOpacityFactor: Double
        public let shadowOpacity: Double
        public let shadowRadius: CGFloat
        public let shadowY: CGFloat

        public init(
            centerX: CGFloat,
            centerY: CGFloat,
            size: CGFloat,
            scale: CGFloat,
            visualCornerRadius: CGFloat,
            unscaledCornerRadius: CGFloat,
            shadowOpacityFactor: Double,
            shadowOpacity: Double,
            shadowRadius: CGFloat,
            shadowY: CGFloat
        ) {
            self.centerX = centerX
            self.centerY = centerY
            self.size = size
            self.scale = scale
            self.visualCornerRadius = visualCornerRadius
            self.unscaledCornerRadius = unscaledCornerRadius
            self.shadowOpacityFactor = shadowOpacityFactor
            self.shadowOpacity = shadowOpacity
            self.shadowRadius = shadowRadius
            self.shadowY = shadowY
        }
    }

    public static let maxRubberBandProgress: CGFloat = 1.04

    /// Computes GPU-fast, zero-layout-pass transform parameters mapping `progress` (`0.0 = Dock`,
    /// `1.0 = FullPlay`, `1.0...1.04 = gentle upward rubber-band`) between `dockRect` and `fullRect`.
    public static func interpolate(
        progress: CGFloat,
        dockRect: CGRect,
        fullRect: CGRect,
        dockCornerRadius: CGFloat = 10,
        fullCornerRadius: CGFloat = 18
    ) -> FrameState {
        let safeP: CGFloat = progress.isFinite
            ? min(max(progress, 0.0), maxRubberBandProgress)
            : 0.0
        let t = min(safeP, 1.0)
        let overshoot = max(0.0, safeP - 1.0)

        let dockMidX = dockRect.midX.isFinite ? dockRect.midX : 48
        let dockMidY = dockRect.midY.isFinite ? dockRect.midY : 680
        let fullMidX = fullRect.midX.isFinite ? fullRect.midX : 200
        let fullMidY = fullRect.midY.isFinite ? fullRect.midY : 250

        let dockSide = (dockRect.width.isFinite && dockRect.width > 1) ? dockRect.width : 44
        let fullSide = (fullRect.width.isFinite && fullRect.width > 1) ? fullRect.width : 280

        let safeDockRadius = dockCornerRadius.isFinite ? max(0, dockCornerRadius) : 10
        let safeFullRadius = fullCornerRadius.isFinite ? max(0, fullCornerRadius) : 18

        let baseCenterX = dockMidX + (fullMidX - dockMidX) * t
        let baseCenterY = dockMidY + (fullMidY - dockMidY) * t
        let baseSize = dockSide + (fullSide - dockSide) * t

        // Slight gentle overscale & upward float strictly above 1.0 during upward rubber-banding
        let size = baseSize * (1.0 + overshoot * 0.5)
        let centerX = baseCenterX
        let centerY = baseCenterY - overshoot * fullSide * 0.65

        let scale = size / max(fullSide, 1.0)
        let visualCornerRadius = safeDockRadius + (safeFullRadius - safeDockRadius) * t
        let unscaledCornerRadius = visualCornerRadius / max(scale, 0.05)

        let shadowOpacityFactor = Double(t)
        let shadowOpacity = fixedShadowColorOpacity * shadowOpacityFactor

        return FrameState(
            centerX: centerX,
            centerY: centerY,
            size: size,
            scale: scale,
            visualCornerRadius: visualCornerRadius,
            unscaledCornerRadius: unscaledCornerRadius,
            shadowOpacityFactor: shadowOpacityFactor,
            shadowOpacity: shadowOpacity,
            shadowRadius: fixedShadowRadius,
            shadowY: fixedShadowY
        )
    }

    /// Computes vertical FullPlay sheet offset from single-scalar `progress`:
    /// `(1.0 - p) * screenHeight` across `0.0...1.0`, and gentle `-((p - 1.0) * screenHeight * 0.22)`
    /// upward rubber-band for `p > 1.0`.
    public static func sheetOffsetY(progress: CGFloat, screenHeight: CGFloat) -> CGFloat {
        let safeHeight = (screenHeight.isFinite && screenHeight > 0) ? screenHeight : 844
        let safeP = progress.isFinite
            ? min(max(progress, 0.0), maxRubberBandProgress)
            : 0.0
        if safeP <= 1.0 {
            return (1.0 - safeP) * safeHeight
        }
        return -((safeP - 1.0) * safeHeight * 0.22)
    }
}

public enum FullPlayPagerMetrics: Sendable {
    public static let queuePage = 0
    public static let coverPage = 1
    public static let lyricsPage = 2
    public static let pageCount = 3

    /// Axis-lock predicate for horizontal Queue <-> Cover <-> Lyrics paging so vertical scrolling
    /// inside Queue and Lyrics `ScrollView`s stays 100% finger-sticky at 120Hz.
    public static func horizontalAxisLocked(
        velocityX: CGFloat,
        velocityY: CGFloat,
        translationX: CGFloat,
        translationY: CGFloat
    ) -> Bool {
        let velLocked = abs(velocityX) > abs(velocityY) * 1.15 && abs(velocityX) > 12
        let transLocked = abs(translationX) > abs(translationY) * 1.15 && abs(translationX) > 4
        return velLocked || transLocked
    }

    /// Soft edge rubber-banding at Queue (0) leading edge and Lyrics (2) trailing edge.
    public static func rubberBandedDragOffset(
        rawTranslationX: CGFloat,
        currentPage: Int,
        pageWidth: CGFloat
    ) -> CGFloat {
        let safeWidth = max(pageWidth, 1)
        if (currentPage <= queuePage && rawTranslationX > 0)
            || (currentPage >= lyricsPage && rawTranslationX < 0) {
            return rawTranslationX * 0.24
        }
        return min(max(rawTranslationX, -safeWidth * 1.15), safeWidth * 1.15)
    }

    /// Resolves destination page on horizontal pan release using distance + flick velocity.
    public static func resolvedTargetPage(
        currentPage: Int,
        translationX: CGFloat,
        velocityX: CGFloat,
        pageWidth: CGFloat
    ) -> Int {
        let clampedCurrent = min(max(currentPage, queuePage), lyricsPage)
        let safeWidth = max(pageWidth, 1)
        if translationX < -safeWidth * 0.28 || (velocityX < -420 && translationX < -12) {
            return min(lyricsPage, clampedCurrent + 1)
        }
        if translationX > safeWidth * 0.28 || (velocityX > 420 && translationX > 12) {
            return max(queuePage, clampedCurrent - 1)
        }
        return clampedCurrent
    }

    /// Unified Frame-0 container collapsed Y offset directly over the bottom Mini-Player Dock.
    public static func collapsedContainerOffsetY(
        screenHeight: CGFloat,
        dockHeight: CGFloat = PrismMetrics.dockHeight
    ) -> CGFloat {
        max(0, screenHeight - dockHeight - 24)
    }

    /// Continuous corner radius smoothly ramping `0 <-> 36pt` during open, pull-down, and dismiss.
    public static func effectiveCornerRadius(baseRadius: CGFloat, totalOffsetY: CGFloat) -> CGFloat {
        let clampedBase = min(max(baseRadius, 0), 36)
        if totalOffsetY > 0.5 {
            return min(36, max(clampedBase, totalOffsetY * 0.45))
        }
        return clampedBase
    }

    /// Crisp GPU-fast corner radius for `FullPlayContainerTransformModifier`:
    /// strictly `0` when settled full screen (`totalOffsetY <= 0.5`) so zero rounded mask runs at rest,
    /// smoothly transitioning `12pt -> 36pt` as the sheet pulls down away from the top bezel.
    public static func containerCornerRadius(baseRadius: CGFloat, totalOffsetY: CGFloat) -> CGFloat {
        guard totalOffsetY.isFinite, totalOffsetY > 0.5 else { return 0 }
        let clampedBase = baseRadius.isFinite ? min(max(baseRadius, 0), 36) : 0
        return min(36, max(clampedBase, 12 + totalOffsetY * 0.14))
    }

    /// Lightweight dark veil maximum opacity over stationary (`scale = 1.0`) background tabs + Dock.
    public static let backgroundVeilMaxOpacity: Double = 0.22

    /// Monotonic background recede factor `[0...1]` combining presentation progress and live pull-down offset.
    public static func effectiveRecede(
        recedeProgress: CGFloat,
        pullOffsetY: CGFloat,
        screenHeight: CGFloat
    ) -> CGFloat {
        guard recedeProgress.isFinite, pullOffsetY.isFinite else { return 0 }
        let safeHeight = (screenHeight.isFinite && screenHeight > 1) ? screenHeight : 844
        let travel = max(safeHeight * 0.55, 1)
        let pullFraction = min(max(pullOffsetY / travel, 0), 1)
        return max(0, min(1, recedeProgress * (1.0 - pullFraction)))
    }

    /// Computes lightweight dark veil opacity (`0.0...0.22`) while background tabs & Dock stay strictly at `scale = 1.0`.
    public static func backgroundVeilOpacity(
        recedeProgress: CGFloat,
        pullOffsetY: CGFloat,
        screenHeight: CGFloat
    ) -> Double {
        backgroundVeilMaxOpacity * Double(
            effectiveRecede(
                recedeProgress: recedeProgress,
                pullOffsetY: pullOffsetY,
                screenHeight: screenHeight
            )
        )
    }

    /// FullPlay cover artwork scale & Dock-drift constants across open, interactive pull-down, and dismiss.
    public static let minCoverScale: CGFloat = 0.40
    public static let openStartCoverScale: CGFloat = 0.56
    public static let dismissTargetCoverScale: CGFloat = 0.42
    public static let interactivePullMinCoverScale: CGFloat = 0.54
    public static let maxInteractiveCoverOffsetY: CGFloat = 28

    /// Computes live cover artwork scale `[0.40...1.0]`:
    /// expands `0.56 -> 1.0` on open, shrinks continuously `1.0 -> 0.54` right under the user's finger
    /// during pull-down, and folds seamlessly to `0.42` upon dismiss release.
    public static func interactiveCoverScale(
        baseCoverScale: CGFloat,
        pullOffsetY: CGFloat,
        screenHeight: CGFloat
    ) -> CGFloat {
        let safeBase = baseCoverScale.isFinite
            ? min(max(baseCoverScale, minCoverScale), 1.0)
            : 1.0
        guard pullOffsetY.isFinite, pullOffsetY > 0 else {
            return safeBase
        }
        let safeHeight = (screenHeight.isFinite && screenHeight > 1) ? screenHeight : 844
        let travel = max(safeHeight * 0.55, 1)
        let pullFraction = min(max(pullOffsetY / travel, 0), 1)
        let eased = pullFraction * (2.0 - pullFraction)
        let pullFactor = 1.0 - (1.0 - interactivePullMinCoverScale) * eased
        return min(max(safeBase * pullFactor, minCoverScale), 1.0)
    }

    /// Computes subtle downward artwork drift (`0...28pt`) toward the Mini-Player Dock during pull-down & dismiss.
    public static func interactiveCoverOffsetY(
        baseCoverOffsetY: CGFloat = 0,
        pullOffsetY: CGFloat,
        screenHeight: CGFloat
    ) -> CGFloat {
        let safeBase = baseCoverOffsetY.isFinite
            ? min(max(baseCoverOffsetY, 0), maxInteractiveCoverOffsetY)
            : 0
        guard pullOffsetY.isFinite, pullOffsetY > 0 else {
            return safeBase
        }
        let safeHeight = (screenHeight.isFinite && screenHeight > 1) ? screenHeight : 844
        let travel = max(safeHeight * 0.55, 1)
        let pullFraction = min(max(pullOffsetY / travel, 0), 1)
        let eased = pullFraction * (2.0 - pullFraction)
        let pullDrift = maxInteractiveCoverOffsetY * eased
        return min(max(max(safeBase, pullDrift), 0), maxInteractiveCoverOffsetY)
    }

    /// Y-offset threshold below which FullPlay no longer covers the physical iOS status bar.
    public static func statusBarCoverageThreshold(topInset: CGFloat) -> CGFloat {
        let safeTop = topInset.isFinite ? max(0, topInset) : 0
        return max(20, safeTop * 0.55)
    }

    /// Deterministic status-bar coverage predicate so Light Mode keeps status bar icons crisp BLACK
    /// whenever the white top edge is exposed during open/pull-down and crisp WHITE only while FullPlay
    /// actually covers the status bar.
    public static func coversStatusBar(
        isOpen: Bool,
        hasTriggeredDismiss: Bool,
        containerOffsetY: CGFloat,
        pullOffsetY: CGFloat,
        topInset: CGFloat
    ) -> Bool {
        guard isOpen, !hasTriggeredDismiss, containerOffsetY.isFinite, pullOffsetY.isFinite else {
            return false
        }
        let totalOffsetY = max(0, containerOffsetY) + max(0, pullOffsetY)
        return totalOffsetY < statusBarCoverageThreshold(topInset: topInset)
    }

    // MARK: - Single-Scalar 120Hz Presentation & Pull-Down Helpers (Round 15)

    /// Progress threshold below which an interactive pull-down drag latches the Light Mode status bar clear.
    public static let statusBarDragClearThreshold: CGFloat = 0.94

    /// Symmetric release velocity clamp (in progress-units / second) for `interpolatingSpring`.
    public static let maxReleaseVelocity: CGFloat = 6.0

    /// Tuned native iOS 120Hz ProMotion spring parameters for crisp zero-tail-creep Open & Dismiss motion.
    public static let openSpringMass: Double = 0.9
    public static let openSpringStiffness: Double = 380
    public static let openSpringDamping: Double = 32

    public static let dismissSpringMass: Double = 0.85
    public static let dismissSpringStiffness: Double = 420
    public static let dismissSpringDamping: Double = 33

    public static func openSpring(initialVelocity: Double = 0) -> Animation {
        .interpolatingSpring(
            mass: openSpringMass,
            stiffness: openSpringStiffness,
            damping: openSpringDamping,
            initialVelocity: initialVelocity
        )
    }

    public static func dismissSpring(initialVelocity: Double = 0) -> Animation {
        .interpolatingSpring(
            mass: dismissSpringMass,
            stiffness: dismissSpringStiffness,
            damping: dismissSpringDamping,
            initialVelocity: initialVelocity
        )
    }

    /// Lightweight dark veil opacity (`0.0...0.22`) driven directly by single-scalar `progress`.
    public static func backgroundVeilOpacity(progress: CGFloat) -> Double {
        guard progress.isFinite else { return 0 }
        let clamped = min(max(Double(progress), 0.0), 1.0)
        return backgroundVeilMaxOpacity * clamped
    }

    /// Fixed hardware-friendly sheet corner radius throughout active animation/drag (`38pt` on Face ID
    /// devices where `bottomInset >= 20`, `28pt` on flat-bezel devices), switching to `0pt` strictly
    /// when settled open so CoreAnimation never re-tessellates a squircle `CGPath` per frame.
    public static func fixedPresentationCornerRadius(
        isSettledOpen: Bool,
        isPulling: Bool,
        progress: CGFloat,
        bottomInset: CGFloat
    ) -> CGFloat {
        let safeProgress = progress.isFinite ? progress : 0
        if isSettledOpen && !isPulling && safeProgress >= 0.999 {
            return 0
        }
        let safeBottom = bottomInset.isFinite ? bottomInset : 0
        return safeBottom >= 20 ? 38 : 28
    }

    /// Symmetric vertical pull-down axis lock (`1.15` ratio matching horizontal pager) with a low
    /// `4pt` start threshold so one-handed diagonal swipes have zero deadzone.
    public static func verticalPullShouldBegin(
        velocityX: CGFloat,
        velocityY: CGFloat,
        translationY: CGFloat
    ) -> Bool {
        guard velocityX.isFinite, velocityY.isFinite, translationY.isFinite else { return false }
        let verticallyDominant = abs(velocityY) > abs(velocityX) * 1.15
        let clearDownwardDrag = (translationY >= 4 && velocityY > 0) || velocityY > 100
        return verticallyDominant && clearDownwardDrag
    }

    /// Maps anchor-zeroed `deltaY` (starting at `0.0` on `.began`) from `startProgress` across
    /// `dragTravel` into `[0.0...1.04]`, preserving 1:1 finger-sticky tracking across `[0.0...1.0]`
    /// and gentle upward rubber-banding across `(1.0...1.04]`.
    public static func pullProgress(
        startProgress: CGFloat,
        deltaY: CGFloat,
        dragTravel: CGFloat
    ) -> CGFloat {
        let safeStart = startProgress.isFinite
            ? min(max(startProgress, 0.0), FullPlayHeroCoverMetrics.maxRubberBandProgress)
            : 1.0
        let safeDelta = deltaY.isFinite ? deltaY : 0.0
        let safeTravel = (dragTravel.isFinite && dragTravel > 1.0) ? dragTravel : 844.0
        let raw = safeStart - safeDelta / safeTravel
        if raw <= 0.0 { return 0.0 }
        if raw <= 1.0 { return raw }
        return min(FullPlayHeroCoverMetrics.maxRubberBandProgress, 1.0 + (raw - 1.0) * 0.25)
    }

    /// Normalizes vertical release velocity (`pt/s`) into progress-units / second clamped strictly
    /// within `[-6.0, +6.0]` for velocity-preserving `interpolatingSpring` hand-offs.
    public static func normalizedReleaseVelocity(
        velocityY: CGFloat,
        dragTravel: CGFloat
    ) -> CGFloat {
        guard velocityY.isFinite else { return 0 }
        let safeTravel = (dragTravel.isFinite && dragTravel > 1.0) ? dragTravel : 844.0
        let normalized = velocityY / safeTravel
        return min(max(normalized, -maxReleaseVelocity), maxReleaseVelocity)
    }

    /// Resolves dismiss vs snap-back on pull-down release using progress depth, displacement, and velocity.
    public static func shouldDismissOnRelease(
        progress: CGFloat,
        deltaY: CGFloat,
        velocityY: CGFloat
    ) -> Bool {
        let safeProgress = progress.isFinite ? progress : 1.0
        let safeDelta = deltaY.isFinite ? deltaY : 0.0
        let safeVelocity = velocityY.isFinite ? velocityY : 0.0
        // Decisive upward flick cancels dismissal even after a deep pull
        if safeVelocity < -300 {
            return false
        }
        if safeProgress <= 0.78 || safeDelta >= 116 {
            return true
        }
        if safeVelocity >= 720 && (safeDelta >= 24 || safeProgress <= 0.96) {
            return true
        }
        if safeVelocity >= 480 && safeProgress <= 0.88 {
            return true
        }
        return false
    }
}

// MARK: - Unified Single-Scalar GPU Presentation & 120Hz Hero Cover Model (0 Body Re-Evals!)

/// Shared single-source-of-truth `@Observable` presentation model driven by ONE continuous
/// `progress` scalar (`0.0 = Dock`, `1.0 = FullPlay`, `1.0...1.04 = upward rubber-band`) read
/// exclusively inside tiny isolated `ViewModifier`s & overlays so opening, 120Hz pull-down drags,
/// and closing trigger ZERO `PrismThemeHostView.body`, `PrismRootShellView.body`, or `FullPlayView.body`
/// re-evaluations!
@MainActor
@Observable
public final class FullPlayPresentationModel {
    public var progress: CGFloat = 0.0
    public var isVisible: Bool = false
    public var isOpen: Bool = false
    public var isPulling: Bool = false
    public var isSettledOpen: Bool = false
    public var hasTriggeredDismiss: Bool = false
    public var isHeroCoverActive: Bool = false
    public var coversStatusBar: Bool = false
    public var hasLatchedDragStatusBarClear: Bool = false
    public var activeScreenHeight: CGFloat = 844
    public var activeTopInset: CGFloat = 0
    public var activeBottomInset: CGFloat = 0
    public var dockCoverRect: CGRect = .zero
    public var fullPlayCoverRect: CGRect = .zero

    /// Exact 120Hz rendered progress updated by `FullPlaySheetOffsetAnimatableModifier` on every
    /// display tick (non-observed so SwiftUI never triggers view invalidations) enabling snap-free
    /// mid-open and mid-snap-back gesture handoffs.
    @ObservationIgnored public var liveProgress: CGFloat = 0.0

    /// Shared monotonic epoch counter bumped on every open, mid-dismiss retarget, pull-start,
    /// snap-back, dismiss, and reset so stale spring completions or next-frame callbacks never fire.
    @ObservationIgnored public var transitionEpoch: Int = 0

    public init() {}

    @discardableResult
    public func bumpTransitionEpoch() -> Int {
        transitionEpoch &+= 1
        return transitionEpoch
    }

    /// Updates continuous drag `progress` and latches Light Mode status-bar clear AT MOST ONCE
    /// per pull-down session when `progress < 0.94` so repeated up-and-down scrubbing triggers
    /// ZERO `preferredColorScheme` / `traitCollectionDidChange` oscillation.
    public func handleDragProgress(_ nextProgress: CGFloat) {
        let clamped = nextProgress.isFinite
            ? min(max(nextProgress, 0.0), FullPlayHeroCoverMetrics.maxRubberBandProgress)
            : 0.0
        progress = clamped
        liveProgress = clamped
        if clamped < FullPlayPagerMetrics.statusBarDragClearThreshold && !hasLatchedDragStatusBarClear {
            hasLatchedDragStatusBarClear = true
            if coversStatusBar {
                coversStatusBar = false
            }
        }
    }

    /// Commits post-settle open state cleanly after the open or snap-back spring finishes:
    /// hands cover artwork seamlessly back to `FullPlayArtworkView` and flips Light Mode status bar
    /// to crisp white strictly post-settle (zero mid-animation trait cascade).
    public func markSettledOpen() {
        progress = 1.0
        liveProgress = 1.0
        isVisible = true
        isOpen = true
        isPulling = false
        isSettledOpen = true
        hasTriggeredDismiss = false
        isHeroCoverActive = false
        hasLatchedDragStatusBarClear = false
        if !coversStatusBar {
            coversStatusBar = true
        }
    }

    /// Commits clean off-screen warm-shell sleep state strictly after dismiss completion:
    /// hands cover artwork seamlessly back to `LiquidGlassDock` and restores Light Mode status bar.
    public func markDismissed() {
        progress = 0.0
        liveProgress = 0.0
        isOpen = false
        isVisible = false
        isPulling = false
        isSettledOpen = false
        hasTriggeredDismiss = false
        isHeroCoverActive = false
        hasLatchedDragStatusBarClear = false
        if coversStatusBar {
            coversStatusBar = false
        }
    }
}

/// Clock-locked 120Hz Animatable opacity modifier driving `PrismFullPlayVeilOverlay` directly from
/// single-scalar `progress` so the dark veil interpolates on the exact same display clock as the sheet & hero cover.
private struct FullPlayVeilOpacityAnimatableModifier: ViewModifier, Animatable {
    var progress: CGFloat
    let isVisible: Bool

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let opacity = isVisible
            ? FullPlayPagerMetrics.backgroundVeilOpacity(progress: progress)
            : 0.0
        content.opacity(opacity)
    }
}

/// Lightweight 1-line sibling dark veil mounted at `.zIndex(6)` (ABOVE static `PrismStatusBarBackdrop`
/// at `.zIndex(5)` and BELOW `FullPlay` at `.zIndex(10)`) so ZERO modifiers wrapping the 5 tabs or Dock
/// ever invalidate at 120Hz during open, pull-down, or dismiss.
public struct PrismFullPlayVeilOverlay: View {
    public let model: FullPlayPresentationModel

    public init(model: FullPlayPresentationModel) {
        self.model = model
    }

    public var body: some View {
        Color.black
            .modifier(
                FullPlayVeilOpacityAnimatableModifier(
                    progress: model.progress,
                    isVisible: model.isVisible
                )
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }
}

/// Backward-compatible veil modifier retained for API parity; production root shell uses the sibling
/// `PrismFullPlayVeilOverlay` at `.zIndex(6)` so tabs & Dock stay 100% wrapper-free.
public struct PrismBackgroundRecedeModifier: ViewModifier {
    public let model: FullPlayPresentationModel

    public init(model: FullPlayPresentationModel) {
        self.model = model
    }

    public func body(content: Content) -> some View {
        let veilOpacity = model.isVisible
            ? FullPlayPagerMetrics.backgroundVeilOpacity(progress: model.progress)
            : 0.0
        content
            .overlay {
                Color.black
                    .opacity(veilOpacity)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
    }
}

private struct FullPlaySheetOffsetAnimatableModifier: ViewModifier, Animatable {
    let model: FullPlayPresentationModel
    var progress: CGFloat
    let screenHeight: CGFloat
    let isVisible: Bool

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        if isVisible {
            model.liveProgress = progress
        }
        let offsetY = isVisible
            ? FullPlayHeroCoverMetrics.sheetOffsetY(progress: progress, screenHeight: screenHeight)
            : (screenHeight + 120)
        return content.offset(y: offsetY)
    }
}

private struct FullPlayContainerTransformModifier: ViewModifier {
    let model: FullPlayPresentationModel

    func body(content: Content) -> some View {
        let visible = model.isVisible
        let screenH = max(model.activeScreenHeight, 1)
        let radius = visible
            ? FullPlayPagerMetrics.fixedPresentationCornerRadius(
                isSettledOpen: model.isSettledOpen,
                isPulling: model.isPulling,
                progress: model.progress,
                bottomInset: model.activeBottomInset
            )
            : 0
        content
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .modifier(
                FullPlaySheetOffsetAnimatableModifier(
                    model: model,
                    progress: model.progress,
                    screenHeight: screenH,
                    isVisible: visible
                )
            )
            .opacity(visible ? 1.0 : 0.0)
            .transaction(value: visible) { tx in
                tx.animation = nil
            }
            .allowsHitTesting(visible && model.isOpen)
            .accessibilityHidden(!visible || !model.isOpen)
            .ignoresSafeArea()
    }
}

/// Isolated cover-slot visibility modifier reading ONLY `model.isHeroCoverActive` so
/// `FullPlayView.body` NEVER re-evaluates at transition start or end.
private struct FullPlayInternalCoverVisibilityModifier: ViewModifier {
    let model: FullPlayPresentationModel

    func body(content: Content) -> some View {
        content.opacity(model.isHeroCoverActive ? 0 : 1)
    }
}

/// Captures `FullPlayArtworkView`'s exact rect in `"PrismRootSpace"` strictly when settled open
/// on the Cover page (never mounted during animations, pull-down drags, or horizontal swipes).
private struct FullPlaySettledCoverFrameProbe: View {
    let model: FullPlayPresentationModel
    let pagerModel: FullPlayPagerModel
    let isActiveCoverPage: Bool

    var body: some View {
        if isActiveCoverPage && model.isSettledOpen && !model.isPulling && !pagerModel.isDragging {
            GeometryReader { geo in
                Color.clear.preference(
                    key: PrismFullPlayCoverFrameKey.self,
                    value: geo.frame(in: .named("PrismRootSpace"))
                )
            }
        }
    }
}

/// Clock-locked 120Hz Animatable flight modifier interpolating the single leaf hero cover between
/// Dock (`44x44 r=10`) and FullPlay (`artSize x artSize r=18`) with ZERO SwiftUI layout passes.
private struct FullPlayHeroCoverFlightModifier: ViewModifier, Animatable {
    var progress: CGFloat
    let dockRect: CGRect
    let fullRect: CGRect

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let state = FullPlayHeroCoverMetrics.interpolate(
            progress: progress,
            dockRect: dockRect,
            fullRect: fullRect
        )
        let fullSide = max(fullRect.width, 1)
        let shape = RoundedRectangle(cornerRadius: state.unscaledCornerRadius, style: .continuous)

        Color.clear
            .frame(width: fullSide, height: fullSide)
            .background {
                // Dedicated fixed-radius analytic shadow backing rounded rect:
                // constant radius (14pt) & offset (7pt) eliminate per-frame 120Hz Gaussian blur kernel
                // re-renders, fading cleanly via GPU layer alpha compositing (`0.0...1.0`).
                shape
                    .fill(Color(prismHex: 0x10131C))
                    .shadow(
                        color: Color.black.opacity(FullPlayHeroCoverMetrics.fixedShadowColorOpacity),
                        radius: FullPlayHeroCoverMetrics.fixedShadowRadius,
                        x: 0,
                        y: FullPlayHeroCoverMetrics.fixedShadowY
                    )
                    .opacity(state.shadowOpacityFactor)
            }
            .overlay {
                content
                    .frame(width: fullSide, height: fullSide)
                    .clipShape(shape)
            }
            .scaleEffect(state.scale)
            .position(x: state.centerX, y: state.centerY)
    }
}

private struct FullPlayHeroArtworkLeaf: View {
    let image: UIImage?
    let seed: String

    var body: some View {
        if let image {
            Image(uiImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
        } else {
            AbstractCoverView(variant: Int(prismStableHash(seed) % 3))
        }
    }
}

/// Shared-element Hero Cover overlay mounted at `.zIndex(15)` in `"PrismRootSpace"`.
/// Renders its single leaf artwork strictly while `model.isHeroCoverActive` is `true`, flying in
/// 100% clock-locked synchrony with `FullPlayPullContainer` and `PrismFullPlayVeilOverlay`.
public struct FullPlayHeroCoverOverlay: View {
    @Environment(PrismUIState.self) private var uiState
    @Environment(\.prismApp) private var appActions

    public let model: FullPlayPresentationModel
    public let fallbackDockRect: CGRect
    public let fallbackFullRect: CGRect

    public init(
        model: FullPlayPresentationModel,
        fallbackDockRect: CGRect,
        fallbackFullRect: CGRect
    ) {
        self.model = model
        self.fallbackDockRect = fallbackDockRect
        self.fallbackFullRect = fallbackFullRect
    }

    public var body: some View {
        if model.isHeroCoverActive {
            let track = uiState.playbackState.currentTrack
            let image = resolveImmediateImage(for: track)
            let seed = track?.id ?? "PrismFlow"
            let dockRect = (model.dockCoverRect.width > 1 && model.dockCoverRect.height > 1)
                ? model.dockCoverRect
                : fallbackDockRect
            let fullRect = (model.fullPlayCoverRect.width > 1 && model.fullPlayCoverRect.height > 1)
                ? model.fullPlayCoverRect
                : fallbackFullRect

            FullPlayHeroArtworkLeaf(image: image, seed: seed)
                .modifier(
                    FullPlayHeroCoverFlightModifier(
                        progress: model.progress,
                        dockRect: dockRect,
                        fullRect: fullRect
                    )
                )
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func resolveImmediateImage(for track: PlaybackTrack?) -> UIImage? {
        guard let track else { return nil }
        if uiState.fullPlayArtworkTrackId == track.id, let loaded = uiState.fullPlayArtworkImage {
            return loaded
        }
        let uri = appActions?.resolvedArtworkURI(for: track)
            ?? uiState.resolvedOnlineCovers[track.id]
            ?? track.artworkUri
        return PrismArtworkLoader.shared.cachedImageInMemory(
            uri: uri,
            targetPixelSize: 1024,
            revision: uiState.artworkRevision,
            allowSmallerFallback: true
        )
    }
}

/// Isolated backdrop host so toggling `isVisible` / `isSettledOpen` / `isPulling` / `hasTriggeredDismiss` /
/// `pagerModel.isDragging` only updates `movingAllowed` without re-evaluating `FullPlayView.body`.
private struct FullPlayBackdropHost: View {
    let model: FullPlayPresentationModel
    let pagerModel: FullPlayPagerModel
    let mesh: PrismFlowMesh
    let silkImage: UIImage?
    let landscape: Bool

    var body: some View {
        AmbientFluidBackdrop(
            mesh: mesh,
            silkImage: silkImage,
            movingAllowed: model.isVisible
                && model.isSettledOpen
                && !model.isPulling
                && !model.hasTriggeredDismiss
                && !pagerModel.isDragging,
            scrimAlpha: 0.0,
            landscape: landscape
        )
        .ignoresSafeArea()
    }
}

/// Isolated settle observer so `FullPlayView` mounts heavy secondary views (AirPlay, Queue, Lyrics)
/// strictly AFTER the open spring settles (0ms mount work during open animation!).
private struct FullPlaySettledMountObserver: View {
    let model: FullPlayPresentationModel
    let onSettledChanged: @MainActor (Bool) -> Void

    var body: some View {
        let settled = model.isSettledOpen
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                onSettledChanged(settled)
            }
            .onChange(of: settled) { _, next in
                onSettledChanged(next)
            }
    }
}

/// Isolated warm-shell visibility observer resetting `currentPage` to Cover and tearing down heavy
/// off-screen subscriptions (Queue / Lyrics) whenever FullPlay finishes closing.
private struct FullPlayVisibilityObserver: View {
    let model: FullPlayPresentationModel
    let onVisibilityChanged: @MainActor (Bool) -> Void

    var body: some View {
        let visible = model.isVisible
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                onVisibilityChanged(visible)
            }
            .onChange(of: visible) { _, next in
                onVisibilityChanged(next)
            }
    }
}

/// Isolated horizontal pager gesture host so `panRecognizer.isEnabled` flips strictly off when
/// FullPlay warm shell sleeps closed (`!model.isOpen`) with ZERO `FullPlayView.body` re-evaluation.
private struct FullPlayHorizontalPagerGestureHost: View {
    let isModalFree: Bool
    let isSeekExclusionActive: Bool
    let presentationModel: FullPlayPresentationModel
    let seekBarFrameBox: SeekBarWindowFrameBox
    let onChanged: @MainActor (CGFloat) -> Void
    let onEnded: @MainActor (CGFloat, CGFloat) -> Void
    let onCancelled: @MainActor () -> Void

    var body: some View {
        HorizontalPagePanGestureView(
            isEnabled: presentationModel.isOpen
                && presentationModel.isVisible
                && presentationModel.isSettledOpen
                && isModalFree,
            isSeekExclusionActive: isSeekExclusionActive,
            presentationModel: presentationModel,
            seekBarFrameBox: seekBarFrameBox,
            onChanged: onChanged,
            onEnded: onEnded,
            onCancelled: onCancelled
        )
    }
}

/// Isolated visibility gate mounting `FullPlayProgressScrubberContainer` (and its 5Hz
/// `PlaybackProgressState` / `RadioProgressState` subscriptions) strictly while FullPlay is visible.
private struct FullPlayProgressScrubberGate: View {
    let presentationModel: FullPlayPresentationModel
    let trackId: String
    let fallbackDurationMs: Int64
    let radioDurationMs: Int64
    let canSeek: Bool
    let isLive: Bool
    let seekBarFrameBox: SeekBarWindowFrameBox
    let onSeek: (Int64) -> Void

    var body: some View {
        if presentationModel.isVisible {
            FullPlayProgressScrubberContainer(
                trackId: trackId,
                fallbackDurationMs: fallbackDurationMs,
                radioDurationMs: radioDurationMs,
                canSeek: canSeek,
                isLive: isLive,
                seekBarFrameBox: seekBarFrameBox,
                onSeek: onSeek
            )
        } else {
            Color.clear
                .frame(height: 57)
        }
    }
}

/// Isolated visibility gate for wide-screen split `WordLyricView` so warm-shell sleep incurs 0 ticks.
private struct FullPlaySplitLyricsGate: View {
    let presentationModel: FullPlayPresentationModel
    let bottomInset: CGFloat
    let onOpenTools: () -> Void

    var body: some View {
        if presentationModel.isVisible {
            WordLyricView(isActivePage: true, onOpenTools: onOpenTools)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.bottom, bottomInset)
        } else {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Isolated 120Hz Horizontal Pager Model & Modifier

@MainActor
@Observable
private final class FullPlayPagerModel {
    var animatedPagePosition: CGFloat = CGFloat(FullPlayPagerMetrics.coverPage)
    var dragOffsetX: CGFloat = 0
    var isDragging: Bool = false
}

private struct FullPlayPagerTransformModifier: ViewModifier {
    let model: FullPlayPagerModel
    let pageWidth: CGFloat

    func body(content: Content) -> some View {
        let x = -model.animatedPagePosition * pageWidth + model.dragOffsetX
        content.offset(x: x)
    }
}

@MainActor
private final class SeekBarWindowFrameBox {
    weak var view: UIView?
}

public struct FullPlayPullContainer: View {
    public let presentationModel: FullPlayPresentationModel
    public let externalSafeAreaInsets: EdgeInsets
    public let onDismiss: (_ velocityY: CGFloat, _ activePage: Int) -> Void

    public init(
        presentationModel: FullPlayPresentationModel,
        externalSafeAreaInsets: EdgeInsets = EdgeInsets(),
        onDismiss: @escaping (_ velocityY: CGFloat, _ activePage: Int) -> Void
    ) {
        self.presentationModel = presentationModel
        self.externalSafeAreaInsets = externalSafeAreaInsets
        self.onDismiss = onDismiss
    }

    public var body: some View {
        FullPlayView(
            presentationModel: presentationModel,
            externalSafeAreaInsets: externalSafeAreaInsets,
            onDismiss: onDismiss
        )
        .modifier(FullPlayContainerTransformModifier(model: presentationModel))
    }
}

// MARK: - Full Play View (Unified Single-Tree 3-Page GPU Pager + Frame-0 Stable Native Liquid Glass)

public struct FullPlayView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.prismAnimationsEnabled) private var animationsEnabled
    @Environment(\.prismColors) private var appColors
    @Environment(\.prismLanguage) private var appLanguage
    @Environment(PrismUIState.self) private var uiState
    @Environment(\.prismApp) private var appActions

    private let presentationModel: FullPlayPresentationModel
    public let externalSafeAreaInsets: EdgeInsets
    public let onDismiss: (_ velocityY: CGFloat, _ activePage: Int) -> Void

    /// 0 = Queue, 1 = Cover, 2 = Lyrics
    @State private var currentPage: Int = FullPlayPagerMetrics.coverPage
    @State private var pagerModel = FullPlayPagerModel()
    @State private var seekBarFrameBox = SeekBarWindowFrameBox()
    @State private var dragStartProgress: CGFloat = 1.0
    @State private var wideSplitOptIn: Bool = false
    @State private var showMoreMenu: Bool = false
    @State private var pendingMoreAction: (() -> Void)?
    @State private var showEqualizerSheet: Bool = false
    @State private var queueActionIndex: Int?

    // Deferred CoreMedia AVRoutePickerView + sibling mounts (strictly post-settle or on-demand!)
    @State private var mountAirPlayPicker: Bool = false
    @State private var mountQueuePage: Bool = false
    @State private var mountLyricsPage: Bool = false
    @State private var deferredMountTask: Task<Void, Never>?

    // Decoupled foreground presentation + explicit outgoing snapshot stage so SwiftUI's
    // body-before-onChange frame NEVER flashes Cover B at center or snaps Cover A back on Next/Prev!
    @State private var presentedTrackId: String?
    @State private var presentedImage: UIImage?
    @State private var presentedTitle: String = ""
    @State private var presentedArtist: String = ""
    @State private var outgoingImage: UIImage?
    @State private var outgoingSeed: String?
    @State private var outgoingTitle: String = ""
    @State private var outgoingArtist: String = ""
    @State private var activeSlideSign: CGFloat = 0
    @State private var coverProgress: CGFloat = 1.0
    @State private var titleProgress: CGFloat = 1.0
    @State private var trackAnimToken: Int = 0

    fileprivate init(
        presentationModel: FullPlayPresentationModel,
        externalSafeAreaInsets: EdgeInsets = EdgeInsets(),
        onDismiss: @escaping (_ velocityY: CGFloat, _ activePage: Int) -> Void
    ) {
        self.presentationModel = presentationModel
        self.externalSafeAreaInsets = externalSafeAreaInsets
        self.onDismiss = onDismiss
    }

    private var animate: Bool {
        animationsEnabled && !reduceMotion
    }

    private func selectPage(_ target: Int) {
        let clamped = min(max(target, FullPlayPagerMetrics.queuePage), FullPlayPagerMetrics.lyricsPage)
        if clamped != FullPlayPagerMetrics.coverPage && presentationModel.isHeroCoverActive {
            presentationModel.isHeroCoverActive = false
        }
        if clamped == FullPlayPagerMetrics.queuePage && !mountQueuePage { mountQueuePage = true }
        if clamped == FullPlayPagerMetrics.lyricsPage && !mountLyricsPage { mountLyricsPage = true }
        currentPage = clamped
        if animate {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) {
                pagerModel.animatedPagePosition = CGFloat(clamped)
                pagerModel.dragOffsetX = 0
            }
        } else {
            pagerModel.animatedPagePosition = CGFloat(clamped)
            pagerModel.dragOffsetX = 0
        }
    }

    private func handleHorizontalPanChanged(_ translationX: CGFloat, pageWidth: CGFloat) {
        if !pagerModel.isDragging {
            pagerModel.isDragging = true
            if currentPage == FullPlayPagerMetrics.coverPage {
                if translationX > 0 && !mountQueuePage { mountQueuePage = true }
                if translationX < 0 && !mountLyricsPage { mountLyricsPage = true }
            } else {
                if !mountQueuePage { mountQueuePage = true }
                if !mountLyricsPage { mountLyricsPage = true }
            }
        } else if currentPage == FullPlayPagerMetrics.coverPage {
            if translationX > 0 && !mountQueuePage { mountQueuePage = true }
            if translationX < 0 && !mountLyricsPage { mountLyricsPage = true }
        }
        pagerModel.dragOffsetX = FullPlayPagerMetrics.rubberBandedDragOffset(
            rawTranslationX: translationX,
            currentPage: currentPage,
            pageWidth: pageWidth
        )
    }

    private func handleHorizontalPanEnded(translationX: CGFloat, velocityX: CGFloat, pageWidth: CGFloat) {
        pagerModel.isDragging = false
        let target = FullPlayPagerMetrics.resolvedTargetPage(
            currentPage: currentPage,
            translationX: translationX,
            velocityX: velocityX,
            pageWidth: pageWidth
        )
        selectPage(target)
    }

    private func handleHorizontalPanCancelled() {
        pagerModel.isDragging = false
        selectPage(currentPage)
    }

    private func handlePullChanged(_ deltaY: CGFloat, isSplit: Bool) {
        guard !presentationModel.hasTriggeredDismiss, !pagerModel.isDragging else { return }
        if !presentationModel.isPulling {
            presentationModel.bumpTransitionEpoch()
            // Capture exact 120Hz live rendered progress so grabbing mid-open or mid-snap-back NEVER snaps!
            let captured = presentationModel.liveProgress.isFinite
                ? min(max(presentationModel.liveProgress, 0.0), FullPlayHeroCoverMetrics.maxRubberBandProgress)
                : presentationModel.progress
            dragStartProgress = captured
            deferredMountTask?.cancel()
            deferredMountTask = nil
            var startTx = Transaction()
            startTx.disablesAnimations = true
            withTransaction(startTx) {
                presentationModel.isPulling = true
                presentationModel.isSettledOpen = false
                presentationModel.isHeroCoverActive = (!isSplit && currentPage == FullPlayPagerMetrics.coverPage)
                presentationModel.progress = captured
                presentationModel.liveProgress = captured
            }
        }
        let dragTravel = max(presentationModel.activeScreenHeight, 1)
        let nextProgress = FullPlayPagerMetrics.pullProgress(
            startProgress: dragStartProgress,
            deltaY: deltaY,
            dragTravel: dragTravel
        )
        presentationModel.handleDragProgress(nextProgress)
    }

    private func handlePullEnded(deltaY: CGFloat, velocityY: CGFloat, isSplit: Bool) {
        guard !presentationModel.hasTriggeredDismiss else { return }
        presentationModel.isPulling = false
        if FullPlayPagerMetrics.shouldDismissOnRelease(
            progress: presentationModel.progress,
            deltaY: deltaY,
            velocityY: velocityY
        ) {
            triggerAtomicDismiss(velocityY: velocityY, isSplit: isSplit)
        } else {
            launchSnapBack(velocityY: velocityY)
        }
    }

    private func handlePullCancelled() {
        guard !presentationModel.hasTriggeredDismiss else { return }
        presentationModel.isPulling = false
        launchSnapBack(velocityY: 0)
    }

    private func launchSnapBack(velocityY: CGFloat) {
        let epoch = presentationModel.bumpTransitionEpoch()
        if !animate || abs(presentationModel.progress - 1.0) < 0.0001 {
            var settleTx = Transaction()
            settleTx.disablesAnimations = true
            withTransaction(settleTx) {
                presentationModel.markSettledOpen()
            }
            return
        }
        let dragTravel = max(presentationModel.activeScreenHeight, 1)
        let normV = FullPlayPagerMetrics.normalizedReleaseVelocity(
            velocityY: velocityY,
            dragTravel: dragTravel
        )
        let directionSign: CGFloat = 1.0 < presentationModel.progress ? 1.0 : -1.0
        let springVelocity = Double(normV * directionSign)
        withAnimation(FullPlayPagerMetrics.openSpring(initialVelocity: springVelocity)) {
            presentationModel.progress = 1.0
        } completion: {
            guard presentationModel.transitionEpoch == epoch,
                  presentationModel.isOpen,
                  !presentationModel.isPulling,
                  !presentationModel.hasTriggeredDismiss,
                  presentationModel.progress >= 0.999 else { return }
            var settleTx = Transaction()
            settleTx.disablesAnimations = true
            withTransaction(settleTx) {
                presentationModel.markSettledOpen()
            }
        }
    }

    private func handleVisibilityChanged(_ visible: Bool) {
        if !visible {
            deferredMountTask?.cancel()
            deferredMountTask = nil
            if mountQueuePage { mountQueuePage = false }
            if mountLyricsPage { mountLyricsPage = false }
            if queueActionIndex != nil { queueActionIndex = nil }
            if wideSplitOptIn { wideSplitOptIn = false }
            if currentPage != FullPlayPagerMetrics.coverPage {
                currentPage = FullPlayPagerMetrics.coverPage
            }
            pagerModel.animatedPagePosition = CGFloat(FullPlayPagerMetrics.coverPage)
            pagerModel.dragOffsetX = 0
            pagerModel.isDragging = false
            appActions?.setLyricsPageActive(false)
        } else {
            if currentPage != FullPlayPagerMetrics.coverPage {
                currentPage = FullPlayPagerMetrics.coverPage
            }
            pagerModel.animatedPagePosition = CGFloat(FullPlayPagerMetrics.coverPage)
            pagerModel.dragOffsetX = 0
            pagerModel.isDragging = false
            syncPresentedTrackImmediately()
            appActions?.setLyricsPageActive(wideSplitOptIn)
        }
    }

    private func syncPresentedTrackImmediately() {
        let track = uiState.playbackState.currentTrack
        let nextId = track?.id
        let nextImage = resolveImmediateImage(for: track)
        let nextTitle = Self.displayTitle(for: track)
        let nextArtist = track?.artist ?? ""
        let needsSync = presentedTrackId != nextId
            || presentedImage !== nextImage
            || presentedTitle != nextTitle
            || presentedArtist != nextArtist
            || outgoingSeed != nil
            || outgoingImage != nil
            || coverProgress != 1.0
            || titleProgress != 1.0
        guard needsSync else { return }
        trackAnimToken &+= 1
        presentedTrackId = nextId
        presentedImage = nextImage
        presentedTitle = nextTitle
        presentedArtist = nextArtist
        outgoingSeed = nil
        outgoingImage = nil
        coverProgress = 1.0
        titleProgress = 1.0
    }

    private func handleSettledStateChanged(_ settled: Bool) {
        deferredMountTask?.cancel()
        deferredMountTask = nil
        guard settled else { return }
        guard !mountAirPlayPicker || !mountQueuePage || !mountLyricsPage else { return }
        // Mount secondary views strictly AFTER the 360ms open spring has settled (spaced across idle frames)
        // so opening FullPlay incurs 0ms of Queue, Lyrics, or CoreMedia AirPlay setup during the animation!
        deferredMountTask = Task { @MainActor in
            if !mountAirPlayPicker {
                try? await Task.sleep(nanoseconds: 40_000_000)
                guard !Task.isCancelled,
                      presentationModel.isSettledOpen,
                      !presentationModel.isPulling,
                      !presentationModel.hasTriggeredDismiss else { return }
                mountAirPlayPicker = true
            }
            if !mountQueuePage {
                try? await Task.sleep(nanoseconds: 80_000_000)
                guard !Task.isCancelled,
                      presentationModel.isSettledOpen,
                      !presentationModel.isPulling,
                      !presentationModel.hasTriggeredDismiss else { return }
                mountQueuePage = true
            }
            if !mountLyricsPage {
                try? await Task.sleep(nanoseconds: 80_000_000)
                guard !Task.isCancelled,
                      presentationModel.isSettledOpen,
                      !presentationModel.isPulling,
                      !presentationModel.hasTriggeredDismiss else { return }
                mountLyricsPage = true
            }
        }
    }

    public var body: some View {
        let _ = appLanguage
        GeometryReader { proxy in
            let size = proxy.size
            let neededTopInset = max(proxy.safeAreaInsets.top, externalSafeAreaInsets.top)
            let topInset = neededTopInset + FullPlayLayoutMetrics.topBreathingPadding
            let bottomInset = max(proxy.safeAreaInsets.bottom, externalSafeAreaInsets.bottom)
            let neededLeadingInset = max(proxy.safeAreaInsets.leading, externalSafeAreaInsets.leading)
            let neededTrailingInset = max(proxy.safeAreaInsets.trailing, externalSafeAreaInsets.trailing)
            let isWide = size.width >= 560 && size.width > size.height
            let horizontalInset: CGFloat = isWide ? max(neededLeadingInset, neededTrailingInset) : 0
            let isSplit = isWide && wideSplitOptIn
            let safeContentHeight = max(size.height - neededTopInset - bottomInset, 300)
            let safeContentWidth = max(size.width - horizontalInset * 2, 240)
            let pagerHeight = max(size.height - topInset - FullPlayLayoutMetrics.headerHeight, 240)
            let canSeekNow = uiState.playbackState.canSeek && !uiState.radioState.active

            VStack(spacing: 0) {
                topHeader(isSplit: isSplit, isWide: isWide)
                    .padding(.top, topInset)

                if isSplit {
                    HStack(spacing: 0) {
                        coverPage(
                            compact: true,
                            rootSize: CGSize(width: safeContentWidth * 0.49, height: safeContentHeight),
                            bottomInset: bottomInset,
                            isSplit: true
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                        FullPlaySplitLyricsGate(
                            presentationModel: presentationModel,
                            bottomInset: bottomInset
                        ) {
                            openLyricTools()
                        }
                    }
                } else {
                    // Unified single-hierarchy 120Hz GPU 3-page horizontal pager (Queue = 0, Cover = 1, Lyrics = 2).
                    // Lives directly in the EXACT SAME CALayer tree as AmbientFluidBackdrop and topHeader so
                    // Prev & Next native iOS 26 `.glassEffect(.clear.interactive())` buttons sample the live fluid
                    // backdrop identically to Back & More from Frame 0 — NEVER solid black!
                    HStack(spacing: 0) {
                        Group {
                            if mountQueuePage || currentPage == FullPlayPagerMetrics.queuePage {
                                queuePage(bottomInset: bottomInset)
                            } else {
                                Color.clear
                            }
                        }
                        .frame(width: safeContentWidth, height: pagerHeight)
                        .accessibilityHidden(currentPage != FullPlayPagerMetrics.queuePage)

                        coverPage(
                            compact: false,
                            rootSize: CGSize(width: safeContentWidth, height: safeContentHeight),
                            bottomInset: bottomInset,
                            isSplit: false
                        )
                        .frame(width: safeContentWidth, height: pagerHeight)
                        .accessibilityHidden(currentPage != FullPlayPagerMetrics.coverPage)

                        Group {
                            if mountLyricsPage || currentPage == FullPlayPagerMetrics.lyricsPage {
                                WordLyricView(isActivePage: currentPage == FullPlayPagerMetrics.lyricsPage) {
                                    openLyricTools()
                                }
                                .padding(.bottom, bottomInset)
                            } else {
                                Color.clear
                            }
                        }
                        .frame(width: safeContentWidth, height: pagerHeight)
                        .accessibilityHidden(currentPage != FullPlayPagerMetrics.lyricsPage)
                    }
                    .modifier(FullPlayPagerTransformModifier(model: pagerModel, pageWidth: safeContentWidth))
                    .frame(width: safeContentWidth, height: pagerHeight, alignment: .leading)
                    .clipped()
                    .background {
                        FullPlayHorizontalPagerGestureHost(
                            isModalFree: !showMoreMenu && !showEqualizerSheet && uiState.activeSheet == nil && queueActionIndex == nil,
                            isSeekExclusionActive: currentPage == FullPlayPagerMetrics.coverPage && canSeekNow,
                            presentationModel: presentationModel,
                            seekBarFrameBox: seekBarFrameBox,
                            onChanged: { translationX in
                                handleHorizontalPanChanged(translationX, pageWidth: safeContentWidth)
                            },
                            onEnded: { translationX, velocityX in
                                handleHorizontalPanEnded(
                                    translationX: translationX,
                                    velocityX: velocityX,
                                    pageWidth: safeContentWidth
                                )
                            },
                            onCancelled: {
                                handleHorizontalPanCancelled()
                            }
                        )
                    }
                }
            }
            .padding(.horizontal, horizontalInset)
            .frame(width: size.width, height: size.height)
            .background {
                FullPlayBackdropHost(
                    model: presentationModel,
                    pagerModel: pagerModel,
                    mesh: uiState.fullPlayMesh,
                    silkImage: uiState.fullPlaySilkImage,
                    landscape: isWide
                )
            }
            .onChange(of: isWide) { _, wide in
                if !wide { wideSplitOptIn = false }
            }
            .onChange(of: isSplit) { _, split in
                appActions?.setLyricsPageActive(presentationModel.isVisible && (split || currentPage == FullPlayPagerMetrics.lyricsPage))
            }
        }
        .environment(\.colorScheme, .dark)
        .background {
            ZStack {
                FullPlaySettledMountObserver(model: presentationModel) { settled in
                    handleSettledStateChanged(settled)
                }
                FullPlayVisibilityObserver(model: presentationModel) { visible in
                    handleVisibilityChanged(visible)
                }
            }
        }
        .onAppear {
            seedPresentedTrackIfNeeded()
            pagerModel.animatedPagePosition = CGFloat(currentPage)
            pagerModel.dragOffsetX = 0
            pagerModel.isDragging = false
            appActions?.setLyricsPageActive(currentPage == FullPlayPagerMetrics.lyricsPage || wideSplitOptIn)
        }
        .onDisappear {
            deferredMountTask?.cancel()
            deferredMountTask = nil
            appActions?.setLyricsPageActive(false)
        }
        .onChange(of: currentPage) { _, page in
            if page == FullPlayPagerMetrics.queuePage && !mountQueuePage { mountQueuePage = true }
            if page == FullPlayPagerMetrics.lyricsPage && !mountLyricsPage { mountLyricsPage = true }
            appActions?.setLyricsPageActive(page == FullPlayPagerMetrics.lyricsPage || wideSplitOptIn)
        }
        .onChange(of: uiState.currentTrackId) { _, newId in
            handleTrackChange(to: newId)
        }
        .onChange(of: uiState.fullPlayArtworkImage) { _, newImg in
            syncPresentedArtworkIfMatching(newImg)
        }
        .onChange(of: uiState.fullPlayArtworkTrackId) { _, _ in
            syncPresentedArtworkIfMatching(uiState.fullPlayArtworkImage)
        }
        .onChange(of: uiState.playbackState.currentTrack?.title) { _, _ in
            syncPresentedMetadataForCurrentTrack()
        }
        .onChange(of: uiState.playbackState.currentTrack?.artist) { _, _ in
            syncPresentedMetadataForCurrentTrack()
        }
        .sheet(isPresented: $showMoreMenu, onDismiss: {
            let nextAction = pendingMoreAction
            pendingMoreAction = nil
            nextAction?()
        }) {
            let sheetColors = appColors
            let sheetScheme: ColorScheme = sheetColors.isDark ? .dark : .light
            if let app = appActions {
                PlaybackOptionsSheet(
                    track: currentCatalogTrack,
                    isRadioActive: uiState.radioState.active,
                    isAppleMusicCompanion: uiState.playbackState.isAppleMusicCompanion,
                    onDeferredAction: { action in
                        pendingMoreAction = action
                        showMoreMenu = false
                    },
                    onOpenEqualizer: { showEqualizerSheet = true }
                )
                .environment(uiState)
                .environment(\.prismApp, app)
                .environmentObject(app)
                .environment(\.prismColors, sheetColors)
                .environment(\.prismLanguage, appLanguage)
                .environment(\.locale, Locale(identifier: appLanguage.resolved.rawValue))
                .environment(\.colorScheme, sheetScheme)
                .preferredColorScheme(sheetScheme)
                .environment(\.prismLiquidGlassEnabled, uiState.settings.liquidGlassEnabled)
                .environment(\.prismAnimationsEnabled, !uiState.settings.reduceAnimations)
            }
        }
        .sheet(isPresented: $showEqualizerSheet) {
            let sheetColors = appColors
            let sheetScheme: ColorScheme = sheetColors.isDark ? .dark : .light
            if let app = appActions {
                EqualizerView(isSheet: true)
                    .environmentObject(app)
                    .environment(\.prismColors, sheetColors)
                    .environment(\.prismLanguage, appLanguage)
                    .environment(\.locale, Locale(identifier: appLanguage.resolved.rawValue))
                    .environment(\.colorScheme, sheetScheme)
                    .preferredColorScheme(sheetScheme)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            } else {
                EqualizerView(isSheet: true)
                    .environment(\.prismColors, sheetColors)
                    .environment(\.prismLanguage, appLanguage)
                    .environment(\.locale, Locale(identifier: appLanguage.resolved.rawValue))
                    .environment(\.colorScheme, sheetScheme)
                    .preferredColorScheme(sheetScheme)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
        }
        .confirmationDialog(
            queueActionTrackTitle,
            isPresented: Binding(
                get: { queueActionIndex != nil },
                set: { if !$0 { queueActionIndex = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let idx = queueActionIndex,
               !uiState.playbackState.isAppleMusicCompanion,
               uiState.playbackState.queue.indices.contains(idx) {
                Button(PrismL10n.tr("播放", "Play")) {
                    appActions?.playQueueIndex(idx)
                }
                if idx > 0 {
                    Button(PrismL10n.tr("上移", "Move up")) {
                        appActions?.playbackEngine.moveQueueItem(from: idx, to: idx - 1)
                    }
                }
                if idx + 1 < uiState.playbackState.queue.count {
                    Button(PrismL10n.tr("下移", "Move down")) {
                        appActions?.playbackEngine.moveQueueItem(from: idx, to: idx + 1)
                    }
                }
                Button(PrismL10n.tr("从队列移除", "Remove from queue"), role: .destructive) {
                    appActions?.playbackEngine.removeFromQueue(at: idx)
                }
            }
            Button(PrismL10n.tr("取消", "Cancel"), role: .cancel) {}
        }
    }

    private var currentCatalogTrack: CatalogTrack? {
        guard let cur = uiState.playbackState.currentTrack else { return nil }
        return appActions?.snapshot.tracks.first(where: { $0.id == cur.id }) ?? cur.toCatalogTrack()
    }

    private static func displayTitle(for track: PlaybackTrack?) -> String {
        if let title = track?.title, !title.isEmpty { return title }
        return PrismL10n.tr("未知曲目", "Unknown track")
    }

    private func resolveImmediateImage(for track: PlaybackTrack?) -> UIImage? {
        guard let track else { return nil }
        if uiState.fullPlayArtworkTrackId == track.id, let loaded = uiState.fullPlayArtworkImage {
            return loaded
        }
        let uri = appActions?.resolvedArtworkURI(for: track)
            ?? uiState.resolvedOnlineCovers[track.id]
            ?? track.artworkUri
        return PrismArtworkLoader.shared.cachedImageInMemory(
            uri: uri,
            targetPixelSize: 1024,
            revision: uiState.artworkRevision,
            allowSmallerFallback: true
        )
    }

    private func seedPresentedTrackIfNeeded() {
        guard presentedTrackId == nil else { return }
        let track = uiState.playbackState.currentTrack
        presentedTrackId = track?.id
        presentedImage = resolveImmediateImage(for: track)
        presentedTitle = Self.displayTitle(for: track)
        presentedArtist = track?.artist ?? ""
    }

    private func syncPresentedArtworkIfMatching(_ newImg: UIImage?) {
        guard let activeId = presentedTrackId else { return }
        if uiState.fullPlayArtworkTrackId == activeId, let newImg {
            if presentedImage !== newImg {
                presentedImage = newImg
            }
        } else if uiState.playbackState.currentTrack?.id == activeId,
                  uiState.fullPlayArtworkImage == nil,
                  uiState.fullPlayArtworkTrackId == nil {
            let currentUri = appActions?.resolvedArtworkURI(for: uiState.playbackState.currentTrack) ?? ""
            if currentUri.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && presentedImage != nil {
                presentedImage = nil
            }
        }
    }

    private func syncPresentedMetadataForCurrentTrack() {
        guard let track = uiState.playbackState.currentTrack, track.id == presentedTrackId else { return }
        let updatedTitle = Self.displayTitle(for: track)
        let updatedArtist = track.artist
        if presentedTitle != updatedTitle { presentedTitle = updatedTitle }
        if presentedArtist != updatedArtist { presentedArtist = updatedArtist }
    }

    private func handleTrackChange(to newId: String?) {
        let newTrack = uiState.playbackState.currentTrack
        let nextImage = resolveImmediateImage(for: newTrack)
        let nextTitle = Self.displayTitle(for: newTrack)
        let nextArtist = newTrack?.artist ?? ""

        guard let newId else {
            trackAnimToken &+= 1
            presentedTrackId = nil
            presentedImage = nil
            presentedTitle = nextTitle
            presentedArtist = nextArtist
            outgoingSeed = nil
            outgoingImage = nil
            coverProgress = 1.0
            titleProgress = 1.0
            return
        }

        guard let prevId = presentedTrackId, prevId != newId, presentationModel.isVisible else {
            trackAnimToken &+= 1
            presentedTrackId = newId
            presentedImage = nextImage
            presentedTitle = nextTitle
            presentedArtist = nextArtist
            outgoingSeed = nil
            outgoingImage = nil
            coverProgress = 1.0
            titleProgress = 1.0
            return
        }

        let sign: CGFloat = {
            switch uiState.lastTrackTransitionDirection {
            case .forward: return 1.0
            case .backward: return -1.0
            case .neutral: return 0.0
            }
        }()
        trackAnimToken &+= 1
        let token = trackAnimToken

        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            outgoingSeed = prevId
            outgoingImage = presentedImage
            outgoingTitle = presentedTitle
            outgoingArtist = presentedArtist
            presentedTrackId = newId
            presentedImage = nextImage
            presentedTitle = nextTitle
            presentedArtist = nextArtist
            activeSlideSign = sign
            coverProgress = 0.0
            titleProgress = 0.0
        }

        DispatchQueue.main.async {
            guard trackAnimToken == token else { return }
            if animate {
                withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                    coverProgress = 1.0
                }
                withAnimation(.spring(response: 0.40, dampingFraction: 0.86).delay(0.035)) {
                    titleProgress = 1.0
                } completion: {
                    guard trackAnimToken == token else { return }
                    var endTx = Transaction()
                    endTx.disablesAnimations = true
                    withTransaction(endTx) {
                        outgoingSeed = nil
                        outgoingImage = nil
                    }
                }
            } else {
                withAnimation(.easeInOut(duration: 0.18)) {
                    coverProgress = 1.0
                    titleProgress = 1.0
                } completion: {
                    guard trackAnimToken == token else { return }
                    var endTx = Transaction()
                    endTx.disablesAnimations = true
                    withTransaction(endTx) {
                        outgoingSeed = nil
                        outgoingImage = nil
                    }
                }
            }
        }
    }

    private var queueActionTrackTitle: String {
        guard let idx = queueActionIndex, uiState.playbackState.queue.indices.contains(idx) else {
            return PrismL10n.tr("队列选项", "Queue options")
        }
        return uiState.playbackState.queue[idx].title
    }

    private func openLyricTools() {
        guard let track = currentCatalogTrack else { return }
        appActions?.activeSheet = .lyricTools(track: track)
    }

    private func triggerAtomicDismiss(velocityY: CGFloat = 0, isSplit: Bool = false) {
        guard !presentationModel.hasTriggeredDismiss else { return }
        presentationModel.bumpTransitionEpoch()
        presentationModel.hasTriggeredDismiss = true
        let activePage = isSplit ? -1 : currentPage
        onDismiss(velocityY, activePage)
    }

    // MARK: - Top Header Bar

    private func topHeader(isSplit: Bool, isWide: Bool) -> some View {
        ZStack {
            VerticalPullDownGestureView(
                leadingExclusionWidth: 56,
                trailingExclusionWidth: isWide ? 108 : 56,
                presentationModel: presentationModel,
                onChanged: { deltaY in
                    handlePullChanged(deltaY, isSplit: isSplit)
                },
                onEnded: { deltaY, velocityY in
                    handlePullEnded(deltaY: deltaY, velocityY: velocityY, isSplit: isSplit)
                },
                onCancelled: {
                    handlePullCancelled()
                }
            )

            HStack {
                PrismGlassIconButton(
                    systemName: currentPage == FullPlayPagerMetrics.coverPage || isSplit ? "chevron.down" : "chevron.left",
                    accessibilityLabel: PrismL10n.tr("返回", "Back"),
                    tint: .white,
                    useGlass: true,
                    activateNativeGlass: true,
                    glassKind: .mediaOverlay
                ) {
                    if !isSplit && currentPage != FullPlayPagerMetrics.coverPage {
                        selectPage(FullPlayPagerMetrics.coverPage)
                    } else {
                        triggerAtomicDismiss(velocityY: 0, isSplit: isSplit)
                    }
                }
                Spacer()
                HStack(spacing: 6) {
                    if isWide {
                        PrismGlassIconButton(
                            systemName: isSplit ? "rectangle" : "rectangle.split.2x1",
                            accessibilityLabel: isSplit
                                ? PrismL10n.tr("恢复单页", "Single page")
                                : PrismL10n.tr("并排显示封面与歌词", "Split cover & lyrics"),
                            tint: .white,
                            useGlass: true,
                            activateNativeGlass: true,
                            glassKind: .mediaOverlay
                        ) {
                            if presentationModel.isHeroCoverActive {
                                presentationModel.isHeroCoverActive = false
                            }
                            wideSplitOptIn.toggle()
                        }
                    }
                    PrismGlassIconButton(
                        systemName: "ellipsis",
                        accessibilityLabel: PrismL10n.tr("播放选项", "Playback options"),
                        tint: .white,
                        useGlass: true,
                        activateNativeGlass: true,
                        glassKind: .mediaOverlay
                    ) {
                        showMoreMenu = true
                    }
                }
            }

            if !isSplit {
                if currentPage == FullPlayPagerMetrics.queuePage {
                    Text(PrismL10n.tr("播放队列", "Up Next"))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .allowsHitTesting(false)
                } else {
                    HStack(spacing: 6) {
                        ForEach(0..<FullPlayPagerMetrics.pageCount, id: \.self) { dot in
                            let active = dot == currentPage
                            Capsule()
                                .fill(Color.white.opacity(active ? 0.92 : 0.30))
                                .frame(width: active ? 18 : 5, height: 4)
                        }
                    }
                    .animation(animate ? .spring(response: 0.28, dampingFraction: 0.82) : nil, value: currentPage)
                    .allowsHitTesting(false)
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(height: FullPlayLayoutMetrics.headerHeight)
    }

    // MARK: - Cover Page

    private func coverPage(
        compact: Bool,
        rootSize: CGSize,
        bottomInset: CGFloat,
        isSplit: Bool
    ) -> some View {
        let track = uiState.playbackState.currentTrack
        let layout = FullPlayLayoutMetrics.coverLayout(in: rootSize, compact: compact)
        let artSize = layout.coverSize

        return VStack(spacing: compact ? 10 : 14) {
            let hasPresented = (presentedTrackId != nil)
            let trackIdentity = presentedTrackId ?? track?.id ?? "PrismFlow"
            let currentImage: UIImage? = hasPresented
                ? (presentedImage ?? resolveImmediateImage(for: track))
                : resolveImmediateImage(for: track)
            let currentTitle = hasPresented ? presentedTitle : Self.displayTitle(for: track)
            let currentArtist = hasPresented ? presentedArtist : (track?.artist ?? "")
            let isSwitching = (outgoingSeed != nil)
            let coverOffsetIn: CGFloat = isSwitching ? (activeSlideSign * 44.0 * (1.0 - coverProgress)) : 0
            let coverOffsetOut: CGFloat = -activeSlideSign * 44.0 * coverProgress
            let coverScaleIn: CGFloat = isSwitching ? (0.90 + 0.10 * coverProgress) : 1.0
            let coverScaleOut: CGFloat = 1.0 - 0.10 * coverProgress
            let titleOffsetIn: CGFloat = isSwitching ? (activeSlideSign * 18.0 * (1.0 - titleProgress)) : 0
            let titleOffsetOut: CGFloat = -activeSlideSign * 18.0 * titleProgress

            VStack(spacing: compact ? 10 : 16) {
                ZStack {
                    if let outSeed = outgoingSeed {
                        FullPlayArtworkView(
                            image: outgoingImage,
                            seed: outSeed,
                            cornerRadius: 18
                        )
                        .offset(x: animate ? coverOffsetOut : 0)
                        .scaleEffect(animate ? coverScaleOut : 1.0)
                        .opacity(Double(max(0, 1.0 - coverProgress)))
                    }

                    FullPlayArtworkView(
                        image: currentImage,
                        seed: trackIdentity,
                        cornerRadius: 18
                    )
                    .offset(x: animate ? coverOffsetIn : 0)
                    .scaleEffect(animate ? coverScaleIn : 1.0)
                    .opacity(isSwitching ? Double(min(max(coverProgress, 0), 1)) : 1.0)
                }
                .frame(width: artSize, height: artSize)
                .modifier(FullPlayInternalCoverVisibilityModifier(model: presentationModel))
                .background {
                    FullPlaySettledCoverFrameProbe(
                        model: presentationModel,
                        pagerModel: pagerModel,
                        isActiveCoverPage: !isSplit && currentPage == FullPlayPagerMetrics.coverPage
                    )
                }
                .allowsHitTesting(false)

                // Fixed-height Title+Artist slot so 1-line <-> 2-line switches NEVER shift cover/controls vertically!
                ZStack(alignment: .top) {
                    if outgoingSeed != nil {
                        VStack(spacing: 4) {
                            Text(outgoingTitle)
                                .font(.system(size: compact ? 21 : 25, weight: .bold))
                                .foregroundStyle(.white)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                                .minimumScaleFactor(0.88)

                            if !outgoingArtist.isEmpty {
                                Text(outgoingArtist)
                                    .font(.system(size: compact ? 13 : 16, weight: .medium))
                                    .foregroundStyle(Color.white.opacity(0.84))
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .offset(x: animate ? titleOffsetOut : 0)
                        .opacity(Double(max(0, 1.0 - titleProgress)))
                    }

                    VStack(spacing: 4) {
                        Text(currentTitle)
                            .font(.system(size: compact ? 21 : 25, weight: .bold))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .minimumScaleFactor(0.88)

                        if !currentArtist.isEmpty || uiState.isAppleMusicActive {
                            HStack(spacing: 5) {
                                if uiState.isAppleMusicActive {
                                    HStack(spacing: 3) {
                                        Image(systemName: "applelogo")
                                            .font(.system(size: 11, weight: .semibold))
                                        Text("Apple Music")
                                            .font(.system(size: 11, weight: .semibold))
                                    }
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.white.opacity(0.18)))
                                }
                                if !currentArtist.isEmpty {
                                    Text(currentArtist)
                                        .font(.system(size: compact ? 13 : 16, weight: .medium))
                                        .foregroundStyle(Color.white.opacity(0.86))
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .offset(x: animate ? titleOffsetIn : 0)
                    .opacity(isSwitching ? Double(min(max(titleProgress, 0), 1)) : 1.0)
                }
                .frame(height: compact ? 58 : 80, alignment: .top)
                .padding(.horizontal, 12)
                .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, layout.topPadding)

            FullPlayProgressScrubberGate(
                presentationModel: presentationModel,
                trackId: track?.id ?? "",
                fallbackDurationMs: track?.durationMs ?? 0,
                radioDurationMs: uiState.radioState.durationMs,
                canSeek: uiState.playbackState.canSeek && !uiState.radioState.active,
                isLive: uiState.radioState.active,
                seekBarFrameBox: seekBarFrameBox
            ) { targetMs in
                appActions?.seek(to: targetMs)
            }

            transportRow(compact: compact)

            HStack(spacing: 32) {
                Button {
                    selectPage(FullPlayPagerMetrics.queuePage)
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.84))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(PrismPressScaleButtonStyle())
                .accessibilityLabel(PrismL10n.tr("播放队列", "Up Next"))

                ZStack {
                    Image(systemName: "airplayaudio")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.84))
                        .frame(width: 44, height: 44)
                        .accessibilityHidden(mountAirPlayPicker)

                    if mountAirPlayPicker {
                        AirPlayRoutePickerView(tintColor: .clear, activeTintColor: .clear)
                            .frame(width: 44, height: 44)
                            .opacity(0.02)
                            .accessibilityLabel(PrismL10n.tr("隔空播放与输出设备", "AirPlay and output routes"))
                    }
                }

                Button {
                    selectPage(FullPlayPagerMetrics.lyricsPage)
                } label: {
                    Image(systemName: "quote.bubble")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.84))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(PrismPressScaleButtonStyle())
                .accessibilityLabel(PrismL10n.tr("歌词", "Lyrics"))
            }

            let displayError: String? = {
                if uiState.radioState.active && uiState.radioState.phase == .playbackFailed {
                    return uiState.radioState.errorMessage ?? PrismRadioSkipPolicy.trackUnavailableErrorMessage
                }
                return uiState.playbackState.error
            }()
            if let error = displayError, !error.isEmpty {
                VStack(spacing: 4) {
                    Text(error)
                        .font(.system(size: 12))
                        .foregroundStyle(Color(prismHex: 0xFFDFD9))
                        .multilineTextAlignment(.center)
                    Button(PrismL10n.tr("重试", "Retry")) {
                        appActions?.retryCurrentPlayback()
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                }
            }

            Spacer(minLength: 4)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, max(bottomInset, 12))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background {
            VerticalPullDownGestureView(
                seekBarFrameBox: seekBarFrameBox,
                presentationModel: presentationModel,
                onChanged: { deltaY in
                    handlePullChanged(deltaY, isSplit: isSplit)
                },
                onEnded: { deltaY, velocityY in
                    handlePullEnded(deltaY: deltaY, velocityY: velocityY, isSplit: isSplit)
                },
                onCancelled: {
                    handlePullCancelled()
                }
            )
        }
    }

    // MARK: - Transport Row

    private func transportRow(compact: Bool) -> some View {
        let isRadioActive = uiState.radioState.active
        let isAppleMusicCompanion = uiState.playbackState.isAppleMusicCompanion
        let hideModeControl = isRadioActive || isAppleMusicCompanion
        let mode = uiState.playbackState.mode
        let modeSymbol: String = {
            switch mode {
            case .sequential: return "text.line.first.and.arrowtriangle.forward"
            case .shuffle: return "shuffle"
            case .repeatAll: return "repeat"
            case .repeatOne: return "repeat.1"
            }
        }()
        let modeLabel: String = {
            switch mode {
            case .sequential: return PrismL10n.tr("顺序播放", "Sequential")
            case .shuffle: return PrismL10n.tr("随机播放", "Shuffle")
            case .repeatAll: return PrismL10n.tr("列表循环", "Repeat all")
            case .repeatOne: return PrismL10n.tr("单曲循环", "Repeat one")
            }
        }()
        let _ = uiState.favoriteIdsVersion
        let isFav = currentCatalogTrack.map { appActions?.isFavorite($0.id) ?? false } ?? false
        let playSize: CGFloat = compact ? 54 : 66

        return HStack {
            if hideModeControl {
                Color.clear
                    .frame(width: 46, height: 46)
                    .accessibilityHidden(true)
            } else {
                PrismGlassIconButton(
                    systemName: modeSymbol,
                    accessibilityLabel: modeLabel,
                    tint: .white,
                    size: 46,
                    iconSize: 19
                ) {
                    appActions?.cyclePlaybackMode()
                }
            }
            Spacer()
            PrismGlassIconButton(
                systemName: "backward.end.fill",
                accessibilityLabel: PrismL10n.tr("上一首", "Previous"),
                tint: .white,
                useGlass: true,
                activateNativeGlass: true,
                glassKind: .mediaOverlay,
                isEnabled: !isRadioActive && uiState.playbackState.canSkipPrevious,
                size: 48,
                iconSize: 20
            ) {
                appActions?.previousTrack()
            }
            Spacer()
            Button {
                appActions?.togglePlayPause()
            } label: {
                ZStack {
                    Circle()
                        .fill(Color.white)
                        .frame(width: playSize, height: playSize)
                        .shadow(color: Color.black.opacity(0.28), radius: 14, x: 0, y: 6)
                    Image(systemName: uiState.playbackState.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: compact ? 22 : 26, weight: .bold))
                        .foregroundStyle(Color(prismHex: 0x181922))
                        .offset(x: uiState.playbackState.isPlaying ? 0 : 1.5)
                }
            }
            .buttonStyle(PrismBouncyPressButtonStyle(pressedScale: 0.88, response: 0.26, dampingFraction: 0.54, hapticEnabled: true))
            .accessibilityLabel(uiState.playbackState.isPlaying ? PrismL10n.tr("暂停", "Pause") : PrismL10n.tr("播放", "Play"))
            Spacer()
            PrismGlassIconButton(
                systemName: "forward.end.fill",
                accessibilityLabel: PrismL10n.tr("下一首", "Next"),
                tint: .white,
                useGlass: true,
                activateNativeGlass: true,
                glassKind: .mediaOverlay,
                isEnabled: !isRadioActive && uiState.playbackState.canSkipNext,
                size: 48,
                iconSize: 20
            ) {
                appActions?.nextTrack()
            }
            Spacer()
            PrismGlassIconButton(
                systemName: isFav ? "heart.fill" : "heart",
                accessibilityLabel: isFav ? PrismL10n.tr("取消收藏", "Remove favorite") : PrismL10n.tr("收藏", "Favorite"),
                tint: isFav ? Color(prismHex: 0xFF7B93) : .white,
                isEnabled: currentCatalogTrack != nil && !isAppleMusicCompanion,
                size: 46,
                iconSize: 20
            ) {
                if let track = currentCatalogTrack, !isAppleMusicCompanion {
                    appActions?.toggleFavorite(track)
                }
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Queue Page

    private static let radioTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private func queuePage(bottomInset: CGFloat) -> some View {
        let queue = uiState.playbackState.queue
        let currentIndex = uiState.playbackState.currentIndex
        let isRadioActive = uiState.radioState.active
        let isAppleMusicCompanion = uiState.playbackState.isAppleMusicCompanion
        let isPlayingNow = uiState.playbackState.isPlaying
        let resolvedCovers = uiState.resolvedOnlineCovers
        let artRev = uiState.artworkRevision
        let onlineEnabled = uiState.settings.onlineMaterialsEnabled

        let now = Date()
        let upcomingRadioPrograms: [HitsProgram] = {
            guard isRadioActive, let schedule = uiState.radioState.schedule else { return [] }
            let activeTrackId = uiState.playbackState.currentTrack?.id
            let currentProgram = schedule.programs.first { $0.window.contains(now) }
                ?? schedule.programs.first { program in
                    guard let activeTrackId else { return false }
                    return activeTrackId == program.id || activeTrackId == "hits:\(program.id)"
                }
            let cutoff = currentProgram?.window.end ?? now
            return Array(
                schedule.programs
                    .filter { program in
                        program.id != currentProgram?.id
                            && !program.window.contains(now)
                            && program.window.start >= cutoff.addingTimeInterval(-1.0)
                            && program.window.end > now
                    }
                    .sorted { $0.window.start < $1.window.start }
                    .prefix(24)
            )
        }()

        return VStack(spacing: 0) {
            if isRadioActive {
                HStack(spacing: 6) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 12, weight: .semibold))
                    Text(PrismL10n.tr("HITS 直播电台 · 即将播出", "HITS Live Radio · Coming Up"))
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.white.opacity(0.16)))
                .padding(.top, 6)
                .padding(.bottom, 4)

                if upcomingRadioPrograms.isEmpty {
                    Spacer()
                    PrismEmptyStateView(
                        title: PrismL10n.tr("暂无后续节目", "No upcoming programs"),
                        detail: PrismL10n.tr("当前节目表播完后将自动刷新。", "The schedule refreshes automatically when new programs arrive."),
                        systemName: "dot.radiowaves.left.and.right",
                        foregroundOverride: .white
                    )
                    Spacer()
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 4) {
                            ForEach(upcomingRadioPrograms) { program in
                                HStack(spacing: 12) {
                                    ArtworkImageView(
                                        uri: program.coverUrl,
                                        cornerRadius: 8,
                                        variantSeed: program.id,
                                        revision: artRev,
                                        targetPixelSize: 160,
                                        onlineAllowed: onlineEnabled
                                    )
                                    .frame(width: 44, height: 44)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(program.title)
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        if !program.artist.isEmpty {
                                            Text(program.artist)
                                                .font(.system(size: 12))
                                                .foregroundStyle(Color.white.opacity(0.84))
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer(minLength: 6)
                                    Text(Self.radioTimeFormatter.string(from: program.window.start))
                                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(Color.white.opacity(0.84))
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 6)
                                .padding(.horizontal, 8)
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }
            } else {
                if isAppleMusicCompanion {
                    HStack(spacing: 6) {
                        Image(systemName: "applelogo")
                            .font(.system(size: 12, weight: .semibold))
                        Text(PrismL10n.tr("Apple Music 联动中 · 队列由系统音乐控制", "Apple Music linked · Queue managed by Music.app"))
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.white.opacity(0.16)))
                    .padding(.top, 6)
                    .padding(.bottom, 4)
                }

                if queue.isEmpty {
                    Spacer()
                    PrismEmptyStateView(
                        title: PrismL10n.tr("队列是空的", "Queue is empty"),
                        detail: PrismL10n.tr("播放一首歌或把歌曲添加到队列。", "Play a song or add tracks to the queue."),
                        systemName: "list.bullet",
                        foregroundOverride: .white
                    )
                    Spacer()
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 4) {
                            let queueItems = queue.enumerated().map {
                                QueueRowItem(offset: $0.offset, track: $0.element)
                            }
                            ForEach(queueItems) { row in
                                let index = row.offset
                                let track = row.track
                                let isCurrent = index == currentIndex
                                HStack(spacing: 12) {
                                    Button {
                                        guard !isAppleMusicCompanion else { return }
                                        appActions?.playQueueIndex(index)
                                    } label: {
                                        HStack(spacing: 12) {
                                            ArtworkImageView(
                                                uri: resolvedCovers[track.id] ?? track.artworkUri,
                                                cornerRadius: 8,
                                                variantSeed: track.id,
                                                revision: artRev,
                                                targetPixelSize: 256,
                                                onlineAllowed: onlineEnabled
                                            )
                                            .frame(width: 44, height: 44)

                                            VStack(alignment: .leading, spacing: 2) {
                                                HStack(spacing: 6) {
                                                    if isCurrent {
                                                        Image(systemName: isPlayingNow ? "waveform" : "pause.fill")
                                                            .font(.system(size: 11, weight: .bold))
                                                            .foregroundStyle(.white)
                                                            .symbolEffect(
                                                                .variableColor.iterative,
                                                                isActive: isPlayingNow && animate
                                                            )
                                                    }
                                                    Text(track.title)
                                                        .font(.system(size: 14, weight: isCurrent ? .bold : .semibold))
                                                        .foregroundStyle(.white)
                                                        .lineLimit(2)
                                                }
                                                if !track.artist.isEmpty {
                                                    Text(track.artist)
                                                        .font(.system(size: 12))
                                                        .foregroundStyle(Color.white.opacity(0.84))
                                                        .lineLimit(1)
                                                }
                                            }
                                            Spacer(minLength: 4)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(isAppleMusicCompanion)

                                    if !isAppleMusicCompanion {
                                        PrismGlassIconButton(
                                            systemName: "ellipsis",
                                            accessibilityLabel: PrismL10n.tr("队列选项", "Queue options"),
                                            tint: Color.white.opacity(0.86),
                                            size: 44,
                                            iconSize: 16
                                        ) {
                                            queueActionIndex = index
                                        }
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(isCurrent ? Color.white.opacity(0.14) : Color.clear)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .strokeBorder(
                                                    Color.white.opacity(isCurrent ? 0.18 : 0.0),
                                                    lineWidth: 0.6
                                                )
                                        )
                                )
                                .padding(.horizontal, 8)
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }
            }

            if let current = uiState.playbackState.currentTrack {
                VStack(spacing: 0) {
                    Rectangle()
                        .fill(Color.white.opacity(0.16))
                        .frame(height: 0.5)

                    HStack(spacing: 10) {
                        ArtworkImageView(
                            uri: resolvedCovers[current.id] ?? current.artworkUri,
                            cornerRadius: 8,
                            variantSeed: current.id,
                            revision: artRev,
                            targetPixelSize: 256,
                            onlineAllowed: onlineEnabled
                        )
                        .frame(width: 40, height: 40)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(current.title)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Text(current.artist)
                                .font(.system(size: 11))
                                .foregroundStyle(Color.white.opacity(0.84))
                                .lineLimit(1)
                        }
                        Spacer()
                        PrismGlassIconButton(
                            systemName: uiState.playbackState.isPlaying ? "pause.fill" : "play.fill",
                            accessibilityLabel: uiState.playbackState.isPlaying ? PrismL10n.tr("暂停", "Pause") : PrismL10n.tr("播放", "Play"),
                            tint: .white,
                            size: 44,
                            iconSize: 18
                        ) {
                            appActions?.togglePlayPause()
                        }
                        PrismGlassIconButton(
                            systemName: "forward.end.fill",
                            accessibilityLabel: PrismL10n.tr("下一首", "Next"),
                            tint: .white,
                            isEnabled: !uiState.radioState.active && uiState.playbackState.canSkipNext,
                            size: 44,
                            iconSize: 17
                        ) {
                            appActions?.nextTrack()
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 8)
                    .padding(.bottom, max(bottomInset, 10))
                }
                .background(Color.white.opacity(0.06))
            }
        }
    }
}

// MARK: - Queue Row Identity (Prevents Stale Artwork Cell Reuse on Reorder)

private struct QueueRowItem: Identifiable {
    let offset: Int
    let track: PlaybackTrack
    var id: String { "\(offset)|\(track.id)" }
}

// MARK: - Axis-Locked Horizontal Page Pan Gesture (Zero ScrollView Conflict, Zero Child Hosting VC!)

private struct HorizontalPagePanGestureView: UIViewRepresentable {
    let isEnabled: Bool
    let isSeekExclusionActive: Bool
    let presentationModel: FullPlayPresentationModel
    let seekBarFrameBox: SeekBarWindowFrameBox
    let onChanged: @MainActor (CGFloat) -> Void
    let onEnded: @MainActor (CGFloat, CGFloat) -> Void
    let onCancelled: @MainActor () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            isEnabled: isEnabled,
            isSeekExclusionActive: isSeekExclusionActive,
            presentationModel: presentationModel,
            seekBarFrameBox: seekBarFrameBox,
            onChanged: onChanged,
            onEnded: onEnded,
            onCancelled: onCancelled
        )
    }

    func makeUIView(context: Context) -> PagerGestureProbeUIView {
        let probe = PagerGestureProbeUIView()
        probe.backgroundColor = .clear
        probe.isUserInteractionEnabled = false
        let coordinator = context.coordinator
        coordinator.probeView = probe
        probe.onWindowChanged = { [weak coordinator, weak probe] in
            guard let coordinator, let probe else { return }
            coordinator.attachIfNeeded(for: probe)
        }
        coordinator.attachIfNeeded(for: probe)
        return probe
    }

    func updateUIView(_ uiView: PagerGestureProbeUIView, context: Context) {
        let coordinator = context.coordinator
        coordinator.probeView = uiView
        coordinator.isEnabled = isEnabled
        coordinator.isSeekExclusionActive = isSeekExclusionActive
        coordinator.presentationModel = presentationModel
        coordinator.seekBarFrameBox = seekBarFrameBox
        coordinator.onChanged = onChanged
        coordinator.onEnded = onEnded
        coordinator.onCancelled = onCancelled
        coordinator.attachIfNeeded(for: uiView)
    }

    static func dismantleUIView(_ uiView: PagerGestureProbeUIView, coordinator: Coordinator) {
        uiView.onWindowChanged = nil
        coordinator.detach()
    }

    final class PagerGestureProbeUIView: UIView {
        var onWindowChanged: (@MainActor () -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindowChanged?()
        }

        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            onWindowChanged?()
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        weak var probeView: UIView?
        private weak var attachedHostView: UIView?
        private lazy var panRecognizer: UIPanGestureRecognizer = {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.delegate = self
            pan.cancelsTouchesInView = true
            return pan
        }()

        var isEnabled: Bool
        var isSeekExclusionActive: Bool
        var presentationModel: FullPlayPresentationModel
        var seekBarFrameBox: SeekBarWindowFrameBox
        var onChanged: @MainActor (CGFloat) -> Void
        var onEnded: @MainActor (CGFloat, CGFloat) -> Void
        var onCancelled: @MainActor () -> Void

        init(
            isEnabled: Bool,
            isSeekExclusionActive: Bool,
            presentationModel: FullPlayPresentationModel,
            seekBarFrameBox: SeekBarWindowFrameBox,
            onChanged: @escaping @MainActor (CGFloat) -> Void,
            onEnded: @escaping @MainActor (CGFloat, CGFloat) -> Void,
            onCancelled: @escaping @MainActor () -> Void
        ) {
            self.isEnabled = isEnabled
            self.isSeekExclusionActive = isSeekExclusionActive
            self.presentationModel = presentationModel
            self.seekBarFrameBox = seekBarFrameBox
            self.onChanged = onChanged
            self.onEnded = onEnded
            self.onCancelled = onCancelled
            super.init()
        }

        func attachIfNeeded(for probe: UIView) {
            guard probe.window != nil else {
                detach()
                return
            }
            var host: UIView = probe
            while let superview = host.superview, !(superview is UIWindow) {
                host = superview
            }
            if attachedHostView === host {
                panRecognizer.isEnabled = isEnabled
                return
            }
            detach()
            host.addGestureRecognizer(panRecognizer)
            panRecognizer.isEnabled = isEnabled
            attachedHostView = host
        }

        func detach() {
            if let attached = attachedHostView {
                attached.removeGestureRecognizer(panRecognizer)
                attachedHostView = nil
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard isEnabled,
                  presentationModel.isOpen,
                  presentationModel.isVisible,
                  presentationModel.isSettledOpen,
                  !presentationModel.isPulling,
                  !presentationModel.hasTriggeredDismiss,
                  let probe = probeView,
                  let window = probe.window,
                  !probe.isHidden else {
                return false
            }
            let pointInProbe = touch.location(in: probe)
            guard probe.bounds.contains(pointInProbe) else {
                return false
            }
            if isSeekExclusionActive,
               let seekView = seekBarFrameBox.view,
               seekView.window === window {
                let pointInSeek = touch.location(in: seekView)
                if seekView.bounds.insetBy(dx: -12, dy: -14).contains(pointInSeek) {
                    return false
                }
            }
            return true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard isEnabled,
                  presentationModel.isOpen,
                  presentationModel.isVisible,
                  presentationModel.isSettledOpen,
                  !presentationModel.isPulling,
                  !presentationModel.hasTriggeredDismiss,
                  let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let probe = probeView,
                  let window = probe.window,
                  !probe.isHidden else {
                return false
            }

            let pointInProbe = pan.location(in: probe)
            guard probe.bounds.contains(pointInProbe) else {
                return false
            }

            if isSeekExclusionActive,
               let seekView = seekBarFrameBox.view,
               seekView.window === window {
                let pointInSeek = pan.location(in: seekView)
                if seekView.bounds.insetBy(dx: -12, dy: -14).contains(pointInSeek) {
                    return false
                }
            }

            let velocity = pan.velocity(in: window)
            let translation = pan.translation(in: window)
            return FullPlayPagerMetrics.horizontalAxisLocked(
                velocityX: velocity.x,
                velocityY: velocity.y,
                translationX: translation.x,
                translationY: translation.y
            )
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            false
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            guard isEnabled,
                  presentationModel.isOpen,
                  presentationModel.isVisible,
                  presentationModel.isSettledOpen,
                  !presentationModel.isPulling,
                  !presentationModel.hasTriggeredDismiss,
                  gestureRecognizer === panRecognizer,
                  let probe = probeView,
                  let window = probe.window,
                  let scrollView = otherGestureRecognizer.view as? UIScrollView,
                  otherGestureRecognizer === scrollView.panGestureRecognizer,
                  scrollView.window === window else {
                return false
            }
            let scrollFrameInProbe = scrollView.convert(scrollView.bounds, to: probe)
            return probe.bounds.intersects(scrollFrameInProbe)
        }

        @objc func handlePan(_ pan: UIPanGestureRecognizer) {
            guard let probe = probeView else { return }
            let ref = probe.window ?? probe.superview ?? probe
            let translation = pan.translation(in: ref)
            let velocity = pan.velocity(in: ref)
            switch pan.state {
            case .began, .changed:
                onChanged(translation.x)
            case .ended:
                onEnded(translation.x, velocity.x)
            case .cancelled, .failed:
                onCancelled()
            default:
                break
            }
        }
    }
}

// MARK: - Zero-Render Seek Bar Live UIView Reference Probe

private struct SeekBarFrameProbe: UIViewRepresentable {
    let frameBox: SeekBarWindowFrameBox

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        frameBox.view = view
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        if frameBox.view !== uiView {
            frameBox.view = uiView
        }
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: ()) {
        // Weak reference in SeekBarWindowFrameBox clears automatically when dismantled.
    }
}

// MARK: - Anchor-Zeroed Vertical Pull-Down Gesture (Window Reference Frame — Zero Frame-0 Jump!)

private struct VerticalPullDownGestureView: UIViewRepresentable {
    var leadingExclusionWidth: CGFloat = 0
    var trailingExclusionWidth: CGFloat = 0
    var seekBarFrameBox: SeekBarWindowFrameBox? = nil
    let presentationModel: FullPlayPresentationModel
    let onChanged: @MainActor (CGFloat) -> Void
    let onEnded: @MainActor (CGFloat, CGFloat) -> Void
    let onCancelled: @MainActor () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            leadingExclusionWidth: leadingExclusionWidth,
            trailingExclusionWidth: trailingExclusionWidth,
            seekBarFrameBox: seekBarFrameBox,
            presentationModel: presentationModel,
            onChanged: onChanged,
            onEnded: onEnded,
            onCancelled: onCancelled
        )
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        pan.delegate = context.coordinator
        pan.cancelsTouchesInView = false
        pan.delaysTouchesBegan = false
        pan.delaysTouchesEnded = false
        view.addGestureRecognizer(pan)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.leadingExclusionWidth = leadingExclusionWidth
        context.coordinator.trailingExclusionWidth = trailingExclusionWidth
        context.coordinator.seekBarFrameBox = seekBarFrameBox
        context.coordinator.presentationModel = presentationModel
        context.coordinator.onChanged = onChanged
        context.coordinator.onEnded = onEnded
        context.coordinator.onCancelled = onCancelled
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var leadingExclusionWidth: CGFloat
        var trailingExclusionWidth: CGFloat
        var seekBarFrameBox: SeekBarWindowFrameBox?
        var presentationModel: FullPlayPresentationModel
        var onChanged: @MainActor (CGFloat) -> Void
        var onEnded: @MainActor (CGFloat, CGFloat) -> Void
        var onCancelled: @MainActor () -> Void
        private var anchorTranslationY: CGFloat = 0

        init(
            leadingExclusionWidth: CGFloat,
            trailingExclusionWidth: CGFloat,
            seekBarFrameBox: SeekBarWindowFrameBox?,
            presentationModel: FullPlayPresentationModel,
            onChanged: @escaping @MainActor (CGFloat) -> Void,
            onEnded: @escaping @MainActor (CGFloat, CGFloat) -> Void,
            onCancelled: @escaping @MainActor () -> Void
        ) {
            self.leadingExclusionWidth = leadingExclusionWidth
            self.trailingExclusionWidth = trailingExclusionWidth
            self.seekBarFrameBox = seekBarFrameBox
            self.presentationModel = presentationModel
            self.onChanged = onChanged
            self.onEnded = onEnded
            self.onCancelled = onCancelled
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard presentationModel.isOpen,
                  presentationModel.isVisible,
                  !presentationModel.hasTriggeredDismiss else {
                return false
            }
            if touch.view is UIControl {
                return false
            }
            guard let view = gestureRecognizer.view else { return true }
            let location = touch.location(in: view)
            if leadingExclusionWidth > 0 && location.x < leadingExclusionWidth {
                return false
            }
            if trailingExclusionWidth > 0 && location.x > view.bounds.width - trailingExclusionWidth {
                return false
            }
            if let seekView = seekBarFrameBox?.view,
               let window = view.window,
               seekView.window === window {
                let pointInSeek = touch.location(in: seekView)
                if seekView.bounds.insetBy(dx: -12, dy: -14).contains(pointInSeek) {
                    return false
                }
            }
            return true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard presentationModel.isOpen,
                  presentationModel.isVisible,
                  !presentationModel.hasTriggeredDismiss,
                  let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let view = pan.view else {
                return false
            }
            if let seekView = seekBarFrameBox?.view,
               let window = view.window,
               seekView.window === window {
                let pointInSeek = pan.location(in: seekView)
                if seekView.bounds.insetBy(dx: -12, dy: -14).contains(pointInSeek) {
                    return false
                }
            }
            let ref = view.window ?? view.superview ?? view
            let velocity = pan.velocity(in: ref)
            let translation = pan.translation(in: ref)
            return FullPlayPagerMetrics.verticalPullShouldBegin(
                velocityX: velocity.x,
                velocityY: velocity.y,
                translationY: translation.y
            )
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            false
        }

        @objc func handlePan(_ pan: UIPanGestureRecognizer) {
            guard let view = pan.view else { return }
            let ref = view.window ?? view.superview ?? view
            let translation = pan.translation(in: ref)
            let velocity = pan.velocity(in: ref)
            switch pan.state {
            case .began:
                anchorTranslationY = translation.y
                onChanged(0)
            case .changed:
                onChanged(translation.y - anchorTranslationY)
            case .ended:
                let deltaY = translation.y - anchorTranslationY
                anchorTranslationY = 0
                onEnded(deltaY, velocity.y)
            case .cancelled, .failed:
                anchorTranslationY = 0
                onCancelled()
            default:
                break
            }
        }
    }
}

// MARK: - Isolated 200ms Progress Scrubber Container (With Isolated Live Radio Bridge)

private struct FullPlayProgressScrubberContainer: View {
    @EnvironmentObject private var progressState: PlaybackProgressState

    let trackId: String
    let fallbackDurationMs: Int64
    let radioDurationMs: Int64
    let canSeek: Bool
    let isLive: Bool
    let seekBarFrameBox: SeekBarWindowFrameBox
    let onSeek: (Int64) -> Void

    var body: some View {
        if isLive {
            RadioLiveProgressBridge(
                trackId: trackId,
                playerPositionMs: progressState.positionMs,
                playerDurationMs: progressState.durationMs,
                fallbackDurationMs: fallbackDurationMs,
                radioDurationMs: radioDurationMs,
                seekBarFrameBox: seekBarFrameBox
            )
        } else {
            FullPlaySeekBarView(
                trackId: trackId,
                positionMs: progressState.positionMs,
                durationMs: progressState.durationMs > 0 ? progressState.durationMs : fallbackDurationMs,
                canSeek: canSeek,
                seekBarFrameBox: seekBarFrameBox,
                onSeek: onSeek
            )
        }
    }
}

/// Subscribes to `RadioProgressState` ONLY while live Radio is active so normal playback never observes 1s radio ticks.
private struct RadioLiveProgressBridge: View {
    @EnvironmentObject private var radioProgress: RadioProgressState

    let trackId: String
    let playerPositionMs: Int64
    let playerDurationMs: Int64
    let fallbackDurationMs: Int64
    let radioDurationMs: Int64
    let seekBarFrameBox: SeekBarWindowFrameBox

    var body: some View {
        let effectiveRadioDur = radioProgress.durationMs > 0 ? radioProgress.durationMs : radioDurationMs
        let effectiveDuration: Int64
        let effectivePosition: Int64
        if playerDurationMs > 0 {
            effectiveDuration = playerDurationMs
            effectivePosition = (playerPositionMs <= 0 && radioProgress.elapsedMs > 0)
                ? radioProgress.elapsedMs
                : playerPositionMs
        } else if effectiveRadioDur > 0 {
            effectiveDuration = effectiveRadioDur
            effectivePosition = radioProgress.elapsedMs > 0 ? radioProgress.elapsedMs : playerPositionMs
        } else {
            effectiveDuration = fallbackDurationMs
            effectivePosition = playerPositionMs > 0 ? playerPositionMs : radioProgress.elapsedMs
        }

        let clampedPos = effectiveDuration > 0
            ? min(max(effectivePosition, 0), effectiveDuration)
            : max(effectivePosition, 0)

        return FullPlaySeekBarView(
            trackId: trackId,
            positionMs: clampedPos,
            durationMs: effectiveDuration,
            canSeek: false,
            seekBarFrameBox: seekBarFrameBox,
            onSeek: { _ in }
        )
    }
}

// MARK: - Expandable Tactile Playback Seek Bar

private struct FullPlaySeekBarView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let trackId: String
    let positionMs: Int64
    let durationMs: Int64
    let canSeek: Bool
    let seekBarFrameBox: SeekBarWindowFrameBox
    let onSeek: (Int64) -> Void

    @GestureState private var isGestureActive = false
    @State private var dragFraction: Double?

    private var isDragging: Bool {
        canSeek && isGestureActive && dragFraction != nil
    }

    private var showsProgress: Bool {
        durationMs > 0
    }

    private var activeFraction: Double {
        if canSeek, let dragFraction, isGestureActive { return dragFraction }
        guard showsProgress else { return 0 }
        return min(max(Double(positionMs) / Double(durationMs), 0), 1)
    }

    var body: some View {
        let trackHeight: CGFloat = (canSeek && isDragging) ? 13 : 6
        let trackBg = Color.white.opacity(canSeek ? 0.30 : 0.24)

        VStack(spacing: 6) {
            GeometryReader { proxy in
                let width = max(proxy.size.width, 1)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(trackBg)
                        .frame(height: trackHeight)
                    if showsProgress {
                        Capsule()
                            .fill(Color.white)
                            .frame(width: max(0, width * CGFloat(activeFraction)), height: trackHeight)
                    }
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($isGestureActive) { _, state, _ in
                            state = true
                        }
                        .onChanged { value in
                            guard canSeek, showsProgress else { return }
                            dragFraction = min(max(Double(value.location.x / width), 0), 1)
                        }
                        .onEnded { value in
                            defer { dragFraction = nil }
                            guard canSeek, showsProgress else { return }
                            let finalFraction = min(max(Double(value.location.x / width), 0), 1)
                            onSeek(Int64((finalFraction * Double(durationMs)).rounded()))
                        }
                )
            }
            .frame(height: 36)
            .background(SeekBarFrameProbe(frameBox: seekBarFrameBox))
            .allowsHitTesting(canSeek)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.78), value: isDragging)
            .accessibilityLabel(PrismL10n.tr("播放进度", "Playback position"))
            .onChange(of: trackId) { _, _ in
                dragFraction = nil
            }
            .onChange(of: isGestureActive) { _, active in
                if !active {
                    dragFraction = nil
                }
            }

            HStack {
                Text(prismFormatDuration(showsProgress ? Int64((activeFraction * Double(durationMs)).rounded()) : max(0, positionMs)))
                Spacer()
                Text(prismFormatDuration(max(0, durationMs)))
            }
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .foregroundStyle(Color.white.opacity(0.84))
        }
    }
}
