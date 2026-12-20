//
//  GuidedReplyParser.swift
//  HeyMate
//
//  Splits a Talk reply into guidance steps: each sentence run that ends in
//  a visual tag ([POINT:], [RECT:], [CIRCLE:], [ARROW:], [CARD:] or
//  [SCRIBBLE:]) becomes one step, so the buddy can
//  point at step one while saying step one, then move on. Also reads the
//  walkthrough tags ([PLAN:a|b|c], [STEP:n], [PLAN:done]) that let a
//  multi-turn walkthrough remember where the user is.
//

import CoreGraphics
import Foundation

nonisolated struct GuidanceStep: Equatable {
    /// The step's words with visual tags removed. May still carry [ACT:…]
    /// directives, which run after the step is spoken.
    let text: String
    /// Where to point or what to draw for this step; nil keeps whatever the
    /// previous step was pointing at.
    let pointing: PointingParseResult?

    /// What the user hears and reads: every control tag and markdown emphasis removed.
    var displayText: String {
        GuidedReplyParser.strippingMarkdownEmphasis(GuidedReplyParser.strippingControlTags(from: text))
    }

    var pointsSomewhere: Bool {
        guard let pointing else { return false }
        return pointing.coordinate != nil || pointing.visualGuidance != nil
    }
}

nonisolated enum WalkthroughDirective: Equatable {
    /// Start (or replace) a plan. Steps are short imperative phrases.
    case plan([String])
    /// The step being guided in this reply, 1-based.
    case step(Int)
    /// The plan is finished or abandoned.
    case done
}

nonisolated struct GuidedReply: Equatable {
    let steps: [GuidanceStep]
    let walkthroughDirectives: [WalkthroughDirective]
    /// Drawings from a {"visualActions": [...]} block, shown as the reply starts.
    var visualActions: [VisualAction] = []
    /// A 3D model from a {"model3d": {...}} block, built as the reply starts.
    var model3D: Model3DSpec?
    /// A change to the model already showing, from a {"model3d_patch": {...}} block.
    var modelPatch: Model3DPatch?
    /// A drawn explanation from a ```js block; its say() lines are the last
    /// `explainerLineCount` steps.
    var explainerProgram: String?
    var explainerLineCount = 0
    /// The reply's reel, shown in the notch card while the words play.
    var reel: ChatReel?

    /// The reply as one passage, visual and walkthrough tags removed.
    /// Other directives ([ACT], [WORK], handoffs) stay for their own parsers.
    var spokenText: String {
        steps.map(\.text)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// First step that points or draws, for paths that can show only one.
    var firstPointing: PointingParseResult? {
        steps.first(where: \.pointsSomewhere)?.pointing
    }

    var pointingStepCount: Int {
        steps.filter(\.pointsSomewhere).count
    }
}

nonisolated enum GuidedReplyParser {

    private static let visualTagPattern = #"\[(?:POINT|RECT|CIRCLE|ARROW|CARD|SCRIBBLE):[^\]]*\]"#
    private static let walkthroughTagPattern = #"\[(?:PLAN|STEP):([^\]]*)\]"#
    private static let anyControlTagPattern = #"\[[A-Z]+:[^\]]*\]"#
    private static let controlTagPrefixes = PointingTagParser.visualTagPrefixes + ["[PLAN", "[STEP", "[ACT", "[WORK", "[ASK"]

    /// `trustedProgram` is true only for a program HeyMate's own local control
    /// supplies. A model reply is data: its ```heymate block is compiled from
    /// an allowlist, and a ```js block it writes is spoken but never run.
    static func parse(_ responseText: String, trustedProgram: Bool = false) -> GuidedReply {
        // The json blocks are silent: lift them out before anything is spoken.
        // A drawing program is spoken through its say() lines instead.
        // A reel is drawn, never spoken.
        let reel = ChatReelParser.firstReel(in: responseText)
        let responseText = ChatReelParser.liftingReels(from: responseText)
        let (withoutProgram, extracted, sayLines) = ExplainerParser.extract(from: responseText)
        let program = trustedProgram || responseText.contains(ExplanationProgram.fence) ? extracted : nil
        let (withoutModel, model3D) = Model3DParser.extract(from: withoutProgram)
        let (withoutPatch, modelPatch) = Model3DParser.extractPatch(from: withoutModel)
        let (withoutDrawings, visualActions) = VisualActionParser.extract(from: withoutPatch)
        let (withoutWalkthrough, directives) = extractWalkthroughDirectives(from: withoutDrawings)
        return GuidedReply(
            steps: steps(from: withoutWalkthrough) + sayLines.map { GuidanceStep(text: $0, pointing: nil) },
            walkthroughDirectives: directives,
            visualActions: visualActions,
            model3D: model3D,
            modelPatch: modelPatch,
            explainerProgram: program,
            explainerLineCount: sayLines.count,
            reel: reel
        )
    }

    /// Text safe to show while a reply is still streaming: complete tags
    /// removed anywhere, and a half-arrived tag at the end dropped.
    static func streamingDisplayText(_ partialText: String) -> String {
        // A reel is drawn, never shown as its source: lift it, finished or
        // still arriving, and drop a fence line that has not ended yet.
        var text = ChatReelParser.liftingReels(from: partialText)
        let lastLineStart = text.lastIndex(of: "\n") ?? text.startIndex
        if text[lastLineStart...].trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("```") {
            text = String(text[..<lastLineStart])
        }
        text = ExplainerParser.extract(from: text).text
        if let programStart = ExplainerParser.openBlockStart(in: text) {
            text = String(text[..<programStart])
        }
        text = Model3DParser.extract(from: text).text
        text = Model3DParser.extractPatch(from: text).text
        // A model block still arriving is never shown.
        if let blockStart = Model3DParser.openBlockStart(in: text) {
            text = String(text[..<blockStart])
        }
        text = strippingControlTags(from: text)
        if let openBracket = text.lastIndex(of: "["), !text[openBracket...].contains("]") {
            let fragment = text[openBracket...].uppercased()
            let isPartialTag = controlTagPrefixes.contains { prefix in
                prefix.hasPrefix(fragment) || fragment.hasPrefix(prefix)
            }
            if isPartialTag {
                text = String(text[..<openBracket])
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The reply as kept in the chat: its silent tags ([POINT:none], [STEP:2] …)
    /// and action directives ([ACT:drive:Calculator|…]) removed, its lines kept.
    /// Directives run from the full reply, never from this text.
    static func chatText(_ text: String) -> String {
        text.replacingOccurrences(of: #"[ \t]*\[(?:POINT|STEP|PLAN|CIRCLE|ARROW|RECT|CARD|ACT):[^\]\n]*\]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Spoken and captioned words carry no markdown: **bold**, __bold__ and `code` become their words.
    /// An ```openui block becomes its words, so a caption never shows its source.
    static func strippingMarkdownEmphasis(_ text: String) -> String {
        (text.contains("```openui") || text.contains("```reel") ? ChatReplyText.readableMarkdown(text) : text).replacingOccurrences(of: #"\*\*([^*]+)\*\*|__([^_]+)__|`([^`]+)`"#, with: "$1$2$3", options: .regularExpression)
    }

    static func strippingControlTags(from text: String) -> String {
        let stripped = text.replacingOccurrences(
            of: anyControlTagPattern,
            with: "",
            options: .regularExpression
        )
        return collapsingWhitespace(stripped)
    }

    // MARK: - Steps

    private static func steps(from text: String) -> [GuidanceStep] {
        guard let regex = try? NSRegularExpression(pattern: visualTagPattern) else {
            return [GuidanceStep(text: collapsingWhitespace(text), pointing: nil)]
        }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard !matches.isEmpty else {
            let trimmed = collapsingWhitespace(text)
            return trimmed.isEmpty ? [] : [GuidanceStep(text: trimmed, pointing: nil)]
        }

        var steps: [GuidanceStep] = []
        var segmentStart = text.startIndex
        for match in matches {
            guard let tagRange = Range(match.range, in: text) else { continue }
            // The tag closes the segment, so the existing trailing-tag parser
            // reads it exactly as it reads a single-point reply.
            var segment = String(text[segmentStart..<tagRange.upperBound])
            segment = movingLeadingDirectives(of: segment, into: &steps)
            let parsed = PointingTagParser.parse(segment)
            let words = collapsingWhitespace(
                parsed.spokenText.replacingOccurrences(
                    of: visualTagPattern,
                    with: "",
                    options: .regularExpression
                )
            )
            let pointsSomewhere = parsed.coordinate != nil || parsed.visualGuidance != nil
            if words.isEmpty, pointsSomewhere, let last = steps.last, !last.pointsSomewhere {
                // A tag with no words of its own belongs to the step before it.
                steps[steps.count - 1] = GuidanceStep(text: last.text, pointing: parsed)
            } else if !words.isEmpty || pointsSomewhere {
                steps.append(GuidanceStep(text: words, pointing: pointsSomewhere ? parsed : nil))
            }
            segmentStart = tagRange.upperBound
        }

        let trailing = collapsingWhitespace(
            movingLeadingDirectives(of: String(text[segmentStart...]), into: &steps)
        )
        if !trailing.isEmpty {
            steps.append(GuidanceStep(text: trailing, pointing: nil))
        }
        return distributingBunchedTags(steps)
    }

    /// Models often write "back goes back, reload reloads, and the star
    /// bookmarks. [POINT:back] [POINT:reload] [POINT:star]". When a step's
    /// words split into exactly as many sentences or clauses as the tags
    /// bunched after it, give each tag its own part so the caption and
    /// voice follow the buddy.
    private static func distributingBunchedTags(_ steps: [GuidanceStep]) -> [GuidanceStep] {
        var result: [GuidanceStep] = []
        var index = 0
        while index < steps.count {
            let head = steps[index]
            var runEnd = index + 1
            while runEnd < steps.count,
                  steps[runEnd].pointsSomewhere,
                  steps[runEnd].displayText.isEmpty,
                  !steps[runEnd].text.contains("[") {
                runEnd += 1
            }
            let partCount = runEnd - index
            guard partCount > 1, head.pointsSomewhere,
                  let parts = splitInto(partCount, head.text) else {
                result.append(head)
                index += 1
                continue
            }
            for (offset, part) in parts.enumerated() {
                result.append(GuidanceStep(text: part, pointing: steps[index + offset].pointing))
            }
            index = runEnd
        }
        return result
    }

    private static func splitInto(_ count: Int, _ text: String) -> [String]? {
        // Directives inside the text make a split ambiguous; leave it whole.
        guard !text.contains("[") else { return nil }
        let separators = [#"(?<=[.!?])\s+"#, #"(?:,|;)\s+"#]
        for separator in separators {
            let parts = text.replacingOccurrences(of: separator, with: "\u{1F}", options: .regularExpression)
                .split(separator: "\u{1F}")
                .map { collapsingWhitespace(String($0)) }
                .filter { !$0.isEmpty }
            if parts.count == count {
                return parts
            }
        }
        return nil
    }

    /// "[POINT:…:send] [ACT:click:Send] now type…" — an [ACT] written right
    /// after a tag acts on that step, not the next one.
    private static func movingLeadingDirectives(of segment: String, into steps: inout [GuidanceStep]) -> String {
        guard let last = steps.last,
              let range = segment.range(of: #"^\s*(?:\[[A-Z]+:[^\]]*\]\s*)+"#, options: .regularExpression) else {
            return segment
        }
        let leading = segment[range].trimmingCharacters(in: .whitespacesAndNewlines)
        // A visual tag here has no words of its own; leave it for the
        // caller, which attaches it to the previous step.
        guard leading.range(of: visualTagPattern, options: .regularExpression) == nil else {
            return segment
        }
        steps[steps.count - 1] = GuidanceStep(text: last.text + " " + leading, pointing: last.pointing)
        return String(segment[range.upperBound...])
    }

    // MARK: - Walkthrough tags

    private static func extractWalkthroughDirectives(from text: String) -> (String, [WalkthroughDirective]) {
        guard let regex = try? NSRegularExpression(pattern: walkthroughTagPattern) else {
            return (text, [])
        }
        let nsRange = NSRange(text.startIndex..., in: text)
        var directives: [WalkthroughDirective] = []
        for match in regex.matches(in: text, range: nsRange) {
            guard let wholeRange = Range(match.range, in: text),
                  let bodyRange = Range(match.range(at: 1), in: text) else { continue }
            let body = text[bodyRange].trimmingCharacters(in: .whitespacesAndNewlines)
            if text[wholeRange].uppercased().hasPrefix("[STEP") {
                if let number = Int(body), number >= 1 {
                    directives.append(.step(number))
                }
            } else if body.lowercased() == "done" || body.lowercased() == "none" {
                directives.append(.done)
            } else {
                let planSteps = body.split(separator: "|")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                if !planSteps.isEmpty {
                    directives.append(.plan(Array(planSteps.prefix(20))))
                }
            }
        }
        let remaining = regex.stringByReplacingMatches(in: text, range: nsRange, withTemplate: "")
        return (remaining, directives)
    }

    private static func collapsingWhitespace(_ text: String) -> String {
        text.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #" +([.,!?])"#, with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
