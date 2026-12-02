import CoreGraphics
import Testing
@testable import HeyMate

struct HoverStrokeTests {
    private func circle(around center: CGPoint, radius: CGFloat, from time: Double, into stroke: inout HoverStroke) {
        for step in 0...24 {
            let angle = Double(step) / 24 * 2 * .pi
            stroke.add(CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle)), at: time + Double(step) * 0.016)
        }
    }

    @Test func pauseDropsTheTripToTheTarget() {
        var stroke = HoverStroke()
        // Travel across the screen, rest, then circle the target.
        for step in 0...20 { stroke.add(CGPoint(x: Double(step) * 30, y: 100), at: Double(step) * 0.016) }
        circle(around: CGPoint(x: 600, y: 300), radius: 40, from: 1.0, into: &stroke)
        #expect(stroke.strokes.count == 2)
        #expect(stroke.kept.allSatisfy { $0.y > 200 })
    }

    @Test func jitterAfterTheCircleKeepsTheCircle() {
        var stroke = HoverStroke()
        circle(around: CGPoint(x: 300, y: 300), radius: 50, from: 0, into: &stroke)
        stroke.add(CGPoint(x: 352, y: 300), at: 2.0)
        stroke.add(CGPoint(x: 355, y: 302), at: 2.02)
        #expect(stroke.strokes.count == 2)
        #expect(stroke.kept.count == 25)
        #expect(stroke.display.count == 25)
    }

    @Test func clickStartsAFreshStrokeAndTinyMovesKeepNothing() {
        var stroke = HoverStroke()
        stroke.add(CGPoint(x: 0, y: 0), at: 0)
        stroke.add(CGPoint(x: 3, y: 2), at: 0.01)
        #expect(stroke.kept.isEmpty)
        stroke.add(CGPoint(x: 10, y: 10), at: 0.02, newStroke: true)
        #expect(stroke.strokes.count == 2)
    }
}
