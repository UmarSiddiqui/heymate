//
//  ChatMarkdownText.swift
//  HeyMate
//
//  Renders an assistant reply that may carry light markdown: **bold**,
//  *italic*, `inline code`, links, and fenced code blocks. Silent-mode
//  replies are written to be read, so they use this formatting; voice
//  replies contain none of it and render exactly as plain text did.
//
//  Headings render as a short bold line: the reading prompt asks for none,
//  but agent and job replies use them, and raw "## Findings" read as noise.
//  Markdown tables are not drawn; a reply that needs one writes an
//  ```openui block instead (see `OpenUILang.swift`), drawn as real UI.
//

import SwiftUI

nonisolated enum ChatMarkdownSegment: Equatable {
    case prose(String)
    case code(String)
    /// An ```openui block: OpenUI Lang source, drawn by `OpenUIView`.
    case ui(String)
    /// A ```reel block: JSON lines, drawn by `ChatReelView`.
    case reel(String)
}

nonisolated enum ChatProseBlock: Equatable {
    case body(String)
    case heading(String)
    case listItem(marker: String, text: String)
    case quote(String)
}

nonisolated enum ChatMarkdownParser {

    /// Splits text on ``` fences. A fence still open at the end — common
    /// mid-stream — treats the rest as code, so a block does not flash as
    /// prose and then jump to code when its closing fence arrives.
    static func segments(from text: String) -> [ChatMarkdownSegment] {
        var segments: [ChatMarkdownSegment] = []
        var proseLines: [String] = []
        var codeLines: [String] = []
        var isInsideCodeBlock = false
        var isInsideUIBlock = false
        var isInsideReelBlock = false

        func flushProse() {
            let prose = proseLines.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !prose.isEmpty { segments.append(.prose(prose)) }
            proseLines = []
        }

        func flushCode() {
            let body = codeLines.joined(separator: "\n")
            segments.append(isInsideReelBlock ? .reel(body) : isInsideUIBlock ? .ui(body) : .code(body))
            codeLines = []
        }

        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if isInsideCodeBlock {
                    flushCode()
                    isInsideUIBlock = false
                    isInsideReelBlock = false
                } else {
                    flushProse()
                    let language = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces).lowercased()
                    isInsideUIBlock = OpenUILangParser.fenceLanguages.contains(language)
                    isInsideReelBlock = ChatReelParser.fenceLanguages.contains(language)
                }
                isInsideCodeBlock.toggle()
                continue
            }
            if isInsideCodeBlock {
                codeLines.append(line)
            } else {
                proseLines.append(line)
            }
        }

        if isInsideCodeBlock {
            flushCode()
        } else {
            flushProse()
        }
        return segments
    }

    /// Splits prose into runs of body text and single heading lines
    /// ("# ", "## ", ... up to six), with the hashes removed.
    static func proseBlocks(from prose: String) -> [ChatProseBlock] {
        var blocks: [ChatProseBlock] = []
        var bodyLines: [String] = []

        func flushBody() {
            let body = bodyLines.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !body.isEmpty { blocks.append(.body(body)) }
            bodyLines = []
        }

        for line in prose.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let hashes = trimmed.prefix { $0 == "#" }.count
            if (1...6).contains(hashes), trimmed.dropFirst(hashes).first == " " {
                flushBody()
                let title = trimmed.dropFirst(hashes).trimmingCharacters(in: .whitespaces)
                if !title.isEmpty { blocks.append(.heading(title)) }
            } else if trimmed.isEmpty {
                flushBody()
            } else if trimmed.hasPrefix("> ") {
                flushBody()
                blocks.append(.quote(String(trimmed.dropFirst(2))))
            } else if let item = listItem(from: trimmed) {
                flushBody()
                blocks.append(.listItem(marker: item.marker, text: item.text))
            } else {
                bodyLines.append(line)
            }
        }
        flushBody()
        return blocks
    }

    private static func listItem(from line: String) -> (marker: String, text: String)? {
        for prefix in ["- ", "* ", "+ "] where line.hasPrefix(prefix) {
            return ("•", String(line.dropFirst(2)))
        }
        let digits = line.prefix { $0.isNumber }
        guard !digits.isEmpty else { return nil }
        let remainder = line.dropFirst(digits.count)
        guard remainder.hasPrefix(". ") || remainder.hasPrefix(") ") else { return nil }
        return (String(digits) + ".", String(remainder.dropFirst(2)))
    }

    /// Inline markdown with line breaks kept. Falls back to the raw text if
    /// the markdown does not parse, so a stray asterisk never hides a reply.
    static func inlineAttributedString(from prose: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        return (try? AttributedString(markdown: prose, options: options)) ?? AttributedString(prose)
    }
}

/// Word-by-word reveal for a reply that just arrived (see `CueWordReveal`).
/// Hidden words keep their place with a clear color, so the bubble is laid
/// out at its final size from the first frame and nothing reflows.
nonisolated enum ChatWordReveal {

    /// A reply as rendered: prose blocks (body or heading) and code blocks.
    enum Block: Equatable {
        case body(String)
        case heading(String)
        case listItem(marker: String, text: String)
        case quote(String)
        case code(String)
        case ui(String)
        case reel(String)
    }

    static func blocks(from text: String) -> [Block] {
        ChatMarkdownParser.segments(from: text).flatMap { segment -> [Block] in
            switch segment {
            case .prose(let prose):
                return ChatMarkdownParser.proseBlocks(from: prose).map { block in
                    switch block {
                    case .body(let body): return .body(body)
                    case .heading(let title): return .heading(title)
                    case .listItem(let marker, let text): return .listItem(marker: marker, text: text)
                    case .quote(let text): return .quote(text)
                    }
                }
            case .code(let code):
                return [.code(code)]
            case .ui(let source):
                return [.ui(source)]
            case .reel(let source):
                return [.reel(source)]
            }
        }
    }

    /// Words a block counts for. A code or UI block appears whole, as one step.
    static func wordCount(of block: Block) -> Int {
        switch block {
        case .body(let text), .heading(let text), .listItem(_, let text), .quote(let text):
            return wordCount(in: String(ChatMarkdownParser.inlineAttributedString(from: text).characters))
        case .code, .ui, .reel:
            return 1
        }
    }

    static func wordCount(in text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }

    static func totalWords(in text: String) -> Int {
        blocks(from: text).reduce(0) { $0 + wordCount(of: $1) }
    }

    /// How many words of each block show when `visibleWords` of the whole
    /// reply are showing; nil for a block that shows in full.
    static func budgets(for blocks: [Block], visibleWords: Int?) -> [Int?] {
        guard var remaining = visibleWords else { return blocks.map { _ in nil } }
        return blocks.map { block in
            let count = wordCount(of: block)
            defer { remaining = max(remaining - count, 0) }
            return remaining >= count ? nil : remaining
        }
    }

    /// Character offset where word number `count + 1` starts, or nil when
    /// the text has `count` words or fewer.
    static func hiddenStartOffset(afterWords count: Int, in text: String) -> Int? {
        var words = 0
        var isInsideWord = false
        for (offset, character) in text.enumerated() {
            if character.isWhitespace {
                isInsideWord = false
            } else if !isInsideWord {
                isInsideWord = true
                words += 1
                if words > count { return offset }
            }
        }
        return nil
    }

    /// The text with everything after its first `count` words made clear.
    static func hidingWords(after count: Int, in attributed: AttributedString) -> AttributedString {
        guard let offset = hiddenStartOffset(afterWords: count, in: String(attributed.characters)) else {
            return attributed
        }
        var result = attributed
        let start = result.characters.index(result.startIndex, offsetBy: offset)
        result[start..<result.endIndex].foregroundColor = Color.clear
        return result
    }
}

struct ChatMarkdownText: View {
    let text: String
    /// While a reply reveals word by word, how many words show; nil shows
    /// everything.
    var visibleWordCount: Int? = nil
    @Environment(\.dsInk) private var ink
    @Environment(\.chatReadingFont) private var readingFont
    /// Under a reel the written answer starts folded.
    @State private var isProseOpen = false

    var body: some View {
        let blocks = ChatWordReveal.blocks(from: text)
        let reels = blocks.compactMap { block -> ChatReel? in
            guard case .reel(let source) = block else { return nil }
            let reel = ChatReelParser.parse(source)
            return reel.isEmpty ? nil : reel
        }
        if reels.isEmpty {
            // No reel, or one that didn't parse: the written answer is the fallback.
            let prose = blocks.filter { if case .reel = $0 { return false } else { return true } }
            blockStack(prose, budgets: ChatWordReveal.budgets(for: prose, visibleWords: visibleWordCount))
        } else {
            // Code and cards they asked for stay in sight under the reel; only the written answer folds.
            let shown = blocks.filter { block in
                switch block { case .code, .ui: return true; default: return false }
            }
            let prose = blocks.filter { block in
                switch block { case .code, .ui, .reel: return false; default: return true }
            }
            VStack(alignment: .leading, spacing: 16) {
                ForEach(Array(reels.enumerated()), id: \.offset) { _, reel in
                    ChatReelView(reel: reel)
                }
                if !shown.isEmpty {
                    blockStack(shown, budgets: shown.map { _ in nil })
                }
                if !prose.isEmpty {
                    ChatReelFold(isOpen: $isProseOpen) {
                        blockStack(prose, budgets: prose.map { _ in nil })
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func blockStack(_ blocks: [ChatWordReveal.Block], budgets: [Int?]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                let budget = budgets[index]
                switch block {
                case .body(let body):
                    Text(revealed(ChatMarkdownParser.inlineAttributedString(from: body), budget: budget))
                        .font(readingFont)
                        .foregroundColor(ink.primary)
                        .fixedSize(horizontal: false, vertical: true)
                case .heading(let title):
                    Text(revealed(ChatMarkdownParser.inlineAttributedString(from: title), budget: budget))
                        .font(readingFont.weight(.semibold))
                        .foregroundColor(ink.primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 4)
                        .accessibilityAddTraits(.isHeader)
                case .listItem(let marker, let body):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(marker)
                            .foregroundColor(ink.secondary)
                            .frame(minWidth: 14, alignment: .trailing)
                            .opacity(budget == 0 ? 0 : 1)
                        Text(revealed(ChatMarkdownParser.inlineAttributedString(from: body), budget: budget))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(readingFont)
                    .foregroundColor(ink.primary)
                case .quote(let quote):
                    Text(revealed(ChatMarkdownParser.inlineAttributedString(from: quote), budget: budget))
                        .font(readingFont)
                        .foregroundColor(ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 12)
                        .overlay(alignment: .leading) {
                            Rectangle().fill(ink.rule).frame(width: 2)
                        }
                        .opacity(budget == 0 ? 0 : 1)
                case .code(let code):
                    ChatCodeBlock(code: code)
                        .opacity(budget == 0 ? 0 : 1)
                case .ui(let source):
                    OpenUIView(source: source)
                        .opacity(budget == 0 ? 0 : 1)
                        .animation(.easeOut(duration: DS.Animation.normal), value: budget == 0)
                case .reel:
                    EmptyView()
                }
            }
        }
        .lineSpacing(4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .tint(ink.isPaper ? Color(hex: "#166534") : DS.Colors.accent)
        .textSelection(.enabled)
    }

    private func revealed(_ attributed: AttributedString, budget: Int?) -> AttributedString {
        guard let budget else { return attributed }
        return ChatWordReveal.hidingWords(after: budget, in: attributed)
    }
}

/// A fenced code block with a copy button that shows on hover.
struct ChatCodeBlock: View {
    let code: String
    @State private var isHovered = false

    var body: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            Text(code)
                .font(DS.Fonts.code)
                .foregroundColor(DS.Colors.textPrimary)
                .fixedSize(horizontal: true, vertical: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
                .padding(.trailing, 28)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                .fill(DS.Colors.background.opacity(0.7))
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                .strokeBorder(DS.Colors.hairline, lineWidth: 1)
        )
        .overlay(alignment: .topTrailing) {
            ChatCopyButton(label: "Copy code") { code }
                .padding(5)
                .opacity(isHovered ? 1 : 0)
        }
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: DS.Animation.fast), value: isHovered)
    }
}

/// A small copy glyph that turns into a checkmark for a moment.
struct ChatCopyButton: View {
    let label: String
    let text: () -> String
    @State private var didCopy = false

    var body: some View {
        ChatMessageActionButton(
            systemImage: didCopy ? "checkmark" : "doc.on.doc",
            label: didCopy ? "Copied" : label
        ) {
            ChatReplyClipboard.copy(text())
            didCopy = true
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_400_000_000)
                didCopy = false
            }
        }
    }
}
