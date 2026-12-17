//
//  NoKeyDemo.swift
//  HeyMate
//
//  A short, scripted look at what HeyMate does, for someone who hasn't
//  connected an AI yet. The buddy flies to a few real places on their own
//  screen (the notch, the Apple menu, the Dock or the clock) and says what
//  each is for, so the first minute shows pointing instead of a sign-in form.
//
//  Nothing here pretends to be a model. No screenshot is taken, nothing
//  leaves the Mac, and every line is fixed text; the places come from the
//  screen's own geometry (`NSScreen.frame` against `visibleFrame`). The tour
//  says plainly that real answers start once an AI is connected.
//

import AppKit
import Foundation

/// One stop on the demo: where the buddy points, and what it says there.
nonisolated struct NoKeyDemoBeat: Equatable {
    /// Global AppKit point (origin bottom-left of the main display).
    let point: CGPoint
    /// Shown beside the cursor and spoken by the tour.
    let line: String
}

nonisolated enum NoKeyDemoScript {

    /// Where the Dock sits, read from the gap between a screen's frame and
    /// its visible frame. Nil when the Dock is hidden or on another display.
    enum DockEdge: Equatable { case bottom, left, right }

    static let introLine = "Quick demo, no AI needed. Watch the pointer."
    static let closingLine = "That's me pointing. Connect your AI and I'll do this for whatever you ask about."

    /// The beats for one display. `frame` and `visibleFrame` are that
    /// screen's `NSScreen.frame` and `NSScreen.visibleFrame`.
    static func beats(frame: CGRect, visibleFrame: CGRect) -> [NoKeyDemoBeat] {
        guard frame.width > 0, frame.height > 0 else { return [] }
        let menuBarHeight = max(frame.maxY - visibleFrame.maxY, 0)
        // A hidden menu bar still sits in the top 24 points when it shows.
        let menuBarMidY = frame.maxY - max(menuBarHeight, 24) / 2

        var beats: [NoKeyDemoBeat] = [
            NoKeyDemoBeat(point: CGPoint(x: frame.midX, y: menuBarMidY),
                          line: "I live up here. Hold the talk keys and ask about anything on your screen."),
            NoKeyDemoBeat(point: CGPoint(x: frame.minX + 18, y: menuBarMidY),
                          line: "I point at the exact thing to click, like the Apple menu for your Mac's settings."),
        ]

        switch dockEdge(frame: frame, visibleFrame: visibleFrame) {
        case .bottom:
            let dockHeight = visibleFrame.minY - frame.minY
            beats.append(NoKeyDemoBeat(point: CGPoint(x: frame.midX, y: frame.minY + dockHeight / 2),
                                       line: "Ask how to do something and I'll show you where it starts, even down in the Dock."))
        case .left:
            let dockWidth = visibleFrame.minX - frame.minX
            beats.append(NoKeyDemoBeat(point: CGPoint(x: frame.minX + dockWidth / 2, y: frame.midY),
                                       line: "Ask how to do something and I'll show you where it starts, even over in the Dock."))
        case .right:
            let dockWidth = frame.maxX - visibleFrame.maxX
            beats.append(NoKeyDemoBeat(point: CGPoint(x: frame.maxX - dockWidth / 2, y: frame.midY),
                                       line: "Ask how to do something and I'll show you where it starts, even over in the Dock."))
        case nil:
            beats.append(NoKeyDemoBeat(point: CGPoint(x: frame.maxX - 60, y: menuBarMidY),
                                       line: "Ask about anything you can see, right up to the clock in the corner."))
        }
        return beats
    }

    static func dockEdge(frame: CGRect, visibleFrame: CGRect) -> DockEdge? {
        // A few points of slack: some displays report a 1 to 4 point gap
        // with the Dock hidden.
        let slack: CGFloat = 8
        if visibleFrame.minY - frame.minY > slack { return .bottom }
        if visibleFrame.minX - frame.minX > slack { return .left }
        if frame.maxX - visibleFrame.maxX > slack { return .right }
        return nil
    }
}

extension CompanionManager {
    /// Flies the buddy to `beat` on the display that holds it, with its line
    /// as the caption. Brings the cursor out first if the tour hasn't yet.
    func showNoKeyDemoBeat(_ beat: NoKeyDemoBeat, on display: CGRect) {
        if !isOverlayVisible { showCursorOverlay() }
        pointingTarget = CursorPointingTarget(location: beat.point, displayFrame: display, caption: beat.line)
    }
}
