import CoreGraphics
import Foundation
import SwiftUI
import XCTest
#if canImport(UIKit)
import UIKit
#endif
@testable import PrismFlow

final class FullPlayAndBackdropTests: XCTestCase {

    // MARK: - Adaptive Pale-Cover Velvet Luminance Compression (WCAG >= 5.5:1)

    func testAdaptiveVelvetGuardGuaranteesWCAGContrastAcrossFullLuminanceRange() {
        // Every luminance point from pure black (0.00) to pure white (1.00) must hold >= 5.5:1
        // contrast for pure-white text even under an accent-orb peak in the middle Queue/Lyrics band!
        for step in 0...100 {
            let coverBrightness = Double(step) / 100.0
            let contrastWithOrb = AmbientBackdropLuminanceGuard.worstCaseWhiteInkContrastRatio(
                coverBrightness: coverBrightness,
                includeAccentOrb: true
            )
            let contrastWithoutOrb = AmbientBackdropLuminanceGuard.worstCaseWhiteInkContrastRatio(
                coverBrightness: coverBrightness,
                includeAccentOrb: false
            )
            XCTAssertGreaterThanOrEqual(
                contrastWithOrb,
                5.5,
                "Expected >= 5.5:1 contrast with accent orb at coverBrightness=\(coverBrightness), got \(contrastWithOrb)"
            )
            XCTAssertGreaterThanOrEqual(
                contrastWithoutOrb,
                5.5,
                "Expected >= 5.5:1 contrast without accent orb at coverBrightness=\(coverBrightness), got \(contrastWithoutOrb)"
            )
        }
    }

    func testAdaptiveVelvetGuardKeepsDarkCoversVividAndCompressesPaleCovers() {
        // Dark/saturated cover (e.g. coverLuminance = 0.18): minimal velvet touch (0.12), full glow!
        let dark = AmbientBackdropLuminanceGuard.profile(for: 0.18)
        XCTAssertEqual(dark.brightFactor, 0.0, accuracy: 0.0001)
        XCTAssertEqual(dark.velvetGuard, 0.12, accuracy: 0.0001)
        XCTAssertEqual(dark.silkPlusLighterOpacity, 0.34, accuracy: 0.0001)
        XCTAssertEqual(dark.silkScreenOpacity, 0.30, accuracy: 0.0001)
        XCTAssertEqual(dark.primaryOrbOpacity, 0.56, accuracy: 0.0001)

        // Bright/pale/B&W cover (e.g. Last Christmas at coverLuminance = 0.95):
        // additive layers dialed back and uniform full-height velvet darkening smoothly capped at 0.48!
        let pale = AmbientBackdropLuminanceGuard.profile(for: 0.95)
        XCTAssertEqual(pale.brightFactor, 1.0, accuracy: 0.0001)
        XCTAssertEqual(pale.velvetGuard, 0.48, accuracy: 0.0001)
        XCTAssertEqual(pale.silkPlusLighterOpacity, 0.08, accuracy: 0.0001)
        XCTAssertEqual(pale.silkScreenOpacity, 0.06, accuracy: 0.0001)
        XCTAssertEqual(pale.primaryOrbOpacity, 0.24, accuracy: 0.0001)
        XCTAssertGreaterThanOrEqual(
            AmbientBackdropLuminanceGuard.worstCaseWhiteInkContrastRatio(coverBrightness: 0.95),
            5.5
        )
        XCTAssertGreaterThanOrEqual(
            AmbientBackdropLuminanceGuard.worstCaseWhiteInkContrastRatio(coverBrightness: 1.00),
            5.5
        )

        // Verify actual `deepBase` jewel swatch luminance cap (<= 0.18 sRGB even on pure white!)
        // and actual worst-case rendered contrast (including full 0.46 accent orb peak) >= 5.5:1!
        let whiteDeepBase = AmbientBackdropLuminanceGuard.jewelSwatchRGB(
            r: 1.0,
            g: 1.0,
            b: 1.0,
            lightTarget: 0.22,
            maxLuminance: AmbientBackdropLuminanceGuard.deepBaseMaxLuminance
        )
        let whiteDeepBaseLum = 0.2126 * whiteDeepBase.r + 0.7152 * whiteDeepBase.g + 0.0722 * whiteDeepBase.b
        XCTAssertLessThanOrEqual(whiteDeepBaseLum, 0.1801)
        let fullOrbPreVelvet = 1.0 - (1.0 - (1.0 - (1.0 - min(1.0 * pale.silkBaseOpacity + whiteDeepBaseLum * (1.0 - pale.silkBaseOpacity) + 1.0 * pale.silkPlusLighterOpacity, 1.0)) * (1.0 - pale.silkScreenOpacity))) * (1.0 - AmbientBackdropLuminanceGuard.accentOrbMaxLuminance * pale.primaryOrbOpacity)
        let fullOrbOut = fullOrbPreVelvet * (1.0 - pale.velvetGuard)
        let fullOrbContrast = (1.0 + 0.05) / (AmbientBackdropLuminanceGuard.srgbToLinear(fullOrbOut) + 0.05)
        XCTAssertGreaterThanOrEqual(fullOrbContrast, 5.5)

        // Monotonicity: velvet darkening never decreases as cover brightness increases.
        let mid = AmbientBackdropLuminanceGuard.profile(for: 0.52)
        XCTAssertGreaterThan(mid.velvetGuard, dark.velvetGuard)
        XCTAssertLessThan(mid.velvetGuard, pale.velvetGuard)
        XCTAssertLessThan(mid.silkPlusLighterOpacity, dark.silkPlusLighterOpacity)
        XCTAssertGreaterThan(mid.silkPlusLighterOpacity, pale.silkPlusLighterOpacity)
    }

    #if canImport(UIKit)
    func testSilkLuminanceSamplingAndWeakCachingForWhiteAndDarkCovers() throws {
        func makeSolidImage(r: UInt8, g: UInt8, b: UInt8) throws -> UIImage {
            let side = 32
            var bytes = [UInt8](repeating: 0, count: side * side * 4)
            for i in 0..<(side * side) {
                bytes[i * 4 + 0] = r
                bytes[i * 4 + 1] = g
                bytes[i * 4 + 2] = b
                bytes[i * 4 + 3] = 255
            }
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            let cgImage: CGImage? = bytes.withUnsafeMutableBytes { buf in
                guard let ptr = buf.baseAddress,
                      let ctx = CGContext(
                        data: ptr,
                        width: side,
                        height: side,
                        bitsPerComponent: 8,
                        bytesPerRow: side * 4,
                        space: colorSpace,
                        bitmapInfo: bitmapInfo
                      ) else { return nil }
                return ctx.makeImage()
            }
            return UIImage(cgImage: try XCTUnwrap(cgImage))
        }

        let whiteImage = try makeSolidImage(r: 250, g: 250, b: 250)
        let darkImage = try makeSolidImage(r: 24, g: 28, b: 42)

        let whiteLum = try XCTUnwrap(AmbientBackdropLuminanceGuard.cachedSilkLuminance(for: whiteImage))
        let whiteLumCached = try XCTUnwrap(AmbientBackdropLuminanceGuard.cachedSilkLuminance(for: whiteImage))
        let darkLum = try XCTUnwrap(AmbientBackdropLuminanceGuard.cachedSilkLuminance(for: darkImage))

        XCTAssertEqual(whiteLum, whiteLumCached, accuracy: 0.00001)
        XCTAssertGreaterThan(whiteLum, 0.90)
        XCTAssertLessThan(darkLum, 0.18)

        // Even when mesh clamps swatches to 0.65, combining with white silkImage surfaces true > 0.90 brightness!
        let fallbackMesh = PrismFlowMesh.fallback(seed: "white-cover-test")
        let combined = AmbientBackdropLuminanceGuard.coverBrightness(mesh: fallbackMesh, silkLuminance: whiteLum)
        XCTAssertGreaterThan(combined, 0.90)
        XCTAssertEqual(AmbientBackdropLuminanceGuard.profile(for: combined).velvetGuard, 0.48, accuracy: 0.001)
    }
    #endif

    // MARK: - GlowMusic Pure-White Optical DOF Lyric Immersion Metrics

    func testGlowLyricPureWhiteAlphaAndOpticalDOFProgression() {
        // Active line: pure white (1.0), 0pt blur
        XCTAssertEqual(GlowLyricImmersionMetrics.lineAlpha(distance: 0, isEmphasized: true, isBrowsing: false), 1.0, accuracy: 0.0001)
        XCTAssertEqual(GlowLyricImmersionMetrics.blurRadius(distance: 0, isEmphasized: true, isBrowsing: false, reduceMotion: false), 0.0, accuracy: 0.0001)

        // Distance-graded pure-white inactive translucency: 0.44 -> 0.35 -> 0.27
        let a1 = GlowLyricImmersionMetrics.lineAlpha(distance: 1, isEmphasized: false, isBrowsing: false)
        let a2 = GlowLyricImmersionMetrics.lineAlpha(distance: 2, isEmphasized: false, isBrowsing: false)
        let a3 = GlowLyricImmersionMetrics.lineAlpha(distance: 3, isEmphasized: false, isBrowsing: false)
        let a6 = GlowLyricImmersionMetrics.lineAlpha(distance: 6, isEmphasized: false, isBrowsing: false)
        XCTAssertEqual(a1, 0.44, accuracy: 0.0001)
        XCTAssertEqual(a2, 0.35, accuracy: 0.0001)
        XCTAssertEqual(a3, 0.27, accuracy: 0.0001)
        XCTAssertEqual(a6, 0.27, accuracy: 0.0001)

        // Progressive optical Gaussian blur: 1.8pt -> 2.7pt -> 3.5pt
        let b1 = GlowLyricImmersionMetrics.blurRadius(distance: 1, isEmphasized: false, isBrowsing: false, reduceMotion: false)
        let b2 = GlowLyricImmersionMetrics.blurRadius(distance: 2, isEmphasized: false, isBrowsing: false, reduceMotion: false)
        let b3 = GlowLyricImmersionMetrics.blurRadius(distance: 3, isEmphasized: false, isBrowsing: false, reduceMotion: false)
        XCTAssertEqual(b1, 1.8, accuracy: 0.0001)
        XCTAssertEqual(b2, 2.7, accuracy: 0.0001)
        XCTAssertEqual(b3, 3.5, accuracy: 0.0001)

        // Instant browse unblur: 0pt blur + 0.68 pure-white lift
        XCTAssertEqual(GlowLyricImmersionMetrics.lineAlpha(distance: 3, isEmphasized: false, isBrowsing: true), 0.68, accuracy: 0.0001)
        XCTAssertEqual(GlowLyricImmersionMetrics.blurRadius(distance: 3, isEmphasized: false, isBrowsing: true, reduceMotion: false), 0.0, accuracy: 0.0001)

        // Reduce Motion and iOS 17 (no scroll-phase unblur) disable blur cleanly while preserving pure-white hierarchy
        XCTAssertEqual(GlowLyricImmersionMetrics.blurRadius(distance: 3, isEmphasized: false, isBrowsing: false, reduceMotion: true), 0.0, accuracy: 0.0001)
        XCTAssertEqual(GlowLyricImmersionMetrics.blurRadius(distance: 3, isEmphasized: false, isBrowsing: false, reduceMotion: false, supportsScrollUnblur: false), 0.0, accuracy: 0.0001)

        // Karaoke unsung pure-white sweep (0.42 -> 1.0) & translation alpha (lineAlpha * 0.80)
        XCTAssertEqual(GlowLyricImmersionMetrics.karaokeCharacterAlpha(partialFraction: 0.0), 0.42, accuracy: 0.0001)
        XCTAssertEqual(GlowLyricImmersionMetrics.karaokeCharacterAlpha(partialFraction: 0.5), 0.71, accuracy: 0.0001)
        XCTAssertEqual(GlowLyricImmersionMetrics.karaokeCharacterAlpha(partialFraction: 1.0), 1.0, accuracy: 0.0001)
        XCTAssertEqual(GlowLyricImmersionMetrics.translationAlpha(forLineAlpha: 1.0), 0.80, accuracy: 0.0001)
        XCTAssertEqual(GlowLyricImmersionMetrics.translationAlpha(forLineAlpha: 0.44), 0.352, accuracy: 0.0001)
    }

    // MARK: - FullPlay Cover Layout & Unified 3-Page Horizontal Pager Metrics

    func testFullPlayCoverLayoutAndPagerAxisLockMetrics() {
        // Cover layout fits cleanly across SE, Pro, and Pro Max portrait viewports
        let se = FullPlayLayoutMetrics.coverLayout(in: CGSize(width: 375, height: 667), compact: false)
        let pro = FullPlayLayoutMetrics.coverLayout(in: CGSize(width: 393, height: 852), compact: false)
        let maxPhone = FullPlayLayoutMetrics.coverLayout(in: CGSize(width: 430, height: 932), compact: false)

        XCTAssertGreaterThanOrEqual(se.coverSize, 160)
        XCTAssertLessThanOrEqual(maxPhone.coverSize, 368)
        XCTAssertEqual(pro.coverRect.width, pro.coverSize, accuracy: 0.01)
        XCTAssertEqual(pro.coverRect.midX, 393 * 0.5, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(pro.topPadding, 8)
        XCTAssertLessThanOrEqual(pro.topPadding, 36)

        // Axis lock: horizontal swipe locks, vertical scroll in Queue/Lyrics NEVER locks horizontally
        XCTAssertTrue(FullPlayPagerMetrics.horizontalAxisLocked(velocityX: -320, velocityY: 40, translationX: -14, translationY: 2))
        XCTAssertFalse(FullPlayPagerMetrics.horizontalAxisLocked(velocityX: 25, velocityY: -450, translationX: 3, translationY: -18))
        XCTAssertFalse(FullPlayPagerMetrics.horizontalAxisLocked(velocityX: 80, velocityY: 80, translationX: 10, translationY: 10))

        // Page resolution: distance (> 28%) and flick velocity (> 420 pt/s) advance/retreat within [0...2]
        XCTAssertEqual(FullPlayPagerMetrics.resolvedTargetPage(currentPage: 1, translationX: -140, velocityX: -100, pageWidth: 393), 2)
        XCTAssertEqual(FullPlayPagerMetrics.resolvedTargetPage(currentPage: 1, translationX: 140, velocityX: 100, pageWidth: 393), 0)
        XCTAssertEqual(FullPlayPagerMetrics.resolvedTargetPage(currentPage: 1, translationX: -24, velocityX: -650, pageWidth: 393), 2)
        XCTAssertEqual(FullPlayPagerMetrics.resolvedTargetPage(currentPage: 1, translationX: -40, velocityX: -100, pageWidth: 393), 1)
        XCTAssertEqual(FullPlayPagerMetrics.resolvedTargetPage(currentPage: 0, translationX: 200, velocityX: 800, pageWidth: 393), 0)
        XCTAssertEqual(FullPlayPagerMetrics.resolvedTargetPage(currentPage: 2, translationX: -200, velocityX: -800, pageWidth: 393), 2)

        // Edge rubber-banding & container presentation offsets
        XCTAssertEqual(FullPlayPagerMetrics.rubberBandedDragOffset(rawTranslationX: 100, currentPage: 0, pageWidth: 393), 24, accuracy: 0.01)
        XCTAssertEqual(FullPlayPagerMetrics.rubberBandedDragOffset(rawTranslationX: -100, currentPage: 2, pageWidth: 393), -24, accuracy: 0.01)
        XCTAssertEqual(FullPlayPagerMetrics.rubberBandedDragOffset(rawTranslationX: -100, currentPage: 1, pageWidth: 393), -100, accuracy: 0.01)

        XCTAssertEqual(FullPlayPagerMetrics.collapsedContainerOffsetY(screenHeight: 852, dockHeight: 64), 764, accuracy: 0.01)
        XCTAssertEqual(FullPlayPagerMetrics.effectiveCornerRadius(baseRadius: 0, totalOffsetY: 0), 0, accuracy: 0.01)
        XCTAssertEqual(FullPlayPagerMetrics.effectiveCornerRadius(baseRadius: 0, totalOffsetY: 120), 36, accuracy: 0.01)
        XCTAssertEqual(FullPlayPagerMetrics.effectiveCornerRadius(baseRadius: 36, totalOffsetY: 764), 36, accuracy: 0.01)

        // Monotonic pull-down recede (zero reverse bounce on deep pull >= 55% screen height)
        XCTAssertEqual(FullPlayPagerMetrics.effectiveRecede(recedeProgress: 1.0, pullOffsetY: 0, screenHeight: 852), 1.0, accuracy: 0.001)
        XCTAssertEqual(FullPlayPagerMetrics.effectiveRecede(recedeProgress: 1.0, pullOffsetY: 600, screenHeight: 852), 0.0, accuracy: 0.001)
        XCTAssertEqual(FullPlayPagerMetrics.effectiveRecede(recedeProgress: 0.5, pullOffsetY: 0, screenHeight: 852), 0.5, accuracy: 0.001)
    }

    func testFullPlayStatusBarCoverageThresholdAcrossOpenPullDownAndDismiss() {
        // Dynamic Island iPhone (topInset = 59): threshold = max(20, 59 * 0.55) = 32.45pt
        XCTAssertEqual(FullPlayPagerMetrics.statusBarCoverageThreshold(topInset: 59), 32.45, accuracy: 0.01)
        // Compact / non-notch iPhone (topInset = 20): minimum floor 20pt
        XCTAssertEqual(FullPlayPagerMetrics.statusBarCoverageThreshold(topInset: 20), 20, accuracy: 0.01)
        XCTAssertEqual(FullPlayPagerMetrics.statusBarCoverageThreshold(topInset: 0), 20, accuracy: 0.01)
        XCTAssertEqual(FullPlayPagerMetrics.statusBarCoverageThreshold(topInset: .nan), 20, accuracy: 0.01)

        // Open at rest (offset 0) covers status bar -> true (white status bar icons over FullPlay)
        XCTAssertTrue(
            FullPlayPagerMetrics.coversStatusBar(
                isOpen: true,
                hasTriggeredDismiss: false,
                containerOffsetY: 0,
                pullOffsetY: 0,
                topInset: 59
            )
        )
        // Subtle pull still above threshold (< 32.45pt) -> still covers status bar
        XCTAssertTrue(
            FullPlayPagerMetrics.coversStatusBar(
                isOpen: true,
                hasTriggeredDismiss: false,
                containerOffsetY: 0,
                pullOffsetY: 20,
                topInset: 59
            )
        )
        // Pulled past threshold (>= 32.45pt) -> false (exposes Light Mode white top edge -> crisp black status bar!)
        XCTAssertFalse(
            FullPlayPagerMetrics.coversStatusBar(
                isOpen: true,
                hasTriggeredDismiss: false,
                containerOffsetY: 0,
                pullOffsetY: 33,
                topInset: 59
            )
        )
        // Sliding up from bottom Dock (containerOffsetY = 764) -> false until sheet reaches status bar
        XCTAssertFalse(
            FullPlayPagerMetrics.coversStatusBar(
                isOpen: true,
                hasTriggeredDismiss: false,
                containerOffsetY: 764,
                pullOffsetY: 0,
                topInset: 59
            )
        )
        // Dismiss triggered (e.g. tapping chevron.down at offset 0) -> immediately false
        XCTAssertFalse(
            FullPlayPagerMetrics.coversStatusBar(
                isOpen: true,
                hasTriggeredDismiss: true,
                containerOffsetY: 0,
                pullOffsetY: 0,
                topInset: 59
            )
        )
        // Closed -> false; non-finite offsets -> false
        XCTAssertFalse(
            FullPlayPagerMetrics.coversStatusBar(
                isOpen: false,
                hasTriggeredDismiss: false,
                containerOffsetY: 0,
                pullOffsetY: 0,
                topInset: 59
            )
        )
        XCTAssertFalse(
            FullPlayPagerMetrics.coversStatusBar(
                isOpen: true,
                hasTriggeredDismiss: false,
                containerOffsetY: .nan,
                pullOffsetY: 0,
                topInset: 59
            )
        )
    }

    @MainActor
    func testFullPlayPresentationModelDefaultsAndStatusBarDragSessionLatch() {
        let model = FullPlayPresentationModel()
        XCTAssertEqual(model.progress, 0.0, accuracy: 0.0001)
        XCTAssertFalse(model.isVisible)
        XCTAssertFalse(model.isOpen)
        XCTAssertFalse(model.isPulling)
        XCTAssertFalse(model.isSettledOpen)
        XCTAssertFalse(model.hasTriggeredDismiss)
        XCTAssertFalse(model.isHeroCoverActive)
        XCTAssertFalse(model.coversStatusBar)
        XCTAssertFalse(model.hasLatchedDragStatusBarClear)
        XCTAssertEqual(model.activeTopInset, 0, accuracy: 0.01)
        XCTAssertEqual(model.activeBottomInset, 0, accuracy: 0.01)
        XCTAssertEqual(model.dockCoverRect, .zero)
        XCTAssertEqual(model.fullPlayCoverRect, .zero)

        // Opening stays coversStatusBar == false throughout animation, then flips ONCE post-settle
        model.isVisible = true
        model.isOpen = true
        model.isHeroCoverActive = true
        model.progress = 0.65
        XCTAssertFalse(model.coversStatusBar)
        model.markSettledOpen()
        XCTAssertEqual(model.progress, 1.0, accuracy: 0.0001)
        XCTAssertTrue(model.isSettledOpen)
        XCTAssertFalse(model.isHeroCoverActive)
        XCTAssertTrue(model.coversStatusBar)
        XCTAssertFalse(model.hasLatchedDragStatusBarClear)

        // Subtle pull staying >= 0.94 does not latch or flip status bar
        model.isPulling = true
        model.isSettledOpen = false
        model.handleDragProgress(0.96)
        XCTAssertTrue(model.coversStatusBar)
        XCTAssertFalse(model.hasLatchedDragStatusBarClear)

        // Crossing < 0.94 latches once and flips coversStatusBar -> false
        model.handleDragProgress(0.90)
        XCTAssertFalse(model.coversStatusBar)
        XCTAssertTrue(model.hasLatchedDragStatusBarClear)

        // Sliding up and down 20 times in a row across 0.70 <-> 1.02 triggers ZERO status-bar oscillations!
        var flipCount = 0
        for cycle in 0..<20 {
            let beforeDown = model.coversStatusBar
            model.handleDragProgress(0.70 + CGFloat(cycle % 3) * 0.04)
            if model.coversStatusBar != beforeDown { flipCount += 1 }

            let beforeUp = model.coversStatusBar
            model.handleDragProgress(1.02)
            if model.coversStatusBar != beforeUp { flipCount += 1 }
        }
        XCTAssertEqual(flipCount, 0)
        XCTAssertFalse(model.coversStatusBar)
        XCTAssertTrue(model.hasLatchedDragStatusBarClear)

        // Snap-back settle clears latch and restores coversStatusBar == true once settled
        model.markSettledOpen()
        XCTAssertTrue(model.coversStatusBar)
        XCTAssertFalse(model.hasLatchedDragStatusBarClear)

        // Dismiss completion resets warm-shell state cleanly
        model.markDismissed()
        XCTAssertEqual(model.progress, 0.0, accuracy: 0.0001)
        XCTAssertFalse(model.isVisible)
        XCTAssertFalse(model.isOpen)
        XCTAssertFalse(model.isHeroCoverActive)
        XCTAssertFalse(model.coversStatusBar)
        XCTAssertFalse(model.hasLatchedDragStatusBarClear)
    }

    // MARK: - Round 15: Shared-Element Hero Cover Flight, Single-Scalar Pull Physics & No-Title-Overlap Invariant

    func testFullPlayHeroCoverMetricsInterpolationCornersShadowAndNoTitleOverlapInvariant() {
        let dockRect = CGRect(x: 26, y: 724, width: 44, height: 44)
        let fullRect = CGRect(x: 31, y: 86.46, width: 368, height: 368)

        // Fixed-radius analytic shadow constants eliminate per-frame 120Hz Gaussian blur kernel recalculation
        XCTAssertEqual(FullPlayHeroCoverMetrics.fixedShadowColorOpacity, 0.34, accuracy: 0.0001)
        XCTAssertEqual(FullPlayHeroCoverMetrics.fixedShadowRadius, 14.0, accuracy: 0.001)
        XCTAssertEqual(FullPlayHeroCoverMetrics.fixedShadowY, 7.0, accuracy: 0.001)

        // p = 0.0: pixel-locked to Dock 44x44 r=10 with 0.0 GPU shadow alpha and constant 14pt/7pt analytic shadow
        let s0 = FullPlayHeroCoverMetrics.interpolate(progress: 0.0, dockRect: dockRect, fullRect: fullRect)
        XCTAssertEqual(s0.centerX, dockRect.midX, accuracy: 0.001)
        XCTAssertEqual(s0.centerY, dockRect.midY, accuracy: 0.001)
        XCTAssertEqual(s0.size, 44.0, accuracy: 0.001)
        XCTAssertEqual(s0.scale, 44.0 / 368.0, accuracy: 0.0001)
        XCTAssertEqual(s0.visualCornerRadius, 10.0, accuracy: 0.001)
        XCTAssertEqual(s0.unscaledCornerRadius * s0.scale, 10.0, accuracy: 0.001)
        XCTAssertEqual(s0.shadowOpacityFactor, 0.0, accuracy: 0.0001)
        XCTAssertEqual(s0.shadowOpacity, 0.0, accuracy: 0.0001)
        XCTAssertEqual(s0.shadowRadius, 14.0, accuracy: 0.0001)
        XCTAssertEqual(s0.shadowY, 7.0, accuracy: 0.0001)

        // p = 0.5: exact midpoint, exact visual corner radius 14pt, 0.5 GPU shadow alpha ramp, constant 14pt/7pt shadow
        let sMid = FullPlayHeroCoverMetrics.interpolate(progress: 0.5, dockRect: dockRect, fullRect: fullRect)
        XCTAssertEqual(sMid.centerX, (dockRect.midX + fullRect.midX) * 0.5, accuracy: 0.001)
        XCTAssertEqual(sMid.centerY, (dockRect.midY + fullRect.midY) * 0.5, accuracy: 0.001)
        XCTAssertEqual(sMid.size, (44.0 + 368.0) * 0.5, accuracy: 0.001)
        XCTAssertEqual(sMid.visualCornerRadius, 14.0, accuracy: 0.001)
        XCTAssertEqual(sMid.unscaledCornerRadius * sMid.scale, 14.0, accuracy: 0.001)
        XCTAssertEqual(sMid.shadowOpacityFactor, 0.5, accuracy: 0.0001)
        XCTAssertEqual(sMid.shadowOpacity, 0.17, accuracy: 0.0001)
        XCTAssertEqual(sMid.shadowRadius, 14.0, accuracy: 0.001)
        XCTAssertEqual(sMid.shadowY, 7.0, accuracy: 0.001)

        // p = 1.0: 100% pixel-identical to FullPlayArtworkView (r=18, scale=1, fixed shadow 0.34/14/7, alphaFactor=1.0)
        let s1 = FullPlayHeroCoverMetrics.interpolate(progress: 1.0, dockRect: dockRect, fullRect: fullRect)
        XCTAssertEqual(s1.centerX, fullRect.midX, accuracy: 0.001)
        XCTAssertEqual(s1.centerY, fullRect.midY, accuracy: 0.001)
        XCTAssertEqual(s1.size, 368.0, accuracy: 0.001)
        XCTAssertEqual(s1.scale, 1.0, accuracy: 0.0001)
        XCTAssertEqual(s1.visualCornerRadius, 18.0, accuracy: 0.001)
        XCTAssertEqual(s1.unscaledCornerRadius, 18.0, accuracy: 0.001)
        XCTAssertEqual(s1.shadowOpacityFactor, 1.0, accuracy: 0.0001)
        XCTAssertEqual(s1.shadowOpacity, 0.34, accuracy: 0.0001)
        XCTAssertEqual(s1.shadowRadius, 14.0, accuracy: 0.001)
        XCTAssertEqual(s1.shadowY, 7.0, accuracy: 0.001)

        // Across EVERY frame in 0.0...1.04: shadowRadius (14) & shadowY (7) stay invariant while shadowOpacityFactor ramps monotonically 0...1
        var prevAlphaFactor = -1.0
        for step in 0...104 {
            let p = CGFloat(step) / 100.0
            let st = FullPlayHeroCoverMetrics.interpolate(progress: p, dockRect: dockRect, fullRect: fullRect)
            XCTAssertEqual(st.shadowRadius, 14.0, accuracy: 0.0001)
            XCTAssertEqual(st.shadowY, 7.0, accuracy: 0.0001)
            XCTAssertGreaterThanOrEqual(st.shadowOpacityFactor, prevAlphaFactor - 0.0001)
            XCTAssertGreaterThanOrEqual(st.shadowOpacityFactor, 0.0)
            XCTAssertLessThanOrEqual(st.shadowOpacityFactor, 1.0)
            prevAlphaFactor = st.shadowOpacityFactor
        }

        // p = 1.04: slight gentle upward rubber-band overscale clamped cleanly (and 2.0 clamps to 1.04)
        let sRubber = FullPlayHeroCoverMetrics.interpolate(progress: 1.04, dockRect: dockRect, fullRect: fullRect)
        let sOver = FullPlayHeroCoverMetrics.interpolate(progress: 2.0, dockRect: dockRect, fullRect: fullRect)
        XCTAssertEqual(sRubber, sOver)
        XCTAssertGreaterThan(sRubber.scale, 1.0)
        XCTAssertLessThanOrEqual(sRubber.scale, 1.03)
        XCTAssertEqual(sRubber.visualCornerRadius, 18.0, accuracy: 0.001)
        XCTAssertEqual(sRubber.unscaledCornerRadius * sRubber.scale, 18.0, accuracy: 0.001)

        // NaN, negative, and zero-rect safety
        let sNan = FullPlayHeroCoverMetrics.interpolate(progress: .nan, dockRect: .zero, fullRect: .zero)
        XCTAssertTrue(sNan.centerX.isFinite)
        XCTAssertTrue(sNan.centerY.isFinite)
        XCTAssertTrue(sNan.scale.isFinite)
        XCTAssertTrue(sNan.unscaledCornerRadius.isFinite)
        XCTAssertGreaterThan(sNan.size, 0)

        // Sheet offsetY across 0.0, 0.5, 1.0, and 1.04 upward rubber-band
        XCTAssertEqual(FullPlayHeroCoverMetrics.sheetOffsetY(progress: 0.0, screenHeight: 932), 932, accuracy: 0.01)
        XCTAssertEqual(FullPlayHeroCoverMetrics.sheetOffsetY(progress: 0.5, screenHeight: 932), 466, accuracy: 0.01)
        XCTAssertEqual(FullPlayHeroCoverMetrics.sheetOffsetY(progress: 1.0, screenHeight: 932), 0, accuracy: 0.01)
        XCTAssertEqual(
            FullPlayHeroCoverMetrics.sheetOffsetY(progress: 1.04, screenHeight: 932),
            -(0.04 * 932 * 0.22),
            accuracy: 0.01
        )

        // Mathematical no-title-overlap invariant across SE, Pro, and Pro Max portrait viewports:
        // For EVERY p in [0...1], Song Title inside FullPlay stays strictly >= 16pt below heroMaxY(p)!
        let devices: [(name: String, screen: CGSize, insets: EdgeInsets)] = [
            ("iPhone SE", CGSize(width: 375, height: 667), EdgeInsets(top: 20, leading: 0, bottom: 0, trailing: 0)),
            ("iPhone 15 Pro", CGSize(width: 393, height: 852), EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0)),
            ("iPhone 15 Pro Max", CGSize(width: 430, height: 932), EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0)),
        ]
        for device in devices {
            let rootSize = CGSize(
                width: device.screen.width - device.insets.leading - device.insets.trailing,
                height: device.screen.height - device.insets.top - device.insets.bottom
            )
            let devDock = FullPlayLayoutMetrics.fallbackDockCoverRectInRootSpace(
                rootSize: rootSize,
                safeAreaInsets: device.insets
            )
            let devFull = FullPlayLayoutMetrics.coverRectInRootSpace(
                rootSize: rootSize,
                safeAreaInsets: device.insets,
                compact: false
            )
            XCTAssertEqual(devDock.width, 44, accuracy: 0.01)
            XCTAssertEqual(devDock.height, 44, accuracy: 0.01)
            XCTAssertEqual(devDock.minX, 26, accuracy: 0.01)
            XCTAssertGreaterThanOrEqual(devFull.width, 160)
            XCTAssertLessThanOrEqual(devFull.width, 368)

            let restingTitleTop = devFull.maxY + 16.0
            for step in 0...100 {
                let p = CGFloat(step) / 100.0
                let state = FullPlayHeroCoverMetrics.interpolate(progress: p, dockRect: devDock, fullRect: devFull)
                let heroMaxY = state.centerY + state.size * 0.5
                let titleTop = restingTitleTop + FullPlayHeroCoverMetrics.sheetOffsetY(
                    progress: p,
                    screenHeight: device.screen.height
                )
                XCTAssertGreaterThanOrEqual(
                    titleTop - heroMaxY,
                    16.0 - 0.001,
                    "Hero cover collided with title on \(device.name) at p=\(p): gap=\(titleTop - heroMaxY)"
                )
            }
        }
    }

    @MainActor
    func testSingleScalarPullProgressVelocityClampingFixedRadiusAndDismissThresholds() {
        let travel: CGFloat = 852

        // Anchor-zeroed deltaY == 0 starts at exact startProgress (zero Frame-0 jump!)
        XCTAssertEqual(FullPlayPagerMetrics.pullProgress(startProgress: 1.0, deltaY: 0, dragTravel: travel), 1.0, accuracy: 0.0001)

        // Mid-flight grab continuity: grabbing at progress == 0.63 with deltaY == 0 stays at 0.63
        XCTAssertEqual(FullPlayPagerMetrics.pullProgress(startProgress: 0.63, deltaY: 0, dragTravel: travel), 0.63, accuracy: 0.0001)
        XCTAssertEqual(FullPlayPagerMetrics.pullProgress(startProgress: 0.63, deltaY: 85.2, dragTravel: travel), 0.53, accuracy: 0.0001)

        // Downward full drag clamps cleanly at 0.0; upward drag rubber-bands strictly within (1.0...1.04]
        XCTAssertEqual(FullPlayPagerMetrics.pullProgress(startProgress: 1.0, deltaY: 1400, dragTravel: travel), 0.0, accuracy: 0.0001)
        let slightUp = FullPlayPagerMetrics.pullProgress(startProgress: 1.0, deltaY: -40, dragTravel: travel)
        XCTAssertGreaterThan(slightUp, 1.0)
        XCTAssertLessThan(slightUp, 1.04)
        let extremeUp = FullPlayPagerMetrics.pullProgress(startProgress: 1.0, deltaY: -900, dragTravel: travel)
        XCTAssertEqual(extremeUp, 1.04, accuracy: 0.0001)

        // Release velocity normalization clamps strictly within [-6.0, +6.0]
        XCTAssertEqual(FullPlayPagerMetrics.normalizedReleaseVelocity(velocityY: 852, dragTravel: travel), 1.0, accuracy: 0.0001)
        XCTAssertEqual(FullPlayPagerMetrics.normalizedReleaseVelocity(velocityY: -852, dragTravel: travel), -1.0, accuracy: 0.0001)
        XCTAssertEqual(FullPlayPagerMetrics.normalizedReleaseVelocity(velocityY: 20_000, dragTravel: travel), 6.0, accuracy: 0.0001)
        XCTAssertEqual(FullPlayPagerMetrics.normalizedReleaseVelocity(velocityY: -20_000, dragTravel: travel), -6.0, accuracy: 0.0001)
        XCTAssertEqual(FullPlayPagerMetrics.normalizedReleaseVelocity(velocityY: .nan, dragTravel: travel), 0.0, accuracy: 0.0001)

        // Dismiss release thresholds & decisive upward flick cancellation
        XCTAssertFalse(FullPlayPagerMetrics.shouldDismissOnRelease(progress: 0.95, deltaY: 20, velocityY: 80))
        XCTAssertTrue(FullPlayPagerMetrics.shouldDismissOnRelease(progress: 0.85, deltaY: 128, velocityY: 40))
        XCTAssertTrue(FullPlayPagerMetrics.shouldDismissOnRelease(progress: 0.72, deltaY: 240, velocityY: 0))
        XCTAssertTrue(FullPlayPagerMetrics.shouldDismissOnRelease(progress: 0.96, deltaY: 32, velocityY: 850))
        XCTAssertFalse(FullPlayPagerMetrics.shouldDismissOnRelease(progress: 0.65, deltaY: 300, velocityY: -450))

        // Symmetric 1.15 vertical pull-down axis lock & low 4pt threshold
        XCTAssertTrue(FullPlayPagerMetrics.verticalPullShouldBegin(velocityX: 40, velocityY: 60, translationY: 4))
        XCTAssertTrue(FullPlayPagerMetrics.verticalPullShouldBegin(velocityX: 80, velocityY: 120, translationY: 1))
        XCTAssertFalse(FullPlayPagerMetrics.verticalPullShouldBegin(velocityX: 100, velocityY: 100, translationY: 12))
        XCTAssertFalse(FullPlayPagerMetrics.verticalPullShouldBegin(velocityX: 10, velocityY: -200, translationY: -12))

        // Fixed hardware-friendly presentation corner radius (38pt Face ID / 28pt flat bezel; 0pt strictly settled open)
        XCTAssertEqual(
            FullPlayPagerMetrics.fixedPresentationCornerRadius(isSettledOpen: false, isPulling: false, progress: 0.5, bottomInset: 34),
            38,
            accuracy: 0.01
        )
        XCTAssertEqual(
            FullPlayPagerMetrics.fixedPresentationCornerRadius(isSettledOpen: false, isPulling: true, progress: 0.98, bottomInset: 0),
            28,
            accuracy: 0.01
        )
        XCTAssertEqual(
            FullPlayPagerMetrics.fixedPresentationCornerRadius(isSettledOpen: true, isPulling: false, progress: 1.0, bottomInset: 34),
            0,
            accuracy: 0.01
        )
        XCTAssertEqual(
            FullPlayPagerMetrics.fixedPresentationCornerRadius(isSettledOpen: true, isPulling: true, progress: 1.0, bottomInset: 34),
            38,
            accuracy: 0.01
        )

        // Single-scalar veil opacity, crisp ProMotion Open/Dismiss springs & PrismFullPlayVeilOverlay initialization
        XCTAssertEqual(FullPlayPagerMetrics.openSpringMass, 0.9, accuracy: 0.001)
        XCTAssertEqual(FullPlayPagerMetrics.openSpringStiffness, 380, accuracy: 0.01)
        XCTAssertEqual(FullPlayPagerMetrics.openSpringDamping, 32, accuracy: 0.01)
        XCTAssertEqual(FullPlayPagerMetrics.dismissSpringMass, 0.85, accuracy: 0.001)
        XCTAssertEqual(FullPlayPagerMetrics.dismissSpringStiffness, 420, accuracy: 0.01)
        XCTAssertEqual(FullPlayPagerMetrics.dismissSpringDamping, 33, accuracy: 0.01)
        _ = FullPlayPagerMetrics.openSpring(initialVelocity: 0)
        _ = FullPlayPagerMetrics.dismissSpring(initialVelocity: 1.2)

        XCTAssertEqual(FullPlayPagerMetrics.backgroundVeilOpacity(progress: 0.0), 0.0, accuracy: 0.0001)
        XCTAssertEqual(FullPlayPagerMetrics.backgroundVeilOpacity(progress: 0.5), 0.11, accuracy: 0.0001)
        XCTAssertEqual(FullPlayPagerMetrics.backgroundVeilOpacity(progress: 1.0), 0.22, accuracy: 0.0001)
        XCTAssertEqual(FullPlayPagerMetrics.backgroundVeilOpacity(progress: 1.04), 0.22, accuracy: 0.0001)
        XCTAssertEqual(FullPlayPagerMetrics.backgroundVeilOpacity(progress: .nan), 0.0, accuracy: 0.0001)

        let model = FullPlayPresentationModel()
        let veil = PrismFullPlayVeilOverlay(model: model)
        XCTAssertTrue(veil.model === model)
        let hero = FullPlayHeroCoverOverlay(
            model: model,
            fallbackDockRect: CGRect(x: 26, y: 724, width: 44, height: 44),
            fallbackFullRect: CGRect(x: 31, y: 86, width: 368, height: 368)
        )
        XCTAssertTrue(hero.model === model)
    }

    @MainActor
    func testLiveProgressMidFlightGrabContinuityAndTransitionEpochInvalidation() {
        let model = FullPlayPresentationModel()
        XCTAssertEqual(model.liveProgress, 0.0, accuracy: 0.0001)
        XCTAssertEqual(model.transitionEpoch, 0)

        // Open spring sets model.progress = 1.0 while live rendered progress is mid-flight at 0.58
        let openEpoch = model.bumpTransitionEpoch()
        XCTAssertEqual(openEpoch, 1)
        model.isVisible = true
        model.isOpen = true
        model.isHeroCoverActive = true
        model.progress = 1.0
        model.liveProgress = 0.58

        // Grabbing mid-open bumps shared epoch (invalidating stale open completion) & locks onto liveProgress
        let pullEpoch = model.bumpTransitionEpoch()
        XCTAssertNotEqual(openEpoch, pullEpoch)
        XCTAssertEqual(model.transitionEpoch, pullEpoch)

        let dragStart = model.liveProgress
        let frame0 = FullPlayPagerMetrics.pullProgress(startProgress: dragStart, deltaY: 0, dragTravel: 852)
        XCTAssertEqual(frame0, 0.58, accuracy: 0.0001)
        model.handleDragProgress(frame0)
        XCTAssertEqual(model.progress, 0.58, accuracy: 0.0001)
        XCTAssertEqual(model.liveProgress, 0.58, accuracy: 0.0001)

        // Continuing downward by 85.2pt moves 1:1 from 0.58 -> 0.48 with zero snap
        let frame1 = FullPlayPagerMetrics.pullProgress(startProgress: dragStart, deltaY: 85.2, dragTravel: 852)
        model.handleDragProgress(frame1)
        XCTAssertEqual(model.progress, 0.48, accuracy: 0.0001)
        XCTAssertEqual(model.liveProgress, 0.48, accuracy: 0.0001)

        // Snap-back bumps epoch again; stale openEpoch and pullEpoch both fail guard
        let snapBackEpoch = model.bumpTransitionEpoch()
        XCTAssertEqual(snapBackEpoch, 3)
        XCTAssertFalse(model.transitionEpoch == openEpoch)
        XCTAssertFalse(model.transitionEpoch == pullEpoch)

        // markSettledOpen & markDismissed keep progress and liveProgress strictly synchronized
        model.markSettledOpen()
        XCTAssertEqual(model.progress, 1.0, accuracy: 0.0001)
        XCTAssertEqual(model.liveProgress, 1.0, accuracy: 0.0001)
        XCTAssertTrue(model.isSettledOpen)

        let dismissEpoch = model.bumpTransitionEpoch()
        XCTAssertEqual(dismissEpoch, 4)
        model.markDismissed()
        XCTAssertEqual(model.progress, 0.0, accuracy: 0.0001)
        XCTAssertEqual(model.liveProgress, 0.0, accuracy: 0.0001)
        XCTAssertFalse(model.isSettledOpen)
    }

    // MARK: - Round 14: Interactive Pull-Down Cover Shrink, Stationary Background Veil, Bouncy Controls & Home Feather

    func testInteractiveCoverScaleAndOffsetShrinkMonotonicallyDuringPullDown() {
        let screenHeight: CGFloat = 852

        // At rest (pullOffsetY == 0), scale equals baseCoverScale and drift is 0
        XCTAssertEqual(
            FullPlayPagerMetrics.interactiveCoverScale(baseCoverScale: 1.0, pullOffsetY: 0, screenHeight: screenHeight),
            1.0,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            FullPlayPagerMetrics.interactiveCoverOffsetY(pullOffsetY: 0, screenHeight: screenHeight),
            0,
            accuracy: 0.001
        )

        // Opening start scale expands from 0.56 -> 1.0; dismiss target shrinks cleanly to 0.42
        XCTAssertEqual(FullPlayPagerMetrics.openStartCoverScale, 0.56, accuracy: 0.001)
        XCTAssertEqual(FullPlayPagerMetrics.dismissTargetCoverScale, 0.42, accuracy: 0.001)
        XCTAssertEqual(
            FullPlayPagerMetrics.interactiveCoverScale(baseCoverScale: 0.56, pullOffsetY: 0, screenHeight: screenHeight),
            0.56,
            accuracy: 0.0001
        )

        // Interactive pull-down shrinks smoothly and monotonically from 1.0 -> 0.54 with 0 -> +28pt Dock drift
        var previousScale: CGFloat = 1.0
        var previousOffset: CGFloat = 0.0
        for step in stride(from: CGFloat(0), through: screenHeight, by: 20) {
            let scale = FullPlayPagerMetrics.interactiveCoverScale(
                baseCoverScale: 1.0,
                pullOffsetY: step,
                screenHeight: screenHeight
            )
            let offsetY = FullPlayPagerMetrics.interactiveCoverOffsetY(
                pullOffsetY: step,
                screenHeight: screenHeight
            )
            XCTAssertGreaterThanOrEqual(scale, 0.40)
            XCTAssertLessThanOrEqual(scale, 1.0)
            XCTAssertLessThanOrEqual(scale, previousScale + 0.0001)
            XCTAssertGreaterThanOrEqual(offsetY, 0)
            XCTAssertLessThanOrEqual(offsetY, 28.001)
            XCTAssertGreaterThanOrEqual(offsetY, previousOffset - 0.0001)
            previousScale = scale
            previousOffset = offsetY
        }

        // Deep pull (>= 55% screen height) reaches interactive floor ~0.54 and max +28pt Dock drift
        let deepScale = FullPlayPagerMetrics.interactiveCoverScale(
            baseCoverScale: 1.0,
            pullOffsetY: 600,
            screenHeight: screenHeight
        )
        XCTAssertEqual(deepScale, 0.54, accuracy: 0.001)
        XCTAssertEqual(
            FullPlayPagerMetrics.interactiveCoverOffsetY(pullOffsetY: 600, screenHeight: screenHeight),
            28,
            accuracy: 0.01
        )

        // Dismiss release fold continuity: folding visual scale & offset with pullOffsetY = 0 produces zero snap
        let midPullScale = FullPlayPagerMetrics.interactiveCoverScale(
            baseCoverScale: 1.0,
            pullOffsetY: 160,
            screenHeight: screenHeight
        )
        let midPullOffset = FullPlayPagerMetrics.interactiveCoverOffsetY(
            pullOffsetY: 160,
            screenHeight: screenHeight
        )
        XCTAssertLessThan(midPullScale, 0.80)
        XCTAssertGreaterThan(midPullScale, 0.65)
        XCTAssertGreaterThan(midPullOffset, 10)
        XCTAssertEqual(
            FullPlayPagerMetrics.interactiveCoverScale(baseCoverScale: midPullScale, pullOffsetY: 0, screenHeight: screenHeight),
            midPullScale,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            FullPlayPagerMetrics.interactiveCoverOffsetY(baseCoverOffsetY: midPullOffset, pullOffsetY: 0, screenHeight: screenHeight),
            midPullOffset,
            accuracy: 0.0001
        )

        // Hard clamp [0.40...1.0] & non-finite safety
        XCTAssertEqual(
            FullPlayPagerMetrics.interactiveCoverScale(baseCoverScale: 0.10, pullOffsetY: 500, screenHeight: screenHeight),
            0.40,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            FullPlayPagerMetrics.interactiveCoverScale(baseCoverScale: 2.5, pullOffsetY: 0, screenHeight: screenHeight),
            1.0,
            accuracy: 0.0001
        )
        let nanScale = FullPlayPagerMetrics.interactiveCoverScale(baseCoverScale: .nan, pullOffsetY: .nan, screenHeight: 0)
        XCTAssertTrue(nanScale.isFinite)
        XCTAssertGreaterThanOrEqual(nanScale, 0.40)
        XCTAssertLessThanOrEqual(nanScale, 1.0)
        let nanOffset = FullPlayPagerMetrics.interactiveCoverOffsetY(baseCoverOffsetY: .nan, pullOffsetY: .infinity, screenHeight: 0)
        XCTAssertTrue(nanOffset.isFinite)
        XCTAssertGreaterThanOrEqual(nanOffset, 0)
        XCTAssertLessThanOrEqual(nanOffset, 28)
    }

    @MainActor
    func testStationaryBackgroundVeilContainerCornerRadiusBouncyStyleAndHomeFeatherTokens() {
        let screenHeight: CGFloat = 852

        // Lightweight stationary dark veil: 0.0 at rest -> 0.22 when open -> monotonically 0.0 on deep pull
        XCTAssertEqual(
            FullPlayPagerMetrics.backgroundVeilOpacity(recedeProgress: 0.0, pullOffsetY: 0, screenHeight: screenHeight),
            0.0,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            FullPlayPagerMetrics.backgroundVeilOpacity(recedeProgress: 1.0, pullOffsetY: 0, screenHeight: screenHeight),
            0.22,
            accuracy: 0.0001
        )
        let midVeil = FullPlayPagerMetrics.backgroundVeilOpacity(
            recedeProgress: 1.0,
            pullOffsetY: 200,
            screenHeight: screenHeight
        )
        XCTAssertGreaterThan(midVeil, 0.0)
        XCTAssertLessThan(midVeil, 0.22)
        XCTAssertEqual(
            FullPlayPagerMetrics.backgroundVeilOpacity(recedeProgress: 1.0, pullOffsetY: 600, screenHeight: screenHeight),
            0.0,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            FullPlayPagerMetrics.backgroundVeilOpacity(recedeProgress: .nan, pullOffsetY: 0, screenHeight: screenHeight),
            0.0,
            accuracy: 0.0001
        )

        // PrismBackgroundRecedeModifier initializes cleanly against FullPlayPresentationModel
        let model = FullPlayPresentationModel()
        let modifier = PrismBackgroundRecedeModifier(model: model)
        XCTAssertTrue(modifier.model === model)

        // FullPlayContainerTransformModifier GPU fast-path corner radius: strictly 0 when totalY <= 0.5
        XCTAssertEqual(FullPlayPagerMetrics.containerCornerRadius(baseRadius: 0, totalOffsetY: 0), 0, accuracy: 0.001)
        XCTAssertEqual(FullPlayPagerMetrics.containerCornerRadius(baseRadius: 36, totalOffsetY: 0.4), 0, accuracy: 0.001)
        XCTAssertEqual(FullPlayPagerMetrics.containerCornerRadius(baseRadius: 0, totalOffsetY: 100), 26, accuracy: 0.01)
        XCTAssertEqual(FullPlayPagerMetrics.containerCornerRadius(baseRadius: 0, totalOffsetY: 200), 36, accuracy: 0.01)
        XCTAssertEqual(FullPlayPagerMetrics.containerCornerRadius(baseRadius: 0, totalOffsetY: .nan), 0, accuracy: 0.001)

        // Bouncy press button style defaults match crisp iOS spring rebound spec
        let bouncyStyle = PrismBouncyPressButtonStyle()
        XCTAssertEqual(bouncyStyle.pressedScale, 0.86, accuracy: 0.001)
        XCTAssertEqual(bouncyStyle.response, 0.26, accuracy: 0.001)
        XCTAssertEqual(bouncyStyle.dampingFraction, 0.52, accuracy: 0.001)
        XCTAssertTrue(bouncyStyle.hapticEnabled)

        // Home floating header + 24pt smooth feather fade geometry keeps resting Trends card 100% unobstructed
        XCTAssertEqual(PrismHomeStyle.headerSolidHeight, 54, accuracy: 0.01)
        XCTAssertEqual(PrismHomeStyle.headerFeatherHeight, 24, accuracy: 0.01)
        XCTAssertEqual(PrismHomeStyle.feedTopClearance, 78, accuracy: 0.01)
    }
}
