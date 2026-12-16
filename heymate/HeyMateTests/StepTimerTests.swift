//
//  StepTimerTests.swift
//  HeyMateTests
//

import Foundation
import Testing
@testable import HeyMate

@MainActor
struct StepTimerTests {
    /// A clock that moves only when the test says so.
    final class FakeClock {
        let start = ContinuousClock.now
        var elapsed: Duration = .zero
        var now: ContinuousClock.Instant { start + elapsed }
    }

    @Test func lapsMeasureTheTimeSinceThePreviousLap() {
        let clock = FakeClock()
        let timer = StepTimer(now: { clock.now })
        clock.elapsed = .milliseconds(40)
        timer.lap("read window")
        clock.elapsed = .milliseconds(2_840)
        timer.lap("AI answer")
        clock.elapsed = .milliseconds(2_930)
        timer.lap("act")

        #expect(timer.laps == [
            .init(name: "read window", milliseconds: 40),
            .init(name: "AI answer", milliseconds: 2_800),
            .init(name: "act", milliseconds: 90),
        ])
        #expect(timer.totalMilliseconds == 2_930)
        #expect(timer.summary == "read window 40 ms · AI answer 2.8 s · act 90 ms · total 2.9 s")
    }

    @Test func marksCountFromTheStartOnceAndDoNotEndALap() {
        let clock = FakeClock()
        let timer = StepTimer(now: { clock.now })
        clock.elapsed = .milliseconds(300)
        timer.lap("screen capture")
        clock.elapsed = .milliseconds(1_100)
        timer.markOnce("first words")
        clock.elapsed = .milliseconds(1_500)
        timer.markOnce("first words")
        clock.elapsed = .milliseconds(3_000)
        timer.lap("AI answer")

        #expect(timer.marks == [.init(name: "first words", milliseconds: 1_100)])
        #expect(timer.laps.last == .init(name: "AI answer", milliseconds: 2_700))
        #expect(timer.summary == "screen capture 300 ms · AI answer 2.7 s · total 3.0 s · first words at 1.1 s")
    }

    @Test func formatsMillisecondsAndSeconds() {
        #expect(StepTimer.format(0) == "0 ms")
        #expect(StepTimer.format(999) == "999 ms")
        #expect(StepTimer.format(1_000) == "1.0 s")
        #expect(StepTimer.format(1_049) == "1.0 s")
        #expect(StepTimer.format(1_050) == "1.1 s")
        #expect(StepTimer.format(12_345) == "12.3 s")
        #expect(StepTimer.format(-5) == "0 ms")
    }

    @Test func aTimerWithNoLapsReportsOnlyItsTotal() {
        let timer = StepTimer(now: { ContinuousClock.now })
        #expect(timer.laps.isEmpty)
        #expect(timer.summary == "total 0 ms")
    }
}
