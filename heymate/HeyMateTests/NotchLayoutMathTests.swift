//
//  NotchLayoutMathTests.swift
//  HeyMateTests
//
//  Layout math for the notch companion pill: notch detection, centering,
//  menu-bar strip placement, and width animation bounds.
//

import CoreGraphics
import SwiftUI
import Testing
@testable import HeyMate

@MainActor
struct NotchLayoutMathTests {
    @Test func hoverOpensOnlyForAPointerThatStopsOnTheNotch() {
        #expect(NotchLayoutMath.hoverPreparationDuration >= 0.4)
        #expect(NotchLayoutMath.pointerIsResting(from: CGPoint(x: 700, y: 980), to: CGPoint(x: 703, y: 978)))
        // Crossing the notch toward the menu bar or a tab moves far between samples.
        #expect(!NotchLayoutMath.pointerIsResting(from: CGPoint(x: 700, y: 980), to: CGPoint(x: 760, y: 985)))
    }


    /// Live 14″-class MacBook Pro (Mac17,2 / M5) at default scaling:
    /// 1512×982 pt, 32 pt camera-housing inset. Auxiliary strips end at
    /// x=665 and resume at x=850, so the cutout is 185×32 at (665, 950).
    private static let macBookScreen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    private static let notchInset: CGFloat = 32
    private static let auxLeftMaxX: CGFloat = 665
    private static let auxRightMinX: CGFloat = 850  // 1512 − 662
    private static let hardwareWidth: CGFloat = 185  // 850 − 665

    @Test func insetBelowThresholdMeansNoNotch() {
        #expect(!NotchLayoutMath.screenHasNotch(topSafeAreaInset: 0))
        #expect(!NotchLayoutMath.screenHasNotch(topSafeAreaInset: 6))
        #expect(NotchLayoutMath.screenHasNotch(topSafeAreaInset: 24))
    }

    @Test func hardwareWidthDerivedFromAuxiliaryEdges() {
        let width = NotchLayoutMath.hardwareNotchWidth(
            leftMaxX: Self.auxLeftMaxX,
            rightMinX: Self.auxRightMinX
        )
        #expect(width == Self.hardwareWidth)
    }

    @Test func idleTabMatchesTheHardwareCutout() {
        let hardware = NotchLayoutMath.hardwareNotchWidth(
            leftMaxX: Self.auxLeftMaxX,
            rightMinX: Self.auxRightMinX
        )
        let idleWidth = NotchLayoutMath.idlePillWidth(
            leftMaxX: Self.auxLeftMaxX,
            rightMinX: Self.auxRightMinX
        )
        #expect(idleWidth == hardware)
        #expect(idleWidth == Self.hardwareWidth)
    }

    @Test func insetAuxiliaryStripsStillYieldTheHardwareGap() throws {
        // Left strip starts 12pt in from the screen edge, so width-subtraction
        // (1512 − 653 − 662) would be 197. The gap between the rects is still 185.
        let width = NotchLayoutMath.hardwareNotchWidth(
            leftMaxX: 12 + 653,
            rightMinX: 1512 - 662
        )
        #expect(width == Self.hardwareWidth)
        let frame = try #require(NotchLayoutMath.pillFrame(
            screenFrame: Self.macBookScreen,
            topSafeAreaInset: Self.notchInset,
            auxiliaryTopLeftMaxX: 665,
            auxiliaryTopRightMinX: 850
        ))
        #expect(frame == CGRect(x: 665, y: 950, width: 185, height: 32))
    }

    @Test func pillMatchesLiveHardwareNotchExactly() throws {
        let frame = try #require(NotchLayoutMath.pillFrame(
            screenFrame: Self.macBookScreen,
            topSafeAreaInset: Self.notchInset,
            auxiliaryTopLeftMaxX: Self.auxLeftMaxX,
            auxiliaryTopRightMinX: Self.auxRightMinX
        ))

        // Exact cutout measured on this Mac: (665, 950, 185, 32).
        #expect(frame == CGRect(x: 665, y: 950, width: 185, height: 32))
        #expect(frame.height == Self.notchInset)                // not taller than the housing
        #expect(frame.width == Self.hardwareWidth)
        #expect(frame.minX == Self.auxLeftMaxX)                // not the display midline
        #expect(frame.maxY == Self.macBookScreen.maxY)
        #expect(frame.midX != Self.macBookScreen.midX)         // 757.5 vs 756
    }

    @Test func fileDropEdgeExtendsBelowTheCameraWithoutMovingTheNotch() {
        let housing = CGRect(x: 665, y: 950, width: 185, height: 32)
        let frame = NotchLayoutMath.shelfDropFrame(below: housing)
        #expect(frame == CGRect(x: 665, y: 946, width: 185, height: 36))
        #expect(frame.contains(CGPoint(x: housing.midX, y: housing.minY - 3)))
        #expect(frame.maxY == housing.maxY)
    }

    @Test func nonNotchedScreenYieldsNoFrame() {
        // External display: no top safe-area inset → feature absent.
        #expect(NotchLayoutMath.pillFrame(
            screenFrame: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
            topSafeAreaInset: 0
        ) == nil)
    }

    @Test func negativeOriginDisplaysStayCenteredOnThemselves() throws {
        let leftDisplay = CGRect(x: -1920, y: 982, width: 1920, height: 1080)
        let frame = try #require(NotchLayoutMath.pillFrame(
            screenFrame: leftDisplay,
            topSafeAreaInset: Self.notchInset
        ))
        #expect(frame.midX == leftDisplay.midX)
        #expect(frame.maxY == leftDisplay.maxY)
    }

    @Test func activeInteractionWidensTabBeyondIdle() throws {
        let idle = try #require(NotchLayoutMath.pillFrame(
            screenFrame: Self.macBookScreen,
            topSafeAreaInset: Self.notchInset,
            auxiliaryTopLeftMaxX: Self.auxLeftMaxX,
            auxiliaryTopRightMinX: Self.auxRightMinX
        ))
        let active = try #require(NotchLayoutMath.pillFrame(
            screenFrame: Self.macBookScreen,
            topSafeAreaInset: Self.notchInset,
            auxiliaryTopLeftMaxX: Self.auxLeftMaxX,
            auxiliaryTopRightMinX: Self.auxRightMinX,
            activeInteraction: true
        ))
        #expect(active.width == idle.width + NotchLayoutMath.activeWidthBonus)
        #expect(active.midX == idle.midX)   // stays centered while widening
        #expect(active.height == idle.height)
    }

    @Test func compactIdleMatchesHardwareAndStatusNeverCoversCameraOrMovesScreenAnchor() {
        let hardware = CGRect(x: 665, y: 950, width: 185, height: 32)
        let idle = NotchLayoutMath.compactSurfaceFrame(hardware: hardware, showsStatus: false, usageProviderCount: 0)
        let work = NotchLayoutMath.compactSurfaceFrame(hardware: hardware, showsStatus: true, usageProviderCount: 0)
        #expect(idle.midX == hardware.midX && work.midX == hardware.midX)
        #expect(idle.maxY == hardware.maxY && work.maxY == hardware.maxY)
        #expect(idle.height == hardware.height && work.height == hardware.height)
        #expect(idle == hardware) // idle adds no icon wings
        #expect((work.maxX - hardware.maxX) == 56) // bounded two-line action outside cutout
        let voice = NotchLayoutMath.compactSurfaceFrame(hardware: hardware, showsStatus: true, usageProviderCount: 3, voiceOnly: true)
        #expect(voice.width == hardware.width + 64) // voice never inherits task/usage width
        #expect(voice.midX == hardware.midX && voice.height == hardware.height)
        let speaking = NotchLayoutMath.compactSurfaceFrame(hardware: hardware, showsStatus: true, usageProviderCount: 0, voiceOnly: true, speaking: true)
        #expect(speaking.width == hardware.width + 160)
        #expect(speaking.midX == hardware.midX)
        for count in [1, 3, 8] {
            let usage = NotchLayoutMath.compactSurfaceFrame(hardware: hardware, showsStatus: false, usageProviderCount: count)
            #expect((usage.width - hardware.width) / 2 >= NotchLayoutMath.compactUsageWidth(providerCount: count) + 14)
        }
        let external = CGRect(x: -2100, y: 1400, width: 148, height: 22)
        let fallback = NotchLayoutMath.compactSurfaceFrame(hardware: external, showsStatus: true, usageProviderCount: 0)
        #expect(fallback.midX == external.midX && fallback.maxY == external.maxY)
    }

    @Test func todayCountAndUsageShareTheIdleNotchWings() {
        let hardware = CGRect(x: 665, y: 950, width: 185, height: 32)
        let today = NotchLayoutMath.compactSurfaceFrame(
            hardware: hardware, showsStatus: false, usageProviderCount: 0, hasTodaySuggestions: true)
        #expect(today.width == hardware.width + NotchLayoutMath.compactTodayWidthBonus)
        #expect(today.midX == hardware.midX && today.maxY == hardware.maxY)
        for count in [1, 3, 5] {
            let frame = NotchLayoutMath.compactSurfaceFrame(
                hardware: hardware, showsStatus: false, usageProviderCount: count, hasTodaySuggestions: true)
            let wing = (frame.width - hardware.width) / 2
            #expect(wing >= NotchLayoutMath.compactTodayWidthBonus / 2)
            #expect(wing >= NotchLayoutMath.compactUsageWidth(providerCount: count) + 14)
        }
        let voice = NotchLayoutMath.compactSurfaceFrame(
            hardware: hardware, showsStatus: true, usageProviderCount: 3, voiceOnly: true, hasTodaySuggestions: true)
        #expect(voice.width == hardware.width + NotchLayoutMath.compactVoiceWidthBonus)
    }

    @Test func threeUsageRingsFitWithoutChangingNotchHeightOrCenter() throws {
        let frame = try #require(NotchLayoutMath.pillFrame(
            screenFrame: Self.macBookScreen,
            topSafeAreaInset: Self.notchInset,
            auxiliaryTopLeftMaxX: Self.auxLeftMaxX,
            auxiliaryTopRightMinX: Self.auxRightMinX,
            activeInteraction: true,
            usageProviderCount: 3
        ))
        let wing: CGFloat = (frame.width - Self.hardwareWidth) / 2
        let minimumWing: CGFloat = 3 * 17 + 2 * 5 + 12
        #expect(wing >= minimumWing)
        #expect(frame.height == Self.notchInset)
        #expect(frame.midX == (Self.auxLeftMaxX + Self.auxRightMinX) / 2)
    }

    @Test func extraUsageProvidersUseBoundedOverflowSpace() {
        #expect(NotchLayoutMath.compactUsageWidth(providerCount: 3) == 61)
        #expect(NotchLayoutMath.compactUsageWidth(providerCount: 4) > 61)
        #expect(NotchLayoutMath.compactUsageWidth(providerCount: 100) == NotchLayoutMath.compactUsageWidth(providerCount: 4))
        #expect(NotchLayoutMath.pillWidthBonus(usageProviderCount: 0) == NotchLayoutMath.activeWidthBonus)
    }

    // MARK: - Expanded card

    @Test func fullChatHasACameraWidthNeckAndTransparentWings() {
        let path = NotchLayoutMath.chatSilhouettePath(
            size: CGSize(width: 1160, height: 782), notchWidth: 185,
            neckHeight: 42, cardness: 1, bottomRadius: 24
        )
        #expect(path.contains(CGPoint(x: 580, y: 1)))
        #expect(!path.contains(CGPoint(x: 480, y: 1)))
        #expect(!path.contains(CGPoint(x: 680, y: 1)))
        #expect(!path.contains(CGPoint(x: 200, y: 30)))
        #expect(path.contains(CGPoint(x: 200, y: 44)))
        #expect(path.contains(CGPoint(x: 1, y: 80)))
        #expect(!path.contains(CGPoint(x: 1, y: 781)))
    }

    @Test func chatNeckMorphStartsAsFullWidthPill() {
        let path = NotchLayoutMath.chatSilhouettePath(
            size: CGSize(width: 320, height: 32), notchWidth: 185,
            neckHeight: 42, cardness: 0, bottomRadius: 8
        )
        #expect(path.contains(CGPoint(x: 1, y: 1)))
        #expect(path.contains(CGPoint(x: 319, y: 1)))
        #expect(!path.contains(CGPoint(x: 1, y: 31)))
        #expect(path.boundingBoxOfPath == CGRect(x: 0, y: 0, width: 320, height: 32))
    }

    @Test func chatNeckRemainsValidAcrossMorphAndSmallViewports() {
        for progress in stride(from: CGFloat(0), through: 1, by: 0.05) {
            for size in [CGSize(width: 320, height: 32), CGSize(width: 16, height: 12), CGSize(width: 1160, height: 782)] {
                let path = NotchLayoutMath.chatSilhouettePath(
                    size: size, notchWidth: 185, neckHeight: 42,
                    cardness: progress, bottomRadius: 24
                )
                #expect(!path.isEmpty)
                #expect(path.boundingBoxOfPath.minX >= 0)
                #expect(path.boundingBoxOfPath.maxX <= size.width)
                #expect(path.boundingBoxOfPath.minY >= 0)
                #expect(path.boundingBoxOfPath.maxY <= size.height)
            }
        }
        #expect(NotchLayoutMath.chatSilhouettePath(size: .zero, notchWidth: 185,
            neckHeight: 42, cardness: 1, bottomRadius: 24).isEmpty)
    }

    @Test func workspaceFlowStartsAndEndsGentlyWithoutReversing() {
        #expect(NotchLayoutMath.workspaceMorphProgress(-1) == 0)
        #expect(NotchLayoutMath.workspaceMorphProgress(2) == 1)
        #expect(NotchLayoutMath.workspaceMorphProgress(0.01) < 0.00002)
        #expect(NotchLayoutMath.workspaceMorphProgress(0.99) > 0.99998)
        var previous: CGFloat = 0
        for step in 0...120 {
            let time = CGFloat(step) / 120
            let progress = NotchLayoutMath.workspaceMorphProgress(time)
            #expect(progress >= previous)
            #expect(progress <= 1)
            #expect(abs(progress + NotchLayoutMath.workspaceMorphProgress(1 - time) - 1) < 0.000001)
            previous = progress
        }
    }

    @Test func workspaceCanReverseMidMorphWithoutNeckOrContentJumping() {
        let model = NotchSurfaceTransitionModel()
        model.prepare()
        model.present()
        model.updateMorph(easedProgress: 0.3, linearProgress: 0.3, followsFrame: true)
        let openingShape = model.morphCardness
        let openingOpacity = model.morphContentOpacity
        model.dismiss()
        model.updateMorph(easedProgress: 0, linearProgress: 0, followsFrame: true)
        #expect(model.morphCardness == openingShape)
        #expect(model.morphContentOpacity == openingOpacity)
        model.updateMorph(easedProgress: 0.5, linearProgress: 0.5, followsFrame: true)
        #expect(abs(model.morphCardness - openingShape / 2) < 0.000001)
        let closingShape = model.morphCardness
        let closingOpacity = model.morphContentOpacity
        model.prepare(preservingMorph: true)
        model.present()
        model.updateMorph(easedProgress: 0, linearProgress: 0, followsFrame: true)
        #expect(model.morphCardness == closingShape)
        #expect(model.morphContentOpacity == closingOpacity)
        model.updateMorph(easedProgress: 1, linearProgress: 1, followsFrame: true)
        #expect(model.morphCardness == 1)
        #expect(model.morphContentOpacity == 1)
    }

    @Test func expandedCardIsCenteredFlushAndTallerThanHousing() throws {
        let frame = try #require(NotchLayoutMath.expandedFrame(
            screenFrame: Self.macBookScreen,
            topSafeAreaInset: Self.notchInset,
            auxiliaryTopLeftMaxX: Self.auxLeftMaxX,
            auxiliaryTopRightMinX: Self.auxRightMinX
        ))

        let notchCenter = NotchLayoutMath.hardwareNotchCenterX(
            screenFrame: Self.macBookScreen,
            auxiliaryTopLeftMaxX: Self.auxLeftMaxX,
            auxiliaryTopRightMinX: Self.auxRightMinX
        )
        #expect(frame.midX == notchCenter)                     // camera housing, not display midline
        #expect(frame.maxY == Self.macBookScreen.maxY)         // flush with screen top
        #expect(frame.height == Self.notchInset + NotchLayoutMath.expandedHeight)
        #expect(frame.width >= NotchLayoutMath.expandedWidth)
    }

    @Test func expandedCardIsDeliberatelyHorizontal() {
        #expect(NotchLayoutMath.expandedWidth / NotchLayoutMath.expandedHeight >= 2.5)
    }

    @Test func sixteenInchClassUsesLiveGeometryNotA14InchTable() throws {
        // 16″ MacBook Pro default scaling: 1728×1117 pt, 38 pt housing,
        // ~220 pt cutout. Same formula as this 14″ Mac — no model switch.
        let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let leftMaxX: CGFloat = (1728 - 220) / 2
        let rightMinX: CGFloat = leftMaxX + 220
        let frame = try #require(NotchLayoutMath.pillFrame(
            screenFrame: screen,
            topSafeAreaInset: 38,
            auxiliaryTopLeftMaxX: leftMaxX,
            auxiliaryTopRightMinX: rightMinX
        ))
        #expect(frame == CGRect(x: leftMaxX, y: 1117 - 38, width: 220, height: 38))
    }

    @Test func expandedCardAlwaysCoversTheNotch() throws {
        // Even with an unusually wide housing (low-res scaling), the card
        // must be wider than the idle tab by a comfortable margin.
        let leftMaxX: CGFloat = 100
        let rightMinX: CGFloat = Self.macBookScreen.maxX - 100
        let wideNotchFrame = try #require(NotchLayoutMath.expandedFrame(
            screenFrame: Self.macBookScreen,
            topSafeAreaInset: Self.notchInset,
            auxiliaryTopLeftMaxX: leftMaxX,
            auxiliaryTopRightMinX: rightMinX
        ))
        let idleWidth = NotchLayoutMath.idlePillWidth(
            leftMaxX: leftMaxX,
            rightMinX: rightMinX
        )
        #expect(wideNotchFrame.width >= idleWidth + 40)
    }

    @Test func expandedCardYieldsNoFrameWithoutNotch() {
        #expect(NotchLayoutMath.expandedFrame(
            screenFrame: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
            topSafeAreaInset: 0
        ) == nil)
    }

    @Test func fallbackPillHangsBelowTheMenuBarAndStaysCentered() {
        let external = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let idle = NotchLayoutMath.fallbackPillFrame(screenFrame: external)
        let active = NotchLayoutMath.fallbackPillFrame(screenFrame: external, activeInteraction: true)

        #expect(idle.midX == external.midX)
        #expect(idle.maxY == external.maxY - NotchLayoutMath.fallbackMenuBarHeight)
        #expect(idle.width == NotchLayoutMath.fallbackIdleWidth)
        #expect(idle.height == NotchLayoutMath.fallbackPillHeight)
        #expect(active.width == idle.width + NotchLayoutMath.activeWidthBonus)
        #expect(active.midX == idle.midX)
    }

    @Test func fallbackExpandedCardMatchesControlSurfaceSize() {
        let external = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        let frame = NotchLayoutMath.fallbackExpandedFrame(screenFrame: external)

        #expect(frame.midX == external.midX)
        #expect(frame.width == NotchLayoutMath.expandedWidth)
        #expect(frame.height == NotchLayoutMath.expandedHeight)
        #expect(frame.maxY == external.maxY - NotchLayoutMath.fallbackMenuBarHeight)
    }

    @Test func compactChatIsNarrowerThanTheFullCardAndStillCoversTheNotch() throws {
        let compact = try #require(NotchLayoutMath.compactChatFrame(
            screenFrame: Self.macBookScreen,
            topSafeAreaInset: Self.notchInset,
            auxiliaryTopLeftMaxX: Self.auxLeftMaxX,
            auxiliaryTopRightMinX: Self.auxRightMinX
        ))
        let full = try #require(NotchLayoutMath.expandedFrame(
            screenFrame: Self.macBookScreen,
            topSafeAreaInset: Self.notchInset,
            auxiliaryTopLeftMaxX: Self.auxLeftMaxX,
            auxiliaryTopRightMinX: Self.auxRightMinX
        ))
        let notchCenter = NotchLayoutMath.hardwareNotchCenterX(
            screenFrame: Self.macBookScreen,
            auxiliaryTopLeftMaxX: Self.auxLeftMaxX,
            auxiliaryTopRightMinX: Self.auxRightMinX
        )

        #expect(compact.midX == notchCenter)
        #expect(compact.maxY == Self.macBookScreen.maxY)
        #expect(compact.height == Self.notchInset + NotchLayoutMath.compactChatHeight)
        #expect(compact.width >= NotchLayoutMath.compactChatWidth)
        // The compact Home card is shallower than a chat needs, so only
        // the width still orders the two.
        #expect(compact.width <= full.width)
    }

    @Test func compactChatYieldsNoFrameWithoutNotch() {
        #expect(NotchLayoutMath.compactChatFrame(
            screenFrame: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
            topSafeAreaInset: 0
        ) == nil)
    }

    @Test func fallbackCompactChatHangsBelowTheMenuBar() {
        let external = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let frame = NotchLayoutMath.fallbackCompactChatFrame(screenFrame: external)

        #expect(frame.midX == external.midX)
        #expect(frame.width == NotchLayoutMath.compactChatWidth)
        #expect(frame.height == NotchLayoutMath.compactChatHeight)
        #expect(frame.maxY == external.maxY - NotchLayoutMath.fallbackMenuBarHeight)
    }

    @Test func connectorSuggestionIsCompactCenteredAndFlush() throws {
        let frame = try #require(NotchLayoutMath.connectorSuggestionFrame(
            screenFrame: Self.macBookScreen,
            topSafeAreaInset: Self.notchInset,
            auxiliaryTopLeftMaxX: Self.auxLeftMaxX,
            auxiliaryTopRightMinX: Self.auxRightMinX
        ))
        let notchCenter = NotchLayoutMath.hardwareNotchCenterX(
            screenFrame: Self.macBookScreen,
            auxiliaryTopLeftMaxX: Self.auxLeftMaxX,
            auxiliaryTopRightMinX: Self.auxRightMinX
        )

        #expect(frame.midX == notchCenter)
        #expect(frame.maxY == Self.macBookScreen.maxY)
        #expect(frame.width >= NotchLayoutMath.connectorSuggestionWidth)
        #expect(frame.height == Self.notchInset + NotchLayoutMath.connectorSuggestionHeight)
        #expect(frame.height < Self.notchInset + NotchLayoutMath.compactChatHeight)
    }

    @Test func fallbackConnectorSuggestionHangsBelowMenuBar() {
        let external = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        let frame = NotchLayoutMath.fallbackConnectorSuggestionFrame(screenFrame: external)

        #expect(frame.midX == external.midX)
        #expect(frame.width == NotchLayoutMath.connectorSuggestionWidth)
        #expect(frame.height == NotchLayoutMath.connectorSuggestionHeight)
        #expect(frame.maxY == external.maxY - NotchLayoutMath.fallbackMenuBarHeight)
    }

    @Test func connectorSuggestionReservesASecondRowOnNarrowDisplays() throws {
        let screen = CGRect(x: 200, y: 0, width: 500, height: 480)
        let fallback = NotchLayoutMath.fallbackConnectorSuggestionFrame(screenFrame: screen)
        let hardware = try #require(NotchLayoutMath.connectorSuggestionFrame(
            screenFrame: screen, topSafeAreaInset: Self.notchInset
        ))

        #expect(screen.contains(fallback))
        #expect(screen.contains(hardware))
        #expect(fallback.height == NotchLayoutMath.connectorSuggestionStackedHeight)
        #expect(hardware.height == Self.notchInset + fallback.height)
        #expect(hardware.maxY == screen.maxY)
    }

    @Test func captionGrowsWithTextBetweenOneLineAndItsCap() {
        let oneLine = NotchLayoutMath.captionHeight(textHeight: 18, hasProgress: false)
        let threeLines = NotchLayoutMath.captionHeight(textHeight: 58, hasProgress: false)
        let essay = NotchLayoutMath.captionHeight(textHeight: 900, hasProgress: false)

        #expect(oneLine == NotchLayoutMath.captionMinimumHeight)
        #expect(threeLines > oneLine)
        #expect(essay == NotchLayoutMath.captionMaximumHeight)
        #expect(NotchLayoutMath.captionHeight(textHeight: 58, hasProgress: true)
            == threeLines + NotchLayoutMath.captionProgressHeight)
    }

    @Test func aReelAddsItsStripAboveTheWords() {
        let short = NotchLayoutMath.captionHeight(textHeight: 18, hasProgress: false, hasReel: true)
        let essay = NotchLayoutMath.captionHeight(textHeight: 900, hasProgress: false, hasReel: true)
        // Two lines of words always fit under the strip.
        #expect(short == NotchLayoutMath.captionMinimumHeight + NotchLayoutMath.captionLineHeight + NotchLayoutMath.captionReelHeight)
        #expect(essay == NotchLayoutMath.captionMaximumHeight + NotchLayoutMath.captionReelHeight)
    }

    @Test func captionHangsFromTheNotchAtItsOwnWidth() throws {
        let height = NotchLayoutMath.captionHeight(textHeight: 40, hasProgress: false)
        let frame = try #require(NotchLayoutMath.compactChatFrame(
            screenFrame: Self.macBookScreen,
            topSafeAreaInset: Self.notchInset,
            auxiliaryTopLeftMaxX: Self.auxLeftMaxX,
            auxiliaryTopRightMinX: Self.auxRightMinX,
            contentWidth: NotchLayoutMath.captionWidth,
            contentHeight: height
        ))

        #expect(frame.maxY == Self.macBookScreen.maxY)
        #expect(frame.width == NotchLayoutMath.captionWidth + NotchLayoutMath.cardShoulderRadius * 2)
        #expect(frame.height == Self.notchInset + height)
    }

    // MARK: - Pixel snap + corners

    @Test func backingAlignmentSnapsFractionalRectToNearestPixel() {
        let fractional = CGRect(x: 100.4, y: 200.4, width: 50.2, height: 32.2)
        let aligned = NotchLayoutMath.backingAlignedRect(fractional, scale: 2)
        #expect(aligned.minX == 100.5)
        #expect(aligned.minY == 200.5)
        #expect(aligned.maxX == 150.5)
        #expect(aligned.maxY == 232.5)
    }

    @Test func backingAlignmentLeavesPixelAlignedRectsAlone() {
        let alreadyAligned = CGRect(x: 665, y: 950, width: 185, height: 32)
        #expect(NotchLayoutMath.backingAlignedRect(alreadyAligned, scale: 2) == alreadyAligned)
    }

    @Test func pillCornerRadiusScalesWithHousingHeight() {
        #expect(NotchLayoutMath.pillCornerRadius(forHeight: 32) == 8)
        #expect(NotchLayoutMath.pillCornerRadius(forHeight: 38) == 9.5)
        #expect(NotchLayoutMath.pillCornerRadius(forHeight: 0) == NotchLayoutMath.pillCornerRadius)
        #expect(NotchLayoutMath.outlineStrokeWidth == 1.5)
    }

    // MARK: - Motion

    @Test func easeOutCubicStartsFastAndSettles() {
        #expect(NotchLayoutMath.easeOutCubic(0) == 0)
        #expect(NotchLayoutMath.easeOutCubic(1) == 1)
        #expect(NotchLayoutMath.easeOutCubic(-1) == 0)
        #expect(NotchLayoutMath.easeOutCubic(2) == 1)
        // Cubic ease-out is ahead of linear at the midpoint.
        #expect(NotchLayoutMath.easeOutCubic(0.5) > 0.5)
    }

    @Test func easeOutExpoAttacksFasterThanCubic() {
        #expect(NotchLayoutMath.easeOutExpo(0) == 0)
        #expect(NotchLayoutMath.easeOutExpo(1) == 1)
        #expect(NotchLayoutMath.easeOutExpo(-1) == 0)
        #expect(NotchLayoutMath.easeOutExpo(2) == 1)
        // The expand's "already there" feel: ~97% of the distance is
        // covered by the midpoint.
        #expect(NotchLayoutMath.easeOutExpo(0.5) > 0.95)
        // No overshoot — the bezel illusion forbids going past 1.
        #expect(NotchLayoutMath.easeOutExpo(0.9) <= 1)
    }

    @Test func easeInCubicStartsSlowAndAccelerates() {
        #expect(NotchLayoutMath.easeInCubic(0) == 0)
        #expect(NotchLayoutMath.easeInCubic(1) == 1)
        #expect(NotchLayoutMath.easeInCubic(-1) == 0)
        #expect(NotchLayoutMath.easeInCubic(2) == 1)
        // Ease-in is behind linear at the midpoint — the collapse holds,
        // then zips into the notch.
        #expect(NotchLayoutMath.easeInCubic(0.5) < 0.5)
    }

    @Test func swooshCurveMatchesPreviewMotionLanguage() {
        #expect(NotchLayoutMath.swooshEase(0) == 0)
        #expect(NotchLayoutMath.swooshEase(1) == 1)
        #expect(NotchLayoutMath.swooshEase(-1) == 0)
        #expect(NotchLayoutMath.swooshEase(2) == 1)
        // Fast attack without exponential pop: ahead of cubic ease-out near
        // the start, but still leaves visible settle travel after midpoint.
        #expect(NotchLayoutMath.swooshEase(0.20) > 0.50)
        #expect(NotchLayoutMath.swooshEase(0.50) > 0.80)
        #expect(NotchLayoutMath.swooshEase(0.50) < 0.95)
        #expect(NotchLayoutMath.swooshEase(0.85) < 1)
    }

    @Test func interpolatedRectWithEasedProgressIsLinear() {
        let pill = CGRect(x: 100, y: 800, width: 200, height: 48)
        let card = CGRect(x: 0, y: 400, width: 400, height: 532)

        let mid = NotchLayoutMath.interpolatedRect(from: pill, to: card, easedProgress: 0.5)

        // Unlike the `progress:` overload, the eased variant applies no
        // curve of its own — the caller's animator owns easing.
        #expect(abs(mid.width - 300) < 0.01)
        #expect(abs(mid.height - 290) < 0.01)
        #expect(abs(mid.midX - pill.midX) < 0.01)
        #expect(abs(mid.midX - card.midX) < 0.01)
    }

    @Test func morphCardnessReversesOnCollapse() {
        let expanding = NotchLayoutMath.morphCardness(linearProgress: 0.25, isExpanding: true)
        let collapsing = NotchLayoutMath.morphCardness(linearProgress: 0.25, isExpanding: false)
        #expect(expanding > 0)
        #expect(collapsing < 1)
        #expect(NotchLayoutMath.morphCardness(linearProgress: 1, isExpanding: true) == 1)
        #expect(NotchLayoutMath.morphCardness(linearProgress: 1, isExpanding: false) == 0)
    }

    @Test func morphCornersFollowTheSameBoundedResponseAsWindow() {
        for expanding in [true, false] {
            for step in 0...20 {
                let time = CGFloat(step) / 20
                let progress = min(expanding ? NotchLayoutMath.surfaceOpenProgress(time) : NotchLayoutMath.surfaceMotionProgress(time), 1)
                #expect(NotchLayoutMath.morphCardness(linearProgress: time, isExpanding: expanding) == (expanding ? progress : 1 - progress))
            }
        }
    }

    @Test func morphContentOpacityOverlapsFrameGrowthOnExpand() {
        // Reveal starts at 15% of the clock — overlapping the frame growth —
        // and is complete by 60%.
        #expect(NotchLayoutMath.morphContentOpacity(linearProgress: 0.15, isExpanding: true) == 0)
        #expect(abs(NotchLayoutMath.morphContentOpacity(linearProgress: 0.375, isExpanding: true) - 0.5) < 0.001)
        #expect(NotchLayoutMath.morphContentOpacity(linearProgress: 0.62, isExpanding: true) == 1)
        #expect(NotchLayoutMath.morphContentOpacity(linearProgress: 1, isExpanding: true) == 1)
    }

    @Test func contentOnlyFadesWithNoZoomOrBlur() {
        for opacity in stride(from: 0.0, through: 1.0, by: 0.25) {
            #expect(NotchLayoutMath.morphContentBlur(contentOpacity: CGFloat(opacity)) == 0)
            #expect(NotchLayoutMath.morphContentScale(contentOpacity: CGFloat(opacity)) == 1)
        }
        #expect(NotchLayoutMath.pillYieldBlur == 0)
    }

    @Test func openingUsesSlowerTimingWithoutSerialYieldDelay() {
        #expect(NotchLayoutMath.expandDuration == 0.56)
        #expect(NotchLayoutMath.collapseDuration < NotchLayoutMath.expandDuration)
        #expect(NotchLayoutMath.workspaceExpandDuration == 0.64)
        #expect(NotchLayoutMath.workspaceCollapseDuration <= 0.22)
        #expect(NotchLayoutMath.pillYieldDuration == 0)
    }

    @Test func surfaceResponseIsPromptMonotonicAndNeverOvershoots() {
        #expect(NotchLayoutMath.surfaceMotionProgress(-1) == 0)
        #expect(NotchLayoutMath.surfaceMotionProgress(2) == 1)
        #expect(NotchLayoutMath.surfaceMotionProgress(0.5) > 0.90)
        // Gentle initial velocity instead of a frame-sized first jump.
        #expect(NotchLayoutMath.surfaceMotionProgress(0.001) < 0.0001)
        for rate in [60, 120] {
            let frames = Int(ceil(NotchLayoutMath.expandDuration * Double(rate)))
            var previous: CGFloat = 0
            for frame in 0...frames {
                let progress = NotchLayoutMath.surfaceMotionProgress(CGFloat(frame) / CGFloat(frames))
                #expect(progress >= previous)
                #expect((0...1).contains(progress))
                previous = progress
            }
            #expect(previous == 1)
        }
    }

    @Test func surfaceFramesKeepCompactEndpointsAndScreenAnchorBothDirections() {
        let idle = CGRect(x: 640, y: 950, width: 233, height: 32)
        let open = CGRect(x: 450, y: 786, width: 613, height: 196)
        for (source, target) in [(idle, open), (open, idle)] {
            for frame in 0...40 {
                let rect = NotchLayoutMath.animatedSurfaceFrame(from: source, to: target,
                    progress: CGFloat(frame) / 40, opening: source == idle)
                #expect(abs(rect.maxY - idle.maxY) < 0.001)
                #expect(abs(rect.midX - idle.midX) < 0.001)
                #expect(rect.width >= idle.width && rect.width <= open.width)
                #expect(rect.height >= idle.height && rect.height <= open.height + (source == idle ? 2 : 0))
            }
            #expect(NotchLayoutMath.animatedSurfaceFrame(from: source, to: target, progress: 1, opening: source == idle) == target)
        }
    }

    @Test func springSettlesVerticallyWithoutWideningOrLargePanelBounce() {
        let idle = CGRect(x: 640, y: 950, width: 233, height: 32)
        let large = CGRect(x: 256.5, y: 82, width: 1000, height: 900)
        var peakHeight = large.height
        for frame in 0...120 {
            let rect = NotchLayoutMath.animatedSurfaceFrame(from: idle, to: large,
                progress: CGFloat(frame) / 120, opening: true)
            #expect(rect.width <= large.width)
            #expect(rect.height <= large.height + 2.001)
            #expect(abs(rect.maxY - idle.maxY) < 0.001)
            peakHeight = max(peakHeight, rect.height)
        }
        #expect(peakHeight > large.height)
        #expect(NotchLayoutMath.surfaceOpenProgress(0.5) > 0.95)
    }

    @Test func liquidOpenLandsExactlyWithoutOvershoot() {
        #expect(NotchLayoutMath.liquidOpenHeightProgress(linearProgress: 0) == 0)
        #expect(abs(NotchLayoutMath.liquidOpenHeightProgress(linearProgress: 1) - 1) < 0.0001)

        let samples = stride(from: 0.0, through: 1.0, by: 0.01).map {
            NotchLayoutMath.liquidOpenHeightProgress(linearProgress: CGFloat($0))
        }
        let peak = samples.max() ?? 0
        // No bounce: height never passes its final value.
        #expect(peak <= 1.0001)
    }

    @Test func liquidOpenKeepsTopFlushAndNeverOvershootsWidth() {
        let pill = CGRect(x: 600, y: 944, width: 185, height: 38)
        let card = CGRect(x: 416, y: 600, width: 680, height: 382)

        for step in 0...20 {
            let linear = CGFloat(step) / 20
            let rect = NotchLayoutMath.interpolatedRect(
                from: pill,
                to: card,
                widthProgress: NotchLayoutMath.swooshEase(linear),
                heightProgress: NotchLayoutMath.liquidOpenHeightProgress(linearProgress: linear)
            )
            // Both rects share maxY (screen top), so the top never moves.
            #expect(abs(rect.maxY - card.maxY) < 0.01)
            #expect(rect.width <= card.width + 0.01)
        }
    }

    @Test func morphContentOpacityFadesOutEarlyOnCollapse() {
        #expect(NotchLayoutMath.morphContentOpacity(linearProgress: 0, isExpanding: false) == 1)
        // Gone within the first 35% so text never squashes against the
        // shrinking frame.
        #expect(NotchLayoutMath.morphContentOpacity(linearProgress: 0.35, isExpanding: false) == 0)
        #expect(NotchLayoutMath.morphContentOpacity(linearProgress: 1, isExpanding: false) == 0)
    }

    @Test func morphBezelOpacityStartsSolidAndClearsOnExpand() {
        // Solid bezel black at the click instant — indistinguishable from
        // the pill it replaces.
        #expect(NotchLayoutMath.morphBezelOpacity(linearProgress: 0, isExpanding: true) == 1)
        // Glass fully revealed by 30% of the duration.
        #expect(NotchLayoutMath.morphBezelOpacity(linearProgress: 0.30, isExpanding: true) == 0)
        #expect(NotchLayoutMath.morphBezelOpacity(linearProgress: 1, isExpanding: true) == 0)
    }

    @Test func morphBezelOpacityReturnsForPillHandoffOnCollapse() {
        #expect(NotchLayoutMath.morphBezelOpacity(linearProgress: 0, isExpanding: false) == 0)
        #expect(NotchLayoutMath.morphBezelOpacity(linearProgress: 0.60, isExpanding: false) == 0)
        // Solid bezel black again by the time the real pill reappears.
        #expect(NotchLayoutMath.morphBezelOpacity(linearProgress: 1, isExpanding: false) == 1)
    }

    @Test func interpolatedRectMorphsFromPillToCardThroughCenter() {
        let pill = CGRect(x: 100, y: 800, width: 200, height: 48)
        let card = CGRect(x: 0, y: 400, width: 400, height: 532)

        let start = NotchLayoutMath.interpolatedRect(from: pill, to: card, progress: 0)
        let end = NotchLayoutMath.interpolatedRect(from: pill, to: card, progress: 1)
        let mid = NotchLayoutMath.interpolatedRect(from: pill, to: card, progress: 0.5)

        #expect(start == pill)
        #expect(end == card)
        #expect(mid.width > pill.width)
        #expect(mid.width < card.width)
        #expect(mid.height > pill.height)
        #expect(mid.height < card.height)
        // Stays centered: both frames share the same midX.
        #expect(abs(mid.midX - pill.midX) < 0.01)
        #expect(abs(mid.midX - card.midX) < 0.01)
    }

    @Test func menuBarHeightReadsTheGapWhenItLooksLikeAMenuBar() {
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let visible = CGRect(x: 0, y: 0, width: 1920, height: 1055)
        #expect(NotchLayoutMath.menuBarHeight(screenFrame: screen, visibleFrame: visible, systemThickness: 24) == 25)
    }

    @Test func menuBarHeightIgnoresADockOrHiddenBar() {
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let dockOnTop = CGRect(x: 0, y: 0, width: 1920, height: 960)
        let hiddenBar = screen
        #expect(NotchLayoutMath.menuBarHeight(screenFrame: screen, visibleFrame: dockOnTop, systemThickness: 24) == 24)
        #expect(NotchLayoutMath.menuBarHeight(screenFrame: screen, visibleFrame: hiddenBar, systemThickness: 24) == 24)
        #expect(NotchLayoutMath.menuBarHeight(screenFrame: screen, visibleFrame: hiddenBar, systemThickness: 0) == NotchLayoutMath.fallbackMenuBarHeight)
    }

    @Test func savedLargeHomeFitsSmallerDisplayWithoutMovingTopAnchor() throws {
        let screen = CGRect(x: -1024, y: 200, width: 1024, height: 768)
        let frame = try #require(NotchLayoutMath.expandedFrame(
            screenFrame: screen, topSafeAreaInset: 32,
            contentWidth: 1800, contentHeight: 1200
        ))
        #expect(frame == screen)
    }

    @Test func offCenterHousingKeepsEntireCardReachable() throws {
        let screen = CGRect(x: -800, y: -200, width: 800, height: 600)
        let frame = try #require(NotchLayoutMath.compactChatFrame(
            screenFrame: screen, topSafeAreaInset: 32,
            auxiliaryTopLeftMaxX: -200, auxiliaryTopRightMinX: -20,
            contentWidth: 680, contentHeight: 250
        ))
        #expect(frame.maxX == screen.maxX)
        #expect(frame.minX >= screen.minX)
        #expect(frame.maxY == screen.maxY)
        // The frame still covers the actual camera housing.
        #expect(frame.minX <= -200)
        #expect(frame.maxX >= -20)
    }

    @Test func everySoftwareSurfaceFitsSmallDisplayAndKeepsMenuBarClear() {
        let screen = CGRect(x: -500, y: -700, width: 500, height: 400)
        let frames = [
            NotchLayoutMath.fallbackExpandedFrame(screenFrame: screen, contentWidth: 1100, contentHeight: 820),
            NotchLayoutMath.fallbackCompactChatFrame(screenFrame: screen, contentWidth: 680, contentHeight: 500),
            NotchLayoutMath.fallbackConnectorSuggestionFrame(screenFrame: screen)
        ]
        for frame in frames {
            #expect(frame.minX >= screen.minX)
            #expect(frame.maxX <= screen.maxX)
            #expect(frame.minY >= screen.minY)
            #expect(frame.maxY == screen.maxY - NotchLayoutMath.fallbackMenuBarHeight)
        }
    }

    // MARK: - Shoulders

    @Test func shouldersGrowWithCardnessAndClamp() {
        #expect(NotchLayoutMath.cardShoulderRadius == 10)
        #expect(NotchLayoutMath.shoulderRadius(cardness: 0) == 0)
        #expect(NotchLayoutMath.shoulderRadius(cardness: 0.5) == 5)
        #expect(NotchLayoutMath.shoulderRadius(cardness: 1) == NotchLayoutMath.cardShoulderRadius)
        #expect(NotchLayoutMath.shoulderRadius(cardness: -1) == 0)
        #expect(NotchLayoutMath.shoulderRadius(cardness: 2) == NotchLayoutMath.cardShoulderRadius)
    }

    @Test func onlySurfacesUnderARealHousingGetShoulders() {
        #expect(NotchLayoutMath.shoulderInset(occludedTopInset: Self.notchInset) == NotchLayoutMath.cardShoulderRadius)
        #expect(NotchLayoutMath.shoulderInset(occludedTopInset: 38) == NotchLayoutMath.cardShoulderRadius)
        // Software-notch fallback passes no housing.
        #expect(NotchLayoutMath.shoulderInset(occludedTopInset: 0) == 0)
    }

    @Test func expandedFrameAddsOneShoulderEachSideAroundTheSameBody() throws {
        let frame = try #require(NotchLayoutMath.expandedFrame(
            screenFrame: Self.macBookScreen,
            topSafeAreaInset: Self.notchInset,
            auxiliaryTopLeftMaxX: Self.auxLeftMaxX,
            auxiliaryTopRightMinX: Self.auxRightMinX
        ))
        let shoulder = NotchLayoutMath.cardShoulderRadius
        #expect(frame.width == NotchLayoutMath.expandedWidth + shoulder * 2)
        let body = frame.insetBy(dx: shoulder, dy: 0)
        #expect(body.width == NotchLayoutMath.expandedWidth)   // 600pt card body, unchanged
        #expect(body.midX == frame.midX)
        #expect(frame.maxY == Self.macBookScreen.maxY)         // shoulders meet the screen top
        // The extra strip beside the body is just the fillet, nothing more.
        #expect(frame.width - body.width == 20)

        let compact = try #require(NotchLayoutMath.compactChatFrame(
            screenFrame: Self.macBookScreen,
            topSafeAreaInset: Self.notchInset,
            auxiliaryTopLeftMaxX: Self.auxLeftMaxX,
            auxiliaryTopRightMinX: Self.auxRightMinX
        ))
        #expect(compact.width == NotchLayoutMath.compactChatWidth + shoulder * 2)
        let suggestion = try #require(NotchLayoutMath.connectorSuggestionFrame(
            screenFrame: Self.macBookScreen,
            topSafeAreaInset: Self.notchInset,
            auxiliaryTopLeftMaxX: Self.auxLeftMaxX,
            auxiliaryTopRightMinX: Self.auxRightMinX
        ))
        #expect(suggestion.width == NotchLayoutMath.connectorSuggestionWidth + shoulder * 2)
    }

    @Test func fallbackFramesHaveNoShoulderStrip() {
        let external = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        #expect(NotchLayoutMath.fallbackExpandedFrame(screenFrame: external).width == NotchLayoutMath.expandedWidth)
        #expect(NotchLayoutMath.fallbackCompactChatFrame(screenFrame: external).width == NotchLayoutMath.compactChatWidth)
    }

    /// 620×196: the 600×164 card body under a 32pt housing, plus shoulders.
    private static let cardSize = CGSize(
        width: NotchLayoutMath.expandedWidth + NotchLayoutMath.cardShoulderRadius * 2,
        height: 32 + NotchLayoutMath.expandedHeight
    )

    private static func cardSilhouette() -> CGPath {
        NotchLayoutMath.silhouettePath(
            size: cardSize,
            shoulderRadius: NotchLayoutMath.cardShoulderRadius,
            bottomRadius: NotchLayoutMath.cardCornerRadius
        )
    }

    @Test func silhouetteTopEdgeSpansTheWholeWindow() {
        let path = Self.cardSilhouette()
        let bounds = path.boundingBoxOfPath
        #expect(abs(bounds.minX) < 0.001)
        #expect(abs(bounds.minY) < 0.001)
        #expect(abs(bounds.width - Self.cardSize.width) < 0.001)
        #expect(abs(bounds.height - Self.cardSize.height) < 0.001)
        // The upstream zero-curvature ramp tapers inside the bounding edge.
        // The body itself must stay flush with the bezel on both sides.
        let bodyInset = NotchLayoutMath.cardShoulderRadius + 0.5
        #expect(path.contains(CGPoint(x: bodyInset, y: 0.2)))
        #expect(path.contains(CGPoint(x: Self.cardSize.width - bodyInset, y: 0.2)))
        #expect(path.contains(CGPoint(x: Self.cardSize.width / 2, y: 0.5)))
    }

    @Test func shouldersHaveSmoothConcaveJoins() {
        let path = Self.cardSilhouette()
        let r = NotchLayoutMath.cardShoulderRadius
        let w = Self.cardSize.width
        // Left fillet is centred at (0, r): black outside that circle,
        // transparent inside it.
        #expect(path.contains(CGPoint(x: r * 0.8, y: r * 0.2)))     // 11.3pt from centre
        #expect(!path.contains(CGPoint(x: 2, y: r - 2)))            // 2.8pt from centre
        #expect(!path.contains(CGPoint(x: r * 0.3, y: r * 0.5)))    // 5.8pt from centre
        // Mirrored on the right, centred at (w, r).
        #expect(path.contains(CGPoint(x: w - r * 0.8, y: r * 0.2)))
        #expect(!path.contains(CGPoint(x: w - 2, y: r - 2)))
        // Below the shoulder the strip beside the body is empty…
        #expect(!path.contains(CGPoint(x: r / 2, y: 60)))
        #expect(!path.contains(CGPoint(x: w - r / 2, y: 60)))
        // …and the body starts exactly `r` in.
        #expect(path.contains(CGPoint(x: r + 0.5, y: 60)))
        #expect(path.contains(CGPoint(x: w - r - 0.5, y: 60)))
    }

    @Test func silhouetteBottomUsesTheCardRadius() {
        let path = Self.cardSilhouette()
        let r = NotchLayoutMath.cardShoulderRadius
        let h = Self.cardSize.height
        // The body's bottom-left corner is rounded away.
        #expect(!path.contains(CGPoint(x: r + 1, y: h - 1)))
        #expect(path.contains(CGPoint(x: r + NotchLayoutMath.cardCornerRadius, y: h - 1)))
        #expect(path.contains(CGPoint(x: Self.cardSize.width / 2, y: h - 0.5)))
    }

    @Test func zeroShoulderIsThePillShape() {
        // The morph starts here: the pill is the hardware cutout, square on
        // top, so its full width is filled at every height above the corners.
        let pill = CGSize(width: Self.hardwareWidth, height: Self.notchInset)
        let path = NotchLayoutMath.silhouettePath(
            size: pill,
            shoulderRadius: NotchLayoutMath.shoulderRadius(cardness: 0),
            bottomRadius: NotchLayoutMath.pillCornerRadius(forHeight: Self.notchInset)
        )
        #expect(path.contains(CGPoint(x: 0.5, y: 0.5)))
        #expect(path.contains(CGPoint(x: 0.5, y: pill.height / 2)))
        #expect(path.contains(CGPoint(x: pill.width - 0.5, y: pill.height / 2)))
        #expect(!path.contains(CGPoint(x: 0.5, y: pill.height - 0.5)))   // rounded bottom corner
        #expect(abs(path.boundingBoxOfPath.width - pill.width) < 0.001)
    }

    @Test func silhouetteSurvivesDegenerateSizes() {
        #expect(NotchLayoutMath.silhouettePath(size: .zero, shoulderRadius: 10, bottomRadius: 24).isEmpty)
        // A frame narrower than the fillets (early morph) clamps instead of
        // drawing a self-intersecting outline.
        let tiny = NotchLayoutMath.silhouettePath(
            size: CGSize(width: 16, height: 12),
            shoulderRadius: 10,
            bottomRadius: 24
        )
        #expect(!tiny.isEmpty)
        #expect(tiny.boundingBoxOfPath.width <= 16.001)
        #expect(tiny.contains(CGPoint(x: 8, y: 1)))
    }
}
