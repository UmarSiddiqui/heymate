//
//  SpokenProgress.swift
//  HeyMate
//
//  Where a voice is in its reply, for captions that keep in step with it.
//  Kept apart from ReelCaption.swift so the speech probes compile without the
//  reply parsers.
//

import Foundation

/// Where a voice is in what it was last asked to say, in seconds of its audio.
struct SpokenProgress: Equatable {
    struct Segment: Equatable {
        /// A sentence as the voice was given it.
        let text: String
        let start: TimeInterval
        /// The sentence's speech, without the breath after it; nil while still being made.
        let speech: TimeInterval?
        /// Silences inside the sentence long enough to be a comma's pause, from its start.
        var pauses: [ClosedRange<TimeInterval>] = []
    }

    let segments: [Segment]
    let elapsed: TimeInterval
    let isFinished: Bool
}

/// A voice that can say where it is. Phonon can; a streamed cloud voice cannot yet.
@MainActor
protocol SpeechTimelineReporting: AnyObject {
    var spokenProgress: SpokenProgress? { get }
}
