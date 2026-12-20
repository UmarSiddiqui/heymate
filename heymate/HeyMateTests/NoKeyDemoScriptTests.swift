//
//  NoKeyDemoScriptTests.swift
//  HeyMateTests
//
//  The no-key demo points at places worked out from screen geometry alone.
//  These lock where it points so a Dock move or a hidden menu bar can't send
//  the buddy off screen.
//

import CoreGraphics
import Testing
@testable import HeyMate

struct NoKeyDemoScriptTests {

    private let frame = CGRect(x: 0, y: 0, width: 1512, height: 982)

    @Test func dockAtTheBottomIsVisited() {
        let visible = CGRect(x: 0, y: 70, width: 1512, height: 875)
        #expect(NoKeyDemoScript.dockEdge(frame: frame, visibleFrame: visible) == .bottom)
        let beats = NoKeyDemoScript.beats(frame: frame, visibleFrame: visible)
        #expect(beats.count == 3)
        #expect(beats[2].point == CGPoint(x: 756, y: 35))
    }

    @Test func dockOnTheSidesIsVisited() {
        let left = CGRect(x: 64, y: 0, width: 1448, height: 945)
        let right = CGRect(x: 0, y: 0, width: 1448, height: 945)
        #expect(NoKeyDemoScript.dockEdge(frame: frame, visibleFrame: left) == .left)
        #expect(NoKeyDemoScript.dockEdge(frame: frame, visibleFrame: right) == .right)
        #expect(NoKeyDemoScript.beats(frame: frame, visibleFrame: left)[2].point.x == 32)
        #expect(NoKeyDemoScript.beats(frame: frame, visibleFrame: right)[2].point.x == 1480)
    }

    @Test func hiddenDockFallsBackToTheClock() {
        let visible = CGRect(x: 0, y: 4, width: 1512, height: 941)
        #expect(NoKeyDemoScript.dockEdge(frame: frame, visibleFrame: visible) == nil)
        let last = NoKeyDemoScript.beats(frame: frame, visibleFrame: visible)[2]
        #expect(last.point.x == 1452)
        #expect(last.point.y > 945)
    }

    @Test func everyBeatStaysOnItsDisplay() {
        // A second display to the left of the main one, menu bar hidden.
        let second = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        for beat in NoKeyDemoScript.beats(frame: second, visibleFrame: second) {
            #expect(second.contains(beat.point))
            #expect(!beat.line.isEmpty)
        }
    }

    @Test func emptyScreenHasNoBeats() {
        #expect(NoKeyDemoScript.beats(frame: .zero, visibleFrame: .zero).isEmpty)
    }
}
