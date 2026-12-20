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

    var isShowing: Bool { chunk != nil }

    /// Starts the caption for a line whose voice has just started.
    func play(_ reply: String, style: CaptionStyle = .current, isSpeaking: @escaping @MainActor () -> Bool) {
        task?.cancel()
        hideTask?.cancel()
        guard style.isReel else { hide(); return }
        let script = ReelCaptionScript(reply)
        guard !script.words.isEmpty else { return }
        self.style = style
        task = Task { [weak self] in await self?.run(script, isSpeaking: isSpeaking) }
    }

    func hide() {
        task?.cancel()
        hideTask?.cancel()
        chunk = nil
    }

    private func run(_ script: ReelCaptionScript, isSpeaking: @escaping @MainActor () -> Bool) async {
        let started = Date()
        let starts = script.wordStarts(secondsPerSyllable: secondsPerSyllable)
        var heardVoice = isSpeaking()
        for range in script.chunks {
            for index in range {
                // The voice finished early: catch the words up quickly.
                let due = heardVoice && !isSpeaking() ? 0.07 : starts[index] - Date().timeIntervalSince(started)
                if due > 0 { try? await Task.sleep(nanoseconds: UInt64(due * 1_000_000_000)) }
                guard !Task.isCancelled else { return }
                heardVoice = heardVoice || isSpeaking()
                if index == range.lowerBound { serial += 1 }
                chunk = Chunk(words: Array(script.words[range]), spoken: index - range.lowerBound + 1, serial: serial)
            }
        }
        // Hold the last chunk until the line has been heard, then learn its pace.
        while !Task.isCancelled, isSpeaking() { try? await Task.sleep(nanoseconds: 50_000_000) }
        guard !Task.isCancelled else { return }
        let heard = Date().timeIntervalSince(started) - script.totalPauses
        if heardVoice, heard > 0.6, script.totalSyllables >= 4 {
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
