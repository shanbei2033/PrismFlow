import SwiftUI
import XCTest
@testable import PrismFlow

final class LiquidGlassAndHomeTests: XCTestCase {
    private var originalLanguage: PrismAppLanguage = .system

    override func setUp() {
        super.setUp()
        originalLanguage = PrismL10n.language
    }

    override func tearDown() {
        PrismL10n.setLanguage(originalLanguage, persist: false)
        super.tearDown()
    }

    // MARK: - Apple Music Refractive Tab Bar Slider Physics

    func testSliderVelocityStretchClampsStrictlyWithinZeroToPointZeroEight() {
        // Stationary / slow drag stays at 0 stretch
        let slow = PrismGlassSliderPhysics.velocityStretch(
            deltaX: 0.5,
            deltaTime: 1.0 / 60.0, // 30 pt/s (< 120 pt/s threshold)
            previousStretch: 0
        )
        XCTAssertEqual(slow, 0, accuracy: 0.0001)

        // Rapid 120Hz flick ramps smoothly and NEVER exceeds maxDragStretch (0.08)
        var stretch: CGFloat = 0
        for _ in 0..<20 {
            stretch = PrismGlassSliderPhysics.velocityStretch(
                deltaX: 35,
                deltaTime: 1.0 / 120.0, // 4200 pt/s
                previousStretch: stretch
            )
            XCTAssertGreaterThanOrEqual(stretch, 0)
            XCTAssertLessThanOrEqual(stretch, PrismGlassSliderPhysics.maxDragStretch + 0.0001)
        }
        XCTAssertEqual(stretch, PrismGlassSliderPhysics.maxDragStretch, accuracy: 0.001)

        // Degenerate / non-finite / stalled time deltas decay gracefully without NaN or overflow
        let decayed = PrismGlassSliderPhysics.velocityStretch(
            deltaX: 50,
            deltaTime: 0,
            previousStretch: 0.08
        )
        XCTAssertGreaterThanOrEqual(decayed, 0)
        XCTAssertLessThan(decayed, 0.08)

        let nanGuard = PrismGlassSliderPhysics.velocityStretch(
            deltaX: .nan,
            deltaTime: 0.016,
            previousStretch: .infinity
        )
        XCTAssertTrue(nanGuard.isFinite)
        XCTAssertGreaterThanOrEqual(nanGuard, 0)
        XCTAssertLessThanOrEqual(nanGuard, PrismGlassSliderPhysics.maxDragStretch)
    }

    func testSliderDropletScaleHonorsDraggingGlidingRestingAndReduceMotion() {
        // Dragging inflates to (1.15 + clampedStretch, 1.12)
        let dragScale = PrismGlassSliderPhysics.dropletScale(
            isDragging: true,
            isGliding: false,
            dragStretch: 0.05,
            reduceMotion: false
        )
        XCTAssertEqual(dragScale.x, 1.20, accuracy: 0.0001)
        XCTAssertEqual(dragScale.y, 1.12, accuracy: 0.0001)

        // Excessive stretch input is strictly clamped to 0.08
        let maxDragScale = PrismGlassSliderPhysics.dropletScale(
            isDragging: true,
            isGliding: true,
            dragStretch: 0.99,
            reduceMotion: false
        )
        XCTAssertEqual(maxDragScale.x, 1.23, accuracy: 0.0001)
        XCTAssertEqual(maxDragScale.y, 1.12, accuracy: 0.0001)

        // Tap-to-switch glide inflates to (1.09, 1.07)
        let glideScale = PrismGlassSliderPhysics.dropletScale(
            isDragging: false,
            isGliding: true,
            dragStretch: 0.04,
            reduceMotion: false
        )
        XCTAssertEqual(glideScale.x, 1.09, accuracy: 0.0001)
        XCTAssertEqual(glideScale.y, 1.07, accuracy: 0.0001)

        // Resting stays at identity (1.0, 1.0)
        let restScale = PrismGlassSliderPhysics.dropletScale(
            isDragging: false,
            isGliding: false,
            dragStretch: 0,
            reduceMotion: false
        )
        XCTAssertEqual(restScale, .init(x: 1.0, y: 1.0))

        // Reduce Motion disables all inflation cleanly
        let reducedScale = PrismGlassSliderPhysics.dropletScale(
            isDragging: true,
            isGliding: true,
            dragStretch: 0.08,
            reduceMotion: true
        )
        XCTAssertEqual(reducedScale, .init(x: 1.0, y: 1.0))
    }

    func testSliderElevatedLensAndSlotIndexResolution() {
        XCTAssertTrue(
            PrismGlassSliderPhysics.shouldElevateRefractiveLens(
                isDragging: true,
                isGliding: false,
                glassEnabled: true,
                reduceTransparency: false
            )
        )
        XCTAssertTrue(
            PrismGlassSliderPhysics.shouldElevateRefractiveLens(
                isDragging: false,
                isGliding: true,
                glassEnabled: true,
                reduceTransparency: false
            )
        )
        XCTAssertFalse(
            PrismGlassSliderPhysics.shouldElevateRefractiveLens(
                isDragging: false,
                isGliding: false,
                glassEnabled: true,
                reduceTransparency: false
            )
        )
        XCTAssertFalse(
            PrismGlassSliderPhysics.shouldElevateRefractiveLens(
                isDragging: true,
                isGliding: true,
                glassEnabled: false,
                reduceTransparency: false
            )
        )
        XCTAssertFalse(
            PrismGlassSliderPhysics.shouldElevateRefractiveLens(
                isDragging: true,
                isGliding: true,
                glassEnabled: true,
                reduceTransparency: true
            )
        )

        // 5-tab bar slot mapping across bounds and clamping
        XCTAssertEqual(PrismGlassSliderPhysics.slotIndex(forX: -20, horizontalInset: 5, slotWidth: 70, count: 5), 0)
        XCTAssertEqual(PrismGlassSliderPhysics.slotIndex(forX: 40, horizontalInset: 5, slotWidth: 70, count: 5), 0)
        XCTAssertEqual(PrismGlassSliderPhysics.slotIndex(forX: 110, horizontalInset: 5, slotWidth: 70, count: 5), 1)
        XCTAssertEqual(PrismGlassSliderPhysics.slotIndex(forX: 180, horizontalInset: 5, slotWidth: 70, count: 5), 2)
        XCTAssertEqual(PrismGlassSliderPhysics.slotIndex(forX: 340, horizontalInset: 5, slotWidth: 70, count: 5), 4)
        XCTAssertEqual(PrismGlassSliderPhysics.slotIndex(forX: 999, horizontalInset: 5, slotWidth: 70, count: 5), 4)
        XCTAssertEqual(PrismGlassSliderPhysics.slotIndex(forX: .nan, horizontalInset: 5, slotWidth: 70, count: 5), 0)
    }

    // MARK: - PrismGlassIconButton Frame-0 Stability & Media Overlay Rim

    func testGlassCircleSurfaceModePreventsBlackCircleSwapAndProtectsScrollingCards() {
        // FullPlay mediaOverlay buttons mount native/fallback glass stably from Frame 0 (activateNativeGlass == true)
        XCTAssertEqual(
            PrismGlassCircleSurfaceMode.resolve(
                useGlass: true,
                activateNativeGlass: true,
                kind: .mediaOverlay,
                glassEnabled: true,
                reduceTransparency: false
            ),
            .nativeOrFallbackGlass
        )

        // Scrolling content-card buttons (e.g., Trends Play orb) use clean optical clear disc (zero scrolling backdrop!)
        XCTAssertEqual(
            PrismGlassCircleSurfaceMode.resolve(
                useGlass: true,
                activateNativeGlass: false,
                kind: .mediaOverlay,
                glassEnabled: true,
                reduceTransparency: false
            ),
            .opticalClearDisc
        )

        // Reduce Transparency or Glass Off falls back to accessible solid dark disc via .nativeOrFallbackGlass
        XCTAssertEqual(
            PrismGlassCircleSurfaceMode.resolve(
                useGlass: true,
                activateNativeGlass: false,
                kind: .mediaOverlay,
                glassEnabled: true,
                reduceTransparency: true
            ),
            .nativeOrFallbackGlass
        )
        XCTAssertEqual(
            PrismGlassCircleSurfaceMode.resolve(
                useGlass: true,
                activateNativeGlass: false,
                kind: .mediaOverlay,
                glassEnabled: false,
                reduceTransparency: false
            ),
            .nativeOrFallbackGlass
        )

        // Non-glass icon buttons stay clean with .none
        XCTAssertEqual(
            PrismGlassCircleSurfaceMode.resolve(
                useGlass: false,
                activateNativeGlass: true,
                kind: .control,
                glassEnabled: true,
                reduceTransparency: false
            ),
            .none
        )
    }

    func testLiquidGlassRendererStatusAndMediaOverlayRimSpecs() {
        XCTAssertEqual(PrismGlassRendererStatus.resolve(enabled: false, reduceTransparency: false), .off)
        XCTAssertEqual(PrismGlassRendererStatus.resolve(enabled: true, reduceTransparency: true), .reducedTransparency)
        let activeStatus = PrismGlassRendererStatus.resolve(enabled: true, reduceTransparency: false)
        XCTAssertEqual(
            activeStatus,
            PrismGlassRendererStatus.isNativeLiquidGlassAvailable ? .nativeLiquidGlass : .translucentFallback
        )

        // Media overlay Fresnel rim increases contrast decisively in Increase Contrast mode
        let standardRim = PrismLiquidGlassStyle.mediaOverlayRim(highContrast: false)
        let highContrastRim = PrismLiquidGlassStyle.mediaOverlayRim(highContrast: true)
        XCTAssertGreaterThan(standardRim.topOpacity, standardRim.bottomOpacity)
        XCTAssertGreaterThan(highContrastRim.topOpacity, standardRim.topOpacity)
        XCTAssertGreaterThan(highContrastRim.lineWidth, standardRim.lineWidth)

        // Interactive glass respects Reduce Motion
        XCTAssertTrue(PrismLiquidGlassStyle.usesInteractiveGlass(interactive: true, reduceMotion: false))
        XCTAssertFalse(PrismLiquidGlassStyle.usesInteractiveGlass(interactive: true, reduceMotion: true))
        XCTAssertFalse(PrismLiquidGlassStyle.usesInteractiveGlass(interactive: false, reduceMotion: false))

        // Plan A Glass-OFF `.mediaOverlay` surface style: airy white translucent disc (NO black fill!)
        // while Reduce Transparency stays cleanly accessible with an opaque high-contrast surface.
        XCTAssertEqual(
            PrismLiquidGlassStyle.mediaOverlaySurfaceStyle(glassEnabled: false, reduceTransparency: false),
            .planATranslucentDisc
        )
        XCTAssertEqual(
            PrismLiquidGlassStyle.mediaOverlaySurfaceStyle(glassEnabled: false, reduceTransparency: true),
            .reducedTransparencyOpaque
        )
        XCTAssertEqual(
            PrismLiquidGlassStyle.mediaOverlaySurfaceStyle(glassEnabled: true, reduceTransparency: true),
            .reducedTransparencyOpaque
        )
        XCTAssertEqual(
            PrismLiquidGlassStyle.mediaOverlaySurfaceStyle(
                glassEnabled: true,
                reduceTransparency: false,
                nativeLiquidGlassAvailable: true
            ),
            .nativeLiquidGlass
        )
        XCTAssertEqual(
            PrismLiquidGlassStyle.mediaOverlaySurfaceStyle(
                glassEnabled: true,
                reduceTransparency: false,
                nativeLiquidGlassAvailable: false
            ),
            .opticalFallback
        )

        let plainStandard = PrismLiquidGlassStyle.mediaOverlayPlainDiscSpec(highContrast: false)
        XCTAssertEqual(plainStandard.fillWhiteOpacity, 0.14, accuracy: 0.0001)
        XCTAssertEqual(plainStandard.rim.topOpacity, 0.44, accuracy: 0.0001)
        XCTAssertEqual(plainStandard.rim.bottomOpacity, 0.16, accuracy: 0.0001)
        XCTAssertEqual(plainStandard.rim.lineWidth, 0.75, accuracy: 0.001)

        let plainHC = PrismLiquidGlassStyle.mediaOverlayPlainDiscSpec(highContrast: true)
        XCTAssertEqual(plainHC.fillWhiteOpacity, 0.24, accuracy: 0.0001)
        XCTAssertEqual(plainHC.rim.topOpacity, 0.85, accuracy: 0.0001)
        XCTAssertEqual(plainHC.rim.bottomOpacity, 0.35, accuracy: 0.0001)
        XCTAssertEqual(plainHC.rim.lineWidth, 1.15, accuracy: 0.001)
    }

    // MARK: - Home Header, Trends Hero Card & For You Option B Style Tokens

    @MainActor
    func testHomeViewInitializerBackwardCompatibilityAndStyleTokens() {
        // Backward-compatible HomeView init works BOTH with default onOpenSettings and explicit onOpenSettings
        let homeWithoutSettings = HomeView(
            onOpenSearch: {},
            onOpenRadio: {},
            onOpenLibrary: {},
            onOpenSection: { _ in }
        )
        let homeWithSettings = HomeView(
            onOpenSearch: {},
            onOpenSettings: {},
            onOpenRadio: {},
            onOpenLibrary: {},
            onOpenSection: { _ in }
        )
        _ = homeWithoutSettings
        _ = homeWithSettings

        // Backward-compatible PrismGlassIconButton init defaults activateNativeGlass == true for Frame-0 glass
        let defaultGlassButton = PrismGlassIconButton(
            systemName: "chevron.down",
            accessibilityLabel: "Back",
            tint: .white,
            useGlass: true,
            glassKind: .mediaOverlay,
            action: {}
        )
        XCTAssertTrue(defaultGlassButton.activateNativeGlass)
        let scrollingCardButton = PrismGlassIconButton(
            systemName: "play.fill",
            accessibilityLabel: "Play",
            tint: .white,
            useGlass: true,
            activateNativeGlass: false,
            glassKind: .mediaOverlay,
            action: {}
        )
        XCTAssertFalse(scrollingCardButton.activateNativeGlass)

        // Approved Plan A Trends hero card height (204pt) and 22pt corner radius
        XCTAssertEqual(PrismHomeStyle.trendsHeroHeight, 204, accuracy: 0.01)
        XCTAssertEqual(PrismHomeStyle.trendsHeroCornerRadius, 22, accuracy: 0.01)
        XCTAssertEqual(PrismHomeStyle.trendsShowcaseTopPadding, 18, accuracy: 0.01)

        // Plan A symmetrical 3-cover gallery geometry: upright 104x104 hero + mirrored 84x84 wings at +/-8 deg, +/-66pt
        let center = PrismHomeStyle.trendsCenterCover
        let left = PrismHomeStyle.trendsLeftWingCover
        let right = PrismHomeStyle.trendsRightWingCover
        XCTAssertEqual(center.size, 104, accuracy: 0.01)
        XCTAssertEqual(center.cornerRadius, 14, accuracy: 0.01)
        XCTAssertEqual(center.rotationDegrees, 0, accuracy: 0.001)
        XCTAssertEqual(center.offsetX, 0, accuracy: 0.01)
        XCTAssertEqual(center.offsetY, 0, accuracy: 0.01)
        XCTAssertEqual(center.opacity, 1.0, accuracy: 0.001)

        XCTAssertEqual(left.size, 84, accuracy: 0.01)
        XCTAssertEqual(right.size, 84, accuracy: 0.01)
        XCTAssertEqual(left.cornerRadius, 12, accuracy: 0.01)
        XCTAssertEqual(right.cornerRadius, 12, accuracy: 0.01)
        XCTAssertEqual(left.rotationDegrees, -8, accuracy: 0.001)
        XCTAssertEqual(right.rotationDegrees, 8, accuracy: 0.001)
        XCTAssertEqual(left.offsetX, -right.offsetX, accuracy: 0.01)
        XCTAssertEqual(right.offsetX, 66, accuracy: 0.01)
        XCTAssertEqual(left.offsetY, 5, accuracy: 0.01)
        XCTAssertEqual(right.offsetY, 5, accuracy: 0.01)
        XCTAssertEqual(left.opacity, 0.95, accuracy: 0.001)
        XCTAssertEqual(right.opacity, 0.95, accuracy: 0.001)

        // Zero clipping at top & zero overlap with bottom-right 46pt Play orb (bottom padding 12 -> top at y = 146)
        let playSpec = PrismHomeStyle.trendsPlayButton
        XCTAssertEqual(playSpec.size, 46, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(playSpec.size, PrismMetrics.minTapTarget)
        XCTAssertEqual(playSpec.iconOffsetX, 1, accuracy: 0.01)
        XCTAssertEqual(playSpec.fillWhiteOpacity, 0.92, accuracy: 0.001)
        XCTAssertEqual(playSpec.borderWhiteOpacity, 0.96, accuracy: 0.001)
        XCTAssertEqual(playSpec.shadowBlackOpacity, 0.20, accuracy: 0.001)
        XCTAssertEqual(playSpec.shadowRadius, 8, accuracy: 0.01)
        XCTAssertEqual(playSpec.shadowY, 3, accuracy: 0.01)
        XCTAssertEqual(playSpec.iconHex, 0x181922)

        let showcaseBottomY = PrismHomeStyle.trendsShowcaseTopPadding + center.size
        let playOrbTopY = PrismHomeStyle.trendsHeroHeight - 12 - playSpec.size
        XCTAssertGreaterThan(PrismHomeStyle.trendsShowcaseTopPadding, 0)
        XCTAssertLessThan(showcaseBottomY + 18, playOrbTopY)

        // Option B refresh icon color: pure white in Dark Mode, crisp onBackground ink in Light Mode
        XCTAssertEqual(PrismHomeStyle.refreshIconColor(for: .dark), Color.white)
        XCTAssertEqual(PrismHomeStyle.refreshIconColor(for: .light), PrismPaletteColors.light.onBackground)

        // Localized Home page & Trends hero titles across Simplified, Traditional, and English
        PrismL10n.setLanguage(.zhHans, persist: false)
        XCTAssertEqual(PrismHomeStyle.pageTitle, "首页")
        XCTAssertEqual(PrismHomeStyle.trendsHeroTitle, "Top 100 趋势")

        PrismL10n.setLanguage(.zhHant, persist: false)
        XCTAssertEqual(PrismHomeStyle.pageTitle, "首頁")
        XCTAssertEqual(PrismHomeStyle.trendsHeroTitle, "Top 100 趨勢")

        PrismL10n.setLanguage(.en, persist: false)
        XCTAssertEqual(PrismHomeStyle.pageTitle, "Home")
        XCTAssertEqual(PrismHomeStyle.trendsHeroTitle, "Top 100 Trending")
    }

    // MARK: - Floating Chrome Home-Indicator Clearance & Dock Presentation Isolation

    @MainActor
    func testFloatingChromeBottomMarginClearsHomeIndicatorAndDockInitCompatibility() {
        // Face ID floating Tab Bar sits 23pt from physical bottom edge (10pt above 13pt Home Indicator,
        // 11pt below 34pt safe area) while scrollable content retains >= 160pt Dock clearance.
        XCTAssertEqual(PrismMetrics.chromeBottomMarginFaceID, 23, accuracy: 0.01)
        XCTAssertEqual(PrismMetrics.chromeBottomMarginFaceID - 13, 10, accuracy: 0.01)
        XCTAssertLessThan(PrismMetrics.chromeBottomMarginFaceID, 34)
        XCTAssertGreaterThanOrEqual(PrismMetrics.bottomChromeClearance, 160)

        // Backward-compatible LiquidGlassDock initializer works both with and without presentationModel
        let legacyDock = LiquidGlassDock(
            track: nil,
            isPlaying: false,
            canSkipNext: false,
            hideArtwork: false,
            onOpenFullPlay: {},
            onTogglePlay: {},
            onNext: {}
        )
        XCTAssertNil(legacyDock.presentationModel)
        XCTAssertFalse(legacyDock.hideArtwork)

        let model = FullPlayPresentationModel()
        let heroAwareDock = LiquidGlassDock(
            track: nil,
            isPlaying: false,
            canSkipNext: false,
            hideArtwork: false,
            presentationModel: model,
            onOpenFullPlay: {},
            onTogglePlay: {},
            onNext: {}
        )
        XCTAssertTrue(heroAwareDock.presentationModel === model)
    }
}
