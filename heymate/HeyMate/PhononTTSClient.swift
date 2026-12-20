import AVFoundation
import Foundation

@MainActor
final class PhononTTSClient: TTSClient, SpeechTimelineReporting {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
    private var generation = 0
    private var task: Task<Void, Never>?
    private var synthesizing = false
    private var buffers = 0
    private var trimmer = PhononSilenceTrimmer()
    private var firstPlayback: (generation: Int, continuation: CheckedContinuation<Void, Error>)?
    private let speechEngine: PhononEngine
    /// What the reel caption follows: each sentence's place in the audio and how much has played.
    private var segments: [SpokenProgress.Segment] = []
    private var queuedLengths: [Int] = []
    private var playedSamples = 0
    private var scheduledSamples = 0
    /// When sample 0 would have played, had the audio never run dry.
    private var clockOrigin: ContinuousClock.Instant?
    /// Quiet samples in a row in the sentence being scheduled, and where the run began.
    private var quietRun = 0

    init(speechEngine: PhononEngine = .shared) {
        self.speechEngine = speechEngine
        engine.attach(player)
        engine.attach(timePitch)
        engine.connect(player, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)
    }

    var isPlaying: Bool { synthesizing || buffers > 0 }

    var spokenProgress: SpokenProgress? {
        guard !segments.isEmpty else { return nil }
        let rate = format.sampleRate * Double(timePitch.rate)
        var position = Double(playedSamples)
        if let clockOrigin {
            // The clock, held back at the end of the buffer playing now until it reports done.
            let clock = (ContinuousClock.now - clockOrigin) / .seconds(1) * rate
            position = min(max(position, clock), Double(playedSamples + (queuedLengths.first ?? 0)))
        }
        return SpokenProgress(
            segments: segments,
            elapsed: position / format.sampleRate,
            isFinished: !synthesizing && buffers == 0
        )
    }

    func speakText(_ text: String) async throws {
        stopPlayback()
        try Task.checkCancellation()
        let sentences = Self.segments(SpeechText.sanitize(text))
        guard !sentences.isEmpty else { return }
        let current = generation
        let voice = SpeechStylePreferences.onDeviceVoice
        timePitch.rate = Float(SpeechStylePreferences.speed)
        synthesizing = true
        let began = ContinuousClock.now
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                firstPlayback = (current, continuation)
                task = Task { [weak self] in
                    guard let self else { return }
                    var sentenceIndex = 0
                    do {
                        for (index, sentence) in sentences.enumerated() {
                            sentenceIndex = index
                            try Task.checkCancellation()
                            guard current == self.generation else { throw CancellationError() }
                            self.trimmer = PhononSilenceTrimmer()
                            self.segments.append(SpokenProgress.Segment(
                                text: sentence, start: Double(self.scheduledSamples) / self.format.sampleRate, speech: nil))
                            self.quietRun = 0
                            try await self.speechEngine.stream(sentence, voice: voice) { [weak self] samples in
                                try await self?.consume(samples, generation: current, began: began)
                            }
                            guard current == self.generation else { throw CancellationError() }
                            // The sentence's words are all scheduled; what finish() adds is its trailing breath.
                            if let last = self.segments.indices.last {
                                let segment = self.segments[last]
                                self.segments[last] = SpokenProgress.Segment(
                                    text: segment.text, start: segment.start,
                                    speech: Double(self.scheduledSamples) / self.format.sampleRate - segment.start,
                                    pauses: segment.pauses)
                            }
                            try self.schedule(self.trimmer.finish(), generation: current, began: began)
                        }
                        guard current == self.generation else { return }
                        if self.firstPlayback != nil { throw PhononEngine.Failure.invalidAudio }
                        self.synthesizing = false
                        HeyMateLog.log("Phonon: synthesized \(sentences.count) segments, voice \(voice), speed \(self.timePitch.rate), \(HeyMateLog.milliseconds(since: began))ms")
                    } catch {
                        guard current == self.generation else { return }
                        if Task.isCancelled || error is CancellationError {
                            self.finishFirst(throwing: CancellationError())
                            self.synthesizing = false
                            return
                        }
                        do {
                            // Finish queued audio, then repeat the failed segment and
                            // continue. Never drop the rest of a partially spoken reply.
                            while self.buffers > 0 {
                                try await Task.sleep(for: .milliseconds(20))
                                guard current == self.generation else { throw CancellationError() }
                            }
                            try Task.checkCancellation()
                            // HeyMate never speaks in the Mac system voice. The words
                            // are already on screen; the rest of this reply stays quiet.
                            HeyMateLog.log("Phonon unavailable; staying quiet (no Mac voice): \(error.localizedDescription)")
                            guard current == self.generation else { return }
                            self.finishFirst()
                        } catch {
                            if current == self.generation { self.finishFirst(throwing: error) }
                        }
                        if current == self.generation { self.synthesizing = false }
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                if self?.generation == current { self?.stopPlayback() }
            }
        }
    }

    func stopPlayback() {
        generation += 1
        segments = []
        queuedLengths = []
        playedSamples = 0
        scheduledSamples = 0
        clockOrigin = nil
        task?.cancel()
        task = nil
        synthesizing = false
        buffers = 0
        player.stop()
        finishFirst(throwing: CancellationError())
    }

    private func finishFirst(throwing error: Error? = nil) {
        let pending = firstPlayback
        firstPlayback = nil
        if let error { pending?.continuation.resume(throwing: error) }
        else { pending?.continuation.resume() }
    }

    private func consume(_ samples: [Float], generation current: Int, began: ContinuousClock.Instant) throws {
        try Task.checkCancellation()
        guard current == generation else { throw CancellationError() }
        let speech = trimmer.append(samples)
        notePauses(in: speech)
        try schedule(speech, generation: current, began: began)
    }

    /// Records silences of 150 ms or more inside the sentence: where its commas fell.
    private func notePauses(in samples: [Float]) {
        guard let last = segments.indices.last else { return }
        let minimum = Int(format.sampleRate * 0.15)
        var offset = scheduledSamples
        for sample in samples {
            if abs(sample) < 0.015 {
                quietRun += 1
            } else {
                if quietRun >= minimum {
                    let end = Double(offset) / format.sampleRate - segments[last].start
                    segments[last].pauses.append((end - Double(quietRun) / format.sampleRate)...end)
                }
                quietRun = 0
            }
            offset += 1
        }
    }

    private func schedule(_ samples: [Float], generation current: Int, began: ContinuousClock.Instant) throws {
        guard current == generation else { throw CancellationError() }
        guard !samples.isEmpty else { return }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { throw PhononEngine.Failure.invalidAudio }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
        // Queued behind nothing, this buffer starts playing now: everything before it has been heard.
        if queuedLengths.isEmpty {
            let rate = format.sampleRate * Double(timePitch.rate)
            clockOrigin = .now - .seconds(Double(scheduledSamples) / rate)
        }
        buffers += 1
        queuedLengths.append(samples.count)
        scheduledSamples += samples.count
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, current == self.generation else { return }
                self.buffers = max(0, self.buffers - 1)
                if !self.queuedLengths.isEmpty { self.playedSamples += self.queuedLengths.removeFirst() }
            }
        }
        if !player.isPlaying { player.play() }
        if firstPlayback?.generation == current {
            HeyMateLog.log("Phonon: first playback scheduled after \(HeyMateLog.milliseconds(since: began))ms")
            finishFirst()
        }
    }

    /// Bound even unpunctuated replies below the API's 4096-character limit.
    static func segments(_ text: String) -> [String] {
        var sentences = [String]()
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .bySentences) { part, _, _, _ in
            if let part, !part.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sentences.append(part.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        if sentences.isEmpty, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sentences = [text.trimmingCharacters(in: .whitespacesAndNewlines)]
        }
        return sentences.flatMap { sentence -> [String] in
            var remaining = sentence[...]
            var result = [String]()
            while remaining.count > 1_000 {
                let limit = remaining.index(remaining.startIndex, offsetBy: 1_000)
                let split = remaining[..<limit].lastIndex(where: { $0.isWhitespace }) ?? limit
                let end = split == remaining.startIndex ? limit : split
                result.append(String(remaining[..<end]))
                remaining = remaining[end...].drop(while: { $0.isWhitespace })
            }
            if !remaining.isEmpty { result.append(String(remaining)) }
            return result
        }
    }
}
