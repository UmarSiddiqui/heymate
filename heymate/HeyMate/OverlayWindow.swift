//
//  OverlayWindow.swift
//  HeyMate
//
//  The transparent, click-through windows the floating cursor and on-screen
//  drawings live in, one per display, and the manager that shows and hides
//  them. The manager also runs spatial selection: for one drag it lets the
//  overlay under the pointer take mouse events and records the shape drawn.
//

import AppKit
import SwiftUI

/// A borderless, clear window covering one screen. It sits above menus and
/// pop-ups, follows the user across Spaces and full-screen apps, and never
/// takes focus or clicks. A non-activating panel, so the one time it does
/// take the mouse (circling while holding the talk keys) HeyMate doesn't
/// come forward and the app being asked about stays frontmost.
final class OverlayWindow: NSPanel {
    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .screenSaver
        ignoresMouseEvents = true
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        setFrame(screen.frame, display: false)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class OverlayWindowManager {
    private var windows: [OverlayWindow] = []
    /// The first overlay of a launch plays the welcome; later ones don't.
    var hasShownOverlayBefore = false

    func isShowingOverlay() -> Bool {
        !windows.isEmpty
    }

    func showOverlay(onScreens screens: [NSScreen], companionManager: CompanionManager) {
        hideOverlay()
        let isFirstAppearance = !hasShownOverlayBefore
        hasShownOverlayBefore = true

        for screen in screens {
            let window = OverlayWindow(screen: screen)
            // Applies the "Show in screen recordings" preference to it.
            AppPresencePreferences.shared.registerAmbientWindow(window)

            let hostingView = NSHostingView(rootView: CompanionCursorView(
                screenFrame: screen.frame,
                isFirstAppearance: isFirstAppearance,
                companionManager: companionManager
            ))
            // The window is sized once; don't let SwiftUI layout resize it.
            hostingView.sizingOptions = []
            hostingView.frame = screen.frame
            window.contentView = hostingView

            windows.append(window)
            window.orderFrontRegardless()
        }
    }

    /// Takes the overlays off screen without tearing them down, so the
    /// screenshot picker can't select them; `false` puts them back.
    func setYielded(_ yielded: Bool) {
        for window in windows {
            if yielded {
                window.orderOut(nil)
            } else {
                window.orderFrontRegardless()
            }
        }
    }

    func hideOverlay() {
        for window in windows {
            window.orderOut(nil)
            window.contentView = nil
        }
        windows.removeAll()
    }

    // MARK: - Spatial selection

    private struct SpatialCapture {
        let window: OverlayWindow
        let screenFrame: CGRect
        let draftChanged: ([CGPoint]) -> Void
        let completion: (CGRect?, SpatialGeometry.NormalizedSelection?) -> Void
        var stroke = HoverStroke()
        var monitors: [Any] = []
        var acceptedMouseMoved = false
    }

    private var spatialCapture: SpatialCapture?

    /// True from the press until the gesture is finished or discarded.
    var isSpatialCaptureActive: Bool { spatialCapture != nil }

    /// Lets the overlay under the pointer receive the mouse and records the
    /// pointer's path in its top-left coordinates. Moving the pointer draws,
    /// no click needed (a click-drag still works). A short pause starts a new
    /// stroke, so the trip to the target is dropped. `completion` gets the
    /// screen frame and the normalized selection, or two nils when nothing
    /// usable was drawn. A discarded gesture calls nothing.
    func beginSpatialCapture(
        draftChanged: @escaping ([CGPoint]) -> Void,
        completion: @escaping (CGRect?, SpatialGeometry.NormalizedSelection?) -> Void
    ) {
        guard spatialCapture == nil else { return }

        let mouse = NSEvent.mouseLocation
        guard let window = windows.first(where: { $0.screen?.frame.contains(mouse) ?? false }) ?? windows.first,
              let screenFrame = window.screen?.frame
        else {
            completion(nil, nil)
            return
        }

        window.ignoresMouseEvents = false
        let acceptedMouseMoved = window.acceptsMouseMovedEvents
        window.acceptsMouseMovedEvents = true
        var capture = SpatialCapture(
            window: window,
            screenFrame: screenFrame,
            draftChanged: draftChanged,
            completion: completion
        )
        capture.acceptedMouseMoved = acceptedMouseMoved

        let local = { (point: NSPoint) in
            CGPoint(x: point.x - screenFrame.minX, y: screenFrame.maxY - point.y)
        }
        let draw = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .leftMouseDragged]) { [weak self] event in
            guard let self, event.window === window, self.spatialCapture != nil else { return event }
            self.spatialCapture?.stroke.add(local(window.convertPoint(toScreen: event.locationInWindow)),
                                            at: event.timestamp, newStroke: event.type == .leftMouseDown)
            if let capture = self.spatialCapture { capture.draftChanged(capture.stroke.display) }
            return event
        }
        let release = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            guard let self, event.window === window, let capture = self.spatialCapture else { return event }
            if !capture.stroke.current.isEmpty {
                self.spatialCapture?.stroke.add(local(window.convertPoint(toScreen: event.locationInWindow)), at: event.timestamp)
            }
            self.finishSpatialCapture()
            return event
        }
        capture.monitors = [draw, release].compactMap { $0 }
        spatialCapture = capture
    }

    /// Finishes the gesture with whatever has been drawn so far.
    func finishSpatialCapture() {
        guard let capture = spatialCapture else { return }
        let outline = SpatialGeometry.ramerDouglasPeucker(points: capture.stroke.kept, epsilon: 3.0)
        let selection = SpatialGeometry.normalize(polygonScreenLocal: outline, frameSize: capture.screenFrame.size)
        endSpatialCapture()
        capture.completion(selection == nil ? nil : capture.screenFrame, selection)
    }

    /// Discards the gesture and makes the overlay click-through again.
    func endSpatialCapture() {
        guard let capture = spatialCapture else { return }
        capture.monitors.forEach(NSEvent.removeMonitor)
        capture.window.acceptsMouseMovedEvents = capture.acceptedMouseMoved
        capture.window.ignoresMouseEvents = true
        spatialCapture = nil
    }
}

/// The pointer's path while Talk is held, split into strokes at pauses.
/// Moving to a target, pausing, then circling it keeps only the circle.
nonisolated struct HoverStroke: Equatable {
    /// Resting this long starts a new stroke.
    static let pause: TimeInterval = 0.4
    /// Shorter strokes are jitter, not a mark.
    static let minimumLength: CGFloat = 40

    private(set) var strokes: [[CGPoint]] = []
    private var lastTime: TimeInterval?

    mutating func add(_ point: CGPoint, at time: TimeInterval, newStroke: Bool = false) {
        let rested = lastTime.map { time - $0 >= Self.pause } ?? true
        if newStroke || rested || strokes.isEmpty {
            strokes.append([point])
        } else {
            strokes[strokes.count - 1].append(point)
        }
        lastTime = time
    }

    var current: [CGPoint] { strokes.last ?? [] }

    /// The mark to keep: the last stroke long enough to mean something.
    var kept: [CGPoint] { strokes.last { Self.length($0) >= Self.minimumLength } ?? [] }

    /// What to show while drawing: the stroke in progress once it is more
    /// than a nudge, otherwise the last real mark.
    var display: [CGPoint] { Self.length(current) >= 12 ? current : kept }

    static func length(_ points: [CGPoint]) -> CGFloat {
        zip(points, points.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
    }
}
