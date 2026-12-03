//
//  NotchScrollPager.swift
//  HeyMate
//
//  Scrolling over the notch home turns its cards: a two-finger swipe or a
//  mouse-wheel tick moves one card, however long the gesture runs. Vertical
//  scrolling stays with a list that can still scroll under the pointer, so
//  long cards keep working.
//

import AppKit
import SwiftUI

/// The pure part: turns scroll events into at most one page step per gesture.
nonisolated struct NotchScrollPaging: Equatable {
    /// Points of travel in one gesture before the card turns.
    static let threshold: CGFloat = 36
    /// A mouse wheel has no gesture: one card per tick, then a short rest.
    static let wheelRest: TimeInterval = 0.35

    private var travel: CGFloat = 0
    private var turnedThisGesture = false
    private var lastWheelTurn: TimeInterval = -.infinity

    struct Event: Equatable {
        var deltaX: CGFloat
        var deltaY: CGFloat
        var precise: Bool
        var began: Bool
        var ended: Bool
        /// Momentum after the fingers lift.
        var momentum: Bool
        var time: TimeInterval
        /// A list under the pointer can still scroll vertically.
        var verticalScrollTaken: Bool
    }

    /// +1 for the next card, -1 for the previous one, nil for nothing yet.
    mutating func step(for event: Event) -> Int? {
        let horizontal = abs(event.deltaX) > abs(event.deltaY)
        let delta = horizontal ? event.deltaX : event.deltaY
        if !horizontal, event.verticalScrollTaken { return nil }

        guard event.precise else {
            guard delta != 0, event.time - lastWheelTurn >= Self.wheelRest else { return nil }
            lastWheelTurn = event.time
            return delta < 0 ? 1 : -1
        }
        if event.began {
            travel = 0
            turnedThisGesture = false
        }
        defer { if event.ended { travel = 0 } }
        // Momentum only finishes a gesture; it never starts a turn.
        guard !event.momentum, !turnedThisGesture else { return nil }
        travel += delta
        guard abs(travel) >= Self.threshold else { return nil }
        turnedThisGesture = true
        return travel < 0 ? 1 : -1
    }
}

/// Sits behind the panel and reports page steps for scrolls over it.
struct NotchScrollPager: NSViewRepresentable {
    var isEnabled: Bool
    var onStep: (Int) -> Void

    func makeNSView(context: Context) -> PagerView {
        let view = PagerView()
        view.onStep = onStep
        view.isEnabled = isEnabled
        return view
    }

    func updateNSView(_ view: PagerView, context: Context) {
        view.onStep = onStep
        view.isEnabled = isEnabled
    }

    static func dismantleNSView(_ view: PagerView, coordinator: ()) {
        view.stopMonitoring()
    }

    final class PagerView: NSView {
        var onStep: (Int) -> Void = { _ in }
        var isEnabled = true
        private var monitor: Any?
        private var paging = NotchScrollPaging()

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window == nil ? stopMonitoring() : startMonitoring()
        }

        // Never steal clicks from the cards above it.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private func startMonitoring() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                self?.handle(event)
                return event
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func handle(_ event: NSEvent) {
            guard isEnabled, let window, event.window === window else { return }
            let point = convert(event.locationInWindow, from: nil)
            guard bounds.contains(point) else { return }
            let step = paging.step(for: .init(
                deltaX: event.scrollingDeltaX,
                deltaY: event.scrollingDeltaY,
                precise: event.hasPreciseScrollingDeltas,
                began: event.phase.contains(.began) || event.phase.contains(.mayBegin),
                ended: event.phase.contains(.ended) || event.phase.contains(.cancelled)
                    || event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled),
                momentum: !event.momentumPhase.isEmpty,
                time: event.timestamp,
                verticalScrollTaken: canScrollVertically(at: event.locationInWindow, in: window)
            ))
            if let step { onStep(step) }
        }

        /// True when the pointer is over a list with more to show.
        private func canScrollVertically(at location: NSPoint, in window: NSWindow) -> Bool {
            guard let root = window.contentView else { return false }
            var view = root.hitTest(root.convert(location, from: nil))
            while let current = view {
                if let scroll = current as? NSScrollView, let document = scroll.documentView,
                   document.frame.height > scroll.contentView.bounds.height + 1 {
                    return true
                }
                view = current.superview
            }
            return false
        }
    }
}
