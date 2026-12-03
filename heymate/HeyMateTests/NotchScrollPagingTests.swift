import Foundation
import Testing
@testable import HeyMate

struct NotchScrollPagingTests {
    private static func event(
        x: CGFloat = 0, y: CGFloat = 0, precise: Bool = true, began: Bool = false, ended: Bool = false,
        momentum: Bool = false, time: TimeInterval = 0, taken: Bool = false
    ) -> NotchScrollPaging.Event {
        .init(deltaX: x, deltaY: y, precise: precise, began: began, ended: ended, momentum: momentum,
              time: time, verticalScrollTaken: taken)
    }

    @Test func oneSwipeTurnsOneCard() {
        var paging = NotchScrollPaging()
        #expect(paging.step(for: Self.event(x: -20, began: true)) == nil)
        #expect(paging.step(for: Self.event(x: -20)) == 1)
        #expect(paging.step(for: Self.event(x: -80)) == nil)
        #expect(paging.step(for: Self.event(x: -40, momentum: true)) == nil)
        #expect(paging.step(for: Self.event(x: 0, ended: true)) == nil)
        #expect(paging.step(for: Self.event(x: 30, began: true)) == nil)
        #expect(paging.step(for: Self.event(x: 10)) == -1)
    }

    @Test func verticalScrollPagesUnlessAListCanScroll() {
        var paging = NotchScrollPaging()
        #expect(paging.step(for: Self.event(y: -50, began: true)) == 1)
        var listed = NotchScrollPaging()
        #expect(listed.step(for: Self.event(y: -50, began: true, taken: true)) == nil)
        // Horizontal still turns over a list.
        #expect(listed.step(for: Self.event(x: -50, began: true, taken: true)) == 1)
    }

    @Test func mouseWheelTurnsPerTickWithARest() {
        var paging = NotchScrollPaging()
        #expect(paging.step(for: Self.event(y: -1, precise: false, time: 10)) == 1)
        #expect(paging.step(for: Self.event(y: -1, precise: false, time: 10.1)) == nil)
        #expect(paging.step(for: Self.event(y: 1, precise: false, time: 10.5)) == -1)
    }
}
