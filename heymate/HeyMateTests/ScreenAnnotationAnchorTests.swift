import AppKit
import ApplicationServices
import Carbon
import Testing
@testable import HeyMate

@MainActor
struct ScreenAnnotationAnchorTests {
    @Test func originallyVisibleSmallestTargetWinsEvenWhenGeometryOverlaps() throws {
        let window = AXUIElementCreateApplication(101)
        let body = AXUIElementCreateApplication(102)
        let button = AXUIElementCreateApplication(103)
        let clip = CGRect(x: 30, y: 20, width: 400, height: 300)
        let bodyAnchor = landmark(body, in: window, frame: clip, clip: clip)
        let buttonFrame = CGRect(x: 150, y: 170, width: 90, height: 30)
        let buttonAnchor = landmark(button, in: window, frame: buttonFrame, clip: clip)
        let evidence = ScreenAnnotationAnchor.Capture(application: window, window: window, pid: 101,
            windowFrame: clip, title: "Fixture", document: nil, landmarks: [bodyAnchor, buttonAnchor])

        let mark = CGRect(x: 145, y: 165, width: 100, height: 40)
        let anchor = try #require(evidence.anchor(at: CGPoint(x: 170, y: 180), markBounds: mark))
        #expect(CFEqual(anchor.element, button))
        #expect(anchor.initialFrame == buttonFrame)
        #expect(anchor.markBounds == mark)
        #expect(evidence.anchor(at: CGPoint(x: 445, y: 180), markBounds: mark) == nil)
    }

    @Test func ambiguousCapturedTargetsAreUnresolved() {
        let window = AXUIElementCreateApplication(101)
        let frame = CGRect(x: 20, y: 20, width: 100, height: 30)
        let evidence = ScreenAnnotationAnchor.Capture(application: window, window: window, pid: 101,
            windowFrame: frame, title: "Fixture", document: nil, landmarks: [
                landmark(AXUIElementCreateApplication(102), in: window, frame: frame, clip: frame),
                landmark(AXUIElementCreateApplication(103), in: window, frame: frame, clip: frame)
            ])
        #expect(evidence.anchor(at: CGPoint(x: 40, y: 40), markBounds: frame) == nil)
        #expect(ScreenAnnotationAnchor.Capture.sameWindow(frame, frame.offsetBy(dx: 2, dy: 2)))
        #expect(!ScreenAnnotationAnchor.Capture.sameWindow(frame, frame.offsetBy(dx: 18, dy: 0)))
    }

    @Test func webPageMustKeepItsCapturedAddressAndRemainVisible() {
        let page = ScreenAnnotationAnchor.Capture.WebDocument(
            area: AXUIElementCreateApplication(102), address: "https://example.com/one#section")
        #expect(page.matches(role: "AXWebArea", isHidden: nil, currentAddress: page.address))
        #expect(!page.matches(role: "AXWebArea", isHidden: false, currentAddress: "https://example.com/two"))
        #expect(!page.matches(role: "AXWebArea", isHidden: true, currentAddress: page.address))
        #expect(!page.matches(role: nil, isHidden: nil, currentAddress: nil))
    }

    @Test func pageNavigationKeysRebaseGuidanceWithoutTreatingShortcutsAsScrolling() {
        for key in [kVK_PageUp, kVK_PageDown, kVK_Home, kVK_End] {
            #expect(ScreenAnnotationAnchor.isPageScrollKey(UInt16(key), modifiers: []))
        }
        #expect(ScreenAnnotationAnchor.isPageScrollKey(UInt16(kVK_PageDown), modifiers: [.function]))
        for modifier: NSEvent.ModifierFlags in [.command, .control, .option, .shift] {
            #expect(!ScreenAnnotationAnchor.isPageScrollKey(UInt16(kVK_PageDown), modifiers: modifier))
        }
        #expect(!ScreenAnnotationAnchor.isPageScrollKey(UInt16(kVK_Tab), modifiers: []))
        #expect(!ScreenAnnotationAnchor.isPageScrollKey(UInt16(kVK_ANSI_A), modifiers: []))
    }

    @Test func aClippedAccessibilityFrameDoesNotMeanTheTargetWasResized() {
        let viewport = CGRect(x: 50, y: 100, width: 700, height: 600)
        let original = CGRect(x: 150, y: 300, width: 200, height: 80)
        #expect(ScreenAnnotationAnchor.isClipped(CGRect(x: 150, y: 100, width: 200, height: 30), comparedTo: original, by: viewport))
        #expect(ScreenAnnotationAnchor.isClipped(CGRect(x: 700, y: 300, width: 50, height: 80), comparedTo: original, by: viewport))
        #expect(!ScreenAnnotationAnchor.isClipped(CGRect(x: 150, y: 300, width: 200, height: 30), comparedTo: original, by: viewport))
        #expect(!ScreenAnnotationAnchor.isClipped(CGRect(x: 150, y: 100, width: 200, height: 100), comparedTo: original, by: viewport))
    }

    @Test func aPartlyVisibleTargetFadesPastItsCenterWithoutMovingThePointerOutsideTheViewport() throws {
        let viewport = CGRect(x: 0, y: 100, width: 500, height: 300)
        let full = CGRect(x: 60, y: 140, width: 120, height: 80)
        let partial = full.offsetBy(dx: 0, dy: -100)
        let mark = partial.insetBy(dx: -8, dy: -8)
        let center = CGPoint(x: partial.midX, y: partial.midY)
        let visible = try #require(ScreenAnnotationAnchor.visiblePlacement(
            target: partial, mark: mark, point: center, viewport: viewport, allowsPartialVisibility: true
        ))
        #expect(visible.probe == CGPoint(x: center.x, y: 101))
        #expect(visible.opacity == 0.25)
        #expect(ScreenAnnotationAnchor.visiblePlacement(
            target: partial, mark: mark, point: center, viewport: viewport, allowsPartialVisibility: false
        ) == nil)
        #expect(ScreenAnnotationAnchor.visiblePlacement(
            target: partial.offsetBy(dx: 0, dy: -20), mark: mark,
            point: center, viewport: viewport, allowsPartialVisibility: true
        ) == nil)
        let returned = try #require(ScreenAnnotationAnchor.visiblePlacement(
            target: full, mark: full, point: CGPoint(x: full.midX, y: full.midY),
            viewport: viewport, allowsPartialVisibility: true
        ))
        #expect(returned.opacity == 1)
    }

    @Test func clippedFramesRecoverTheSameTranslationForVerticalAndHorizontalScrolling() {
        let viewport = CGRect(x: 100, y: 100, width: 500, height: 300)
        let original = CGRect(x: 180, y: 180, width: 100, height: 80)
        let partiallyAbove = original.offsetBy(dx: 0, dy: -140)
        let partiallyRight = original.offsetBy(dx: 380, dy: 0)
        for full in [partiallyAbove, partiallyRight] {
            #expect(ScreenAnnotationAnchor.unclippedFrame(
                full.intersection(viewport), original: original, viewport: viewport
            ) == full)
        }
        let narrowViewport = CGRect(x: 200, y: 100, width: 40, height: 300)
        #expect(ScreenAnnotationAnchor.unclippedFrame(
            original.intersection(narrowViewport), original: original, viewport: narrowViewport
        ) == nil)
        #expect(ScreenAnnotationAnchor.unclippedFrame(
            original.insetBy(dx: 15, dy: 0), original: original, viewport: viewport
        ) == nil)
    }

    private func landmark(_ element: AXUIElement, in window: AXUIElement, frame: CGRect, clip: CGRect) -> ScreenAnnotationAnchor {
        ScreenAnnotationAnchor(application: window, element: element, viewport: window,
            initialFrame: frame, point: .zero, markBounds: clip, textRange: nil)
    }
}
