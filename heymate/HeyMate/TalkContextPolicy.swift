//
//  TalkContextPolicy.swift
//  HeyMate
//

import Foundation

/// Push-to-talk explicitly shares the current screen. Typed conversation can
/// skip pixels when the request does not need them.
nonisolated enum TalkContextPolicy {
    static func asksAboutActiveDocument(_ transcript: String) -> Bool {
        let text = SpokenText.normalizedSpokenCommandText(SpokenText.normalizedCommandCandidate(from: transcript))
        let document = #"\b(?:this|current|open|the whole|the entire|the rest of the)\s+(?:pdf|document|file|article|page|web ?page|report|spreadsheet)\b"#
        let request = #"\b(?:summarize|summarise|read|explain|review|analy[sz]e|translate|compare|find|extract|outline|what|where|why|how|does|can|which|according to)\b"#
        let refersToDocument = text.range(of: document, options: .regularExpression) != nil
        let requestsReading = text.range(of: request, options: .regularExpression) != nil
        let implicitSummary = text.range(of: #"\b(?:summari[sz]e|outline)\s+(?:this|what i(?:m| am) reading)\s*$"#, options: .regularExpression) != nil
        return (refersToDocument && requestsReading) || implicitSummary
    }

    static func shouldCaptureScreen(
        for transcript: String,
        hasSpatialSelection: Bool,
        isPushToTalk: Bool = false
    ) -> Bool {
        if isPushToTalk || hasSpatialSelection || asksAboutActiveDocument(transcript) { return true }

        let candidate = SpokenText.normalizedCommandCandidate(from: transcript)
        let normalized = SpokenText.normalizedSpokenCommandText(candidate)
        if VoiceRouter.isScreenQuestion(normalized)
            || VoiceRouter.containsReferentialWorkTarget(normalized) {
            return true
        }

        if VoiceRouter.isPerceptionQuestion(normalized) { return true }
        if asksToActOnScreen(transcript) { return true }

        if asksForGuidance(transcript) { return true }

        let explicitVisualCue = #"\b(?:screen|display|window|page|button|menu|icon|field|selected|highlighted|visible|cursor|point|click|press|scroll)\b"#
        return normalized.range(of: explicitVisualCue, options: .regularExpression) != nil
    }

    static func asksForGuidance(_ transcript: String) -> Bool {
        let candidate = SpokenText.normalizedCommandCandidate(from: transcript)
        let normalized = SpokenText.normalizedSpokenCommandText(candidate)
        let cue = #"^(?:(?:can|could|would|will)\s+you\s+|please\s+)?(?:how\s+(?:(?:do|can|would|should)\s+i|to)|where\s+(?:is|are|(?:do|can)\s+i)|wheres|show\s+me|walk\s+me\s+through|guide\s+me|teach\s+me|help\s+me\s+(?:find|get\s+to|set\s+up|use))\b"#
        return normalized.range(of: cue, options: .regularExpression) != nil
    }

    /// "Use the browser to …", "open chrome", "go to my inbox": the request
    /// names no screen word, yet the work happens on screen and starts from
    /// what is open now.
    static func asksToActOnScreen(_ transcript: String) -> Bool {
        let candidate = SpokenText.normalizedCommandCandidate(from: transcript)
        let normalized = SpokenText.normalizedSpokenCommandText(candidate)
        let surface = #"\b(?:browser|chrome|safari|firefox|tab|tabs|website|webpage|url)\b"#
        if normalized.range(of: surface, options: .regularExpression) != nil { return true }
        let action = #"^(?:(?:can|could|would|will)\s+you\s+|please\s+)?(?:open|go\s+to|navigate\s+to|search\s+(?:for|on)|look\s+up|switch\s+to|fill\s+(?:in|out)|use\s+(?:the\s+|my\s+)?(?:computer|mac))\b"#
        return normalized.range(of: action, options: .regularExpression) != nil
    }

    /// Typed chat inside HeyMate must not attach a picture of HeyMate.
    /// Voice and dictation in another app still may. A request to act on
    /// screen still captures: HeyMate's own windows are cut from the
    /// capture, so the model sees the app the user means.
    static func allowCapture(
        wantsScreen: Bool,
        typedInsideHeyMate: Bool,
        frontmostIsHeyMate: Bool,
        hasSpatialSelection: Bool = false,
        actsOnScreen: Bool = false
    ) -> Bool {
        if hasSpatialSelection { return true }
        if typedInsideHeyMate && frontmostIsHeyMate { return actsOnScreen }
        return wantsScreen
    }

    /// Replay keeps words. It drops lines that point at an earlier screenshot
    /// so a later turn does not carry that image along.
    static func withoutPriorScreenshots(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { line in
                let folded = line.lowercased()
                if folded.contains("heymate-talk-") { return false }
                if folded.hasPrefix("screenshot ") { return false }
                if folded.contains(".jpg"), folded.contains("/") { return false }
                return true
            }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

nonisolated enum ScreenContextPrompt {
    /// The byte-attachment protocol has no label field. Carry geometry and
    /// display identity in this turn's text, in exactly the same image order.
    static func withImageLabels(_ request: String, images: [(data: Data, label: String)]) -> String {
        guard !images.isEmpty else { return request }
        let labels = images.enumerated().map { index, image in
            "Image \(index + 1):\n\(image.label)"
        }.joined(separator: "\n\n")
        return request + "\n\nCurrent-turn images, in attachment order:\n" + labels
    }
}
