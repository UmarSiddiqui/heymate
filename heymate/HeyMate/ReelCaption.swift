//
//  ReelCaption.swift
//  HeyMate
//
//  Reel captions: the spoken reply shown one to three big words at a time,
//  in step with the voice, the way an edited short video does it. Two looks:
//  Punch (outlined capitals, key words on a yellow block) and Ink (marker
//  handwriting, the pen circling each key word). Calm is the card beside the
//  cursor. Design: the "HeyMate caption styles" canvas (2026-12-20).
//

import Combine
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

enum CaptionStyle: String, CaseIterable, Identifiable {
    case calm, punch, ink

    static let preferenceKey = "heymate.captionStyle"
    var id: String { rawValue }

    static var current: CaptionStyle {
        UserDefaults.standard.string(forKey: preferenceKey).flatMap(CaptionStyle.init(rawValue:)) ?? .calm
    }

    var title: String {
        switch self {
        case .calm: "Calm"
        case .punch: "Reel: Punch"
        case .ink: "Reel: Ink"
        }
    }

    var isReel: Bool { self != .calm }
}

/// A reply's words, which ones matter, and how they group on screen.
nonisolated struct ReelCaptionScript: Equatable {
    struct Word: Equatable {
        let text: String
        let isKey: Bool
        let syllables: Int
        /// Breath after the word: a comma or the end of a sentence.
        let pause: TimeInterval
    }

    static let maximumChunkWords = 3
    static let maximumChunkCharacters = 14
    /// Words a chunk never ends on ("the", "of"): they belong with the next word.
    private static let leaning: Set<String> = [
        "a", "an", "the", "of", "to", "and", "or", "but", "in", "on", "at", "for", "with", "by", "my", "your", "our", "their", "his", "her", "is",
    ]

    /// Long words that still carry no point of their own.
    private static let plainWords: Set<String> = [
        "because", "about", "there", "their", "which", "would", "could", "should", "these", "those", "really", "where",
        "though", "through", "other", "after", "before", "might", "first", "still", "thing", "things", "something",
        "anything", "everything", "theres", "youre", "youll", "theyre", "doesnt", "dont", "cant", "wont", "going",
        "right", "maybe", "actually", "basically", "pretty", "probably", "whatever", "another",
    ]

    let words: [Word]
    let chunks: [Range<Int>]

    /// Key words are the ones the model wrote in **bold**, and numbers.
    init(_ reply: String) {
        // Each word inside **bold** (or __bold__) carries a marker through the split.
        let text = GuidedReplyParser.strippingControlTags(from: reply)
        var marked = ""
        var rest = text[...]
        while let open = rest.range(of: #"(\*\*|__)(.+?)\1"#, options: .regularExpression) {
            marked += rest[..<open.lowerBound]
            let inner = rest[open].dropFirst(2).dropLast(2)
            marked += inner.split(separator: " ", omittingEmptySubsequences: false).map { "\u{1}" + $0 }.joined(separator: " ")
            rest = rest[open.upperBound...]
        }
        marked += rest
        var words: [Word] = []
        for token in marked.split(whereSeparator: \.isWhitespace) {
            let isBold = token.contains("\u{1}")
            let word = token.replacingOccurrences(of: #"[*_`#\x{01}]"#, with: "", options: .regularExpression)
            guard word.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
            let pause: TimeInterval = word.last.map { ".!?".contains($0) ? 0.28 : ",;:—".contains($0) ? 0.14 : 0 } ?? 0
            words.append(Word(text: word, isKey: isBold || word.contains(where: \.isNumber),
                              syllables: Self.syllables(in: word), pause: pause))
        }
        // Spoken replies carry no bold: a sentence without a key word gets its strongest word.
        var sentenceStart = 0
        for index in words.indices where words[index].pause >= 0.28 || index == words.count - 1 {
            let sentence = sentenceStart...index
            sentenceStart = index + 1
            guard !words[sentence].contains(where: \.isKey) else { continue }
            let pick = sentence.filter { position in
                let letters = Self.normalized(words[position].text)
                return letters.count >= 5 && !Self.plainWords.contains(letters)
            }.max { Self.normalized(words[$0].text).count <= Self.normalized(words[$1].text).count }
            if let pick {
                let word = words[pick]
                words[pick] = Word(text: word.text, isKey: true, syllables: word.syllables, pause: word.pause)
            }
        }
        self.words = words
        chunks = Self.chunks(of: words)
    }

    static func chunks(of words: [Word]) -> [Range<Int>] {
        var chunks: [Range<Int>] = []
        var start = 0
        var index = 0
        func length(_ range: Range<Int>) -> Int {
            words[range].map(\.text.count).reduce(0, +) + max(0, range.count - 1)
        }
        while index < words.count {
            let candidate = start..<(index + 1)
            let keys = words[candidate].filter(\.isKey).count
            if candidate.count > 1, candidate.count > maximumChunkWords || length(candidate) > maximumChunkCharacters || keys > 1 {
                // Close before this word; a leaning word moves on with it.
                var end = index
                if end - start > 1, leaning.contains(normalized(words[end - 1].text)) { end -= 1 }
                chunks.append(start..<end)
                start = end
                continue
            }
            index += 1
            if words[index - 1].pause > 0 {
                chunks.append(start..<index)
                start = index
            }
        }
        if start < words.count { chunks.append(start..<words.count) }
        return chunks
    }

    /// When each word starts, at a voice speaking `secondsPerSyllable`.
    func wordStarts(secondsPerSyllable: TimeInterval) -> [TimeInterval] {
        var at: TimeInterval = 0
        return words.map { word in
            defer { at += Double(word.syllables) * secondsPerSyllable + word.pause }
            return at
        }
    }

    /// Word times from where the voice put each sentence. A word belongs to the sentence
    /// at the same share of the text; inside it, words split the sentence's speech by
    /// syllables and pauses. A sentence still being made is timed at `secondsPerSyllable`.
    func wordStarts(following progress: SpokenProgress, secondsPerSyllable: TimeInterval) -> [TimeInterval]? {
        let sentenceLetters = progress.segments.map { max(1, Self.letterCount($0.text)) }
        let total = Double(sentenceLetters.reduce(0, +))
        let wordLetters = words.map { max(1, Self.letterCount($0.text)) }
        let wordTotal = Double(wordLetters.reduce(0, +))
        guard !progress.segments.isEmpty, wordTotal > 0 else { return nil }
        var bounds: [Double] = [0]
        for letters in sentenceLetters { bounds.append(bounds.last! + Double(letters)) }
        var sentenceOf: [Int] = []
        var before = 0.0
        for letters in wordLetters {
            let middle = (before + Double(letters) / 2) / wordTotal * total
            before += Double(letters)
            sentenceOf.append(min(progress.segments.count - 1, max(0, bounds.firstIndex { $0 > middle }.map { $0 - 1 } ?? 0)))
        }
        var starts = Array(repeating: 0.0, count: words.count)
        for (sentence, segment) in progress.segments.enumerated() {
            let members = words.indices.filter { sentenceOf[$0] == sentence }
            guard !members.isEmpty else { continue }
            // Phrases end at a comma or the like; the voice's own silences place them exactly.
            let breaks = members.dropLast().filter { words[$0].pause > 0 }
            let heard = segment.speech.map { speech in segment.pauses.filter { $0.lowerBound > 0.05 && $0.upperBound < speech } } ?? []
            if let speech = segment.speech, !breaks.isEmpty, heard.count >= breaks.count {
                let silences = heard.sorted { $0.upperBound - $0.lowerBound > $1.upperBound - $1.lowerBound }
                    .prefix(breaks.count).sorted { $0.lowerBound < $1.lowerBound }
                var phraseStart = 0.0
                var first = members.first!
                for (number, last) in (breaks + [members.last!]).enumerated() {
                    let phraseEnd = number < silences.count ? silences[number].lowerBound : speech
                    spread(Array(first...last), from: segment.start + phraseStart, over: phraseEnd - phraseStart, into: &starts)
                    if number < silences.count { phraseStart = silences[number].upperBound }
                    first = last + 1
                }
            } else {
                // The last word's pause is the gap after the sentence, not inside it.
                let weight = members.map { Double(words[$0].syllables) + ($0 == members.last ? 0 : words[$0].pause / secondsPerSyllable) }
                    .reduce(0, +)
                spread(members, from: segment.start, over: segment.speech ?? weight * secondsPerSyllable,
                       pausesPerSyllable: 1 / secondsPerSyllable, into: &starts)
            }
        }
        return starts
    }

    /// Places words across a stretch of speech by their syllables, plus their pauses when given.
    private func spread(_ members: [Int], from start: TimeInterval, over length: TimeInterval,
                        pausesPerSyllable: Double = 0, into starts: inout [TimeInterval]) {
        let weights = members.map { Double(words[$0].syllables) + ($0 == members.last ? 0 : words[$0].pause * pausesPerSyllable) }
        let weight = max(weights.reduce(0, +), 0.001)
        var at = 0.0
        for (position, index) in members.enumerated() {
            starts[index] = start + max(0, length) * at / weight
            at += weights[position]
        }
    }

    static func letterCount(_ text: String) -> Int {
        text.filter { $0.isLetter || $0.isNumber }.count
    }

    var totalSyllables: Int { words.map(\.syllables).reduce(0, +) }
    var totalPauses: TimeInterval { words.map(\.pause).reduce(0, +) }

    /// Vowel groups, near enough for timing; a number is said as about 1.5 syllables a digit.
    static func syllables(in word: String) -> Int {
        let digits = word.filter(\.isNumber).count
        if digits > 0 { return max(1, Int((Double(digits) * 1.5).rounded())) }
        let letters = normalized(word)
        var count = 0
        var previousVowel = false
        for character in letters {
            let vowel = "aeiouy".contains(character)
            if vowel && !previousVowel { count += 1 }
            previousVowel = vowel
        }
        if letters.hasSuffix("e"), !letters.hasSuffix("le"), count > 1 { count -= 1 }
        return max(1, count)
    }

    static func normalized(_ word: String) -> String {
        word.lowercased().filter(\.isLetter)
    }
}

/// Plays a reel caption alongside the voice. The voice reports only whether
/// it is playing, so word times are estimated from syllables and the pace is
/// learned from each line actually heard.
@MainActor
final class ReelCaptionPlayer: ObservableObject {
    struct Chunk: Equatable {
        let words: [ReelCaptionScript.Word]
        /// Words of the chunk heard so far; the last of them is being said.
        let spoken: Int
        /// Changes with every new chunk, so the view can pop it in.
        let serial: Int
    }

    @Published private(set) var chunk: Chunk?
    @Published private(set) var style: CaptionStyle = .calm

    /// Learned pace. 0.25 s a syllable is about 170 words a minute.
    private(set) var secondsPerSyllable: TimeInterval = 0.25
    private var serial = 0
    private var task: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private var shownChunkStart: Int?

    var isShowing: Bool { chunk != nil }

    /// Starts the caption for a line whose voice has just started. `timeline` is where
    /// the voice is, when it can say; otherwise word times are estimated from syllables.
    func play(
        _ reply: String,
        style: CaptionStyle = .current,
        isSpeaking: @escaping @MainActor () -> Bool,
        timeline: @escaping @MainActor () -> SpokenProgress? = { nil }
    ) {
        task?.cancel()
        hideTask?.cancel()
        guard style.isReel else { hide(); return }
        let script = ReelCaptionScript(reply)
        guard !script.words.isEmpty else { return }
        self.style = style
        task = Task { [weak self] in await self?.run(script, isSpeaking: isSpeaking, timeline: timeline) }
    }

    func hide() {
        task?.cancel()
        hideTask?.cancel()
        chunk = nil
    }

    /// Words light a touch before they are heard: audio leaves the speaker late, eyes read early.
    static let lead: TimeInterval = 0.08

    private func run(
        _ script: ReelCaptionScript,
        isSpeaking: @escaping @MainActor () -> Bool,
        timeline: @escaping @MainActor () -> SpokenProgress?
    ) async {
        let started = Date()
        let estimated = script.wordStarts(secondsPerSyllable: secondsPerSyllable)
        var followedVoice = false
        var heardVoice = isSpeaking()
        var shown = -1
        var caughtUpAt: Date?
        while !Task.isCancelled {
            heardVoice = heardVoice || isSpeaking()
            let progress = timeline()
            let target: Int
            if let progress, let starts = script.wordStarts(following: progress, secondsPerSyllable: secondsPerSyllable) {
                followedVoice = true
                let now = progress.elapsed + Self.lead
                target = progress.isFinished ? script.words.count - 1 : (starts.lastIndex { $0 <= now } ?? 0)
            } else if heardVoice && !isSpeaking() {
                // No timeline and the voice is done: catch the words up quickly.
                if Date().timeIntervalSince(caughtUpAt ?? .distantPast) >= 0.07 { caughtUpAt = Date(); target = shown + 1 }
                else { target = shown }
            } else {
                let now = Date().timeIntervalSince(started) + Self.lead
                target = estimated.lastIndex { $0 <= now } ?? 0
            }
            let next = min(script.words.count - 1, max(shown, target))
            if next != shown {
                shown = next
                let range = script.chunks.first { $0.contains(next) } ?? next..<(next + 1)
                if range.lowerBound != shownChunkStart { serial += 1; shownChunkStart = range.lowerBound }
                chunk = Chunk(words: Array(script.words[range]), spoken: next - range.lowerBound + 1, serial: serial)
            }
            if shown == script.words.count - 1, !isSpeaking() { break }
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        shownChunkStart = nil
        guard !Task.isCancelled else { return }
        HeyMateLog.log("Reel caption: \(script.words.count) words, \(followedVoice ? "followed the voice's timeline" : "timed by estimate")")
        // Without a timeline, learn the voice's pace from how long the line took.
        let heard = Date().timeIntervalSince(started) - script.totalPauses
        if !followedVoice, heardVoice, heard > 0.6, script.totalSyllables >= 4 {
            let measured = min(0.5, max(0.12, heard / Double(script.totalSyllables)))
            secondsPerSyllable = secondsPerSyllable * 0.5 + measured * 0.5
        }
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            self?.chunk = nil
        }
    }
}
