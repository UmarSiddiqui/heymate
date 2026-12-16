//
//  StepTimer.swift
//  HeyMate
//
//  Times the parts of one action (reading the window, taking a screenshot,
//  waiting for the AI, acting) so the log shows where a slow step spends its
//  time. Used by the drive loop and by Talk turns.
//

import Foundation

/// Splits one action into named parts and formats them for the log.
///
/// `lap(_:)` records the time since the previous lap (or since the timer
/// started). `markOnce(_:)` records a moment measured from the start, such as
/// the first words of a streamed reply, without ending the current lap.
final class StepTimer {
    nonisolated struct Lap: Equatable, Sendable {
        let name: String
        let milliseconds: Int
    }

    private(set) var laps: [Lap] = []
    private(set) var marks: [Lap] = []
    private let now: () -> ContinuousClock.Instant
    private let started: ContinuousClock.Instant
    private var lastLap: ContinuousClock.Instant

    init(now: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now }) {
        self.now = now
        let start = now()
        started = start
        lastLap = start
    }

    /// Ends the current part and names it.
    func lap(_ name: String) {
        let instant = now()
        laps.append(Lap(name: name, milliseconds: Self.milliseconds(from: lastLap, to: instant)))
        lastLap = instant
    }

    /// Records a moment from the start, once per name.
    func markOnce(_ name: String) {
        guard !marks.contains(where: { $0.name == name }) else { return }
        marks.append(Lap(name: name, milliseconds: Self.milliseconds(from: started, to: now())))
    }

    /// Time from the start to the last lap.
    var totalMilliseconds: Int {
        Self.milliseconds(from: started, to: lastLap)
    }

    /// "read window 40 ms · AI answer 2.8 s · act 90 ms · total 2.9 s · first words at 1.1 s"
    var summary: String {
        Self.summary(laps: laps, total: totalMilliseconds, marks: marks)
    }

    nonisolated static func summary(laps: [Lap], total: Int, marks: [Lap] = []) -> String {
        var parts = laps.map { "\($0.name) \(format($0.milliseconds))" }
        parts.append("total \(format(total))")
        parts += marks.map { "\($0.name) at \(format($0.milliseconds))" }
        return parts.joined(separator: " · ")
    }

    /// Whole milliseconds below one second, tenths of a second above.
    nonisolated static func format(_ milliseconds: Int) -> String {
        guard milliseconds >= 1000 else { return "\(max(0, milliseconds)) ms" }
        let tenths = (milliseconds + 50) / 100
        return "\(tenths / 10).\(tenths % 10) s"
    }

    nonisolated static func milliseconds(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) -> Int {
        let elapsed = end - start
        return Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
    }
}
