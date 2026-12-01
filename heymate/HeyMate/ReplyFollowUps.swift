import Foundation
import SwiftUI

nonisolated enum ReplyFollowUps {
    struct Suggestion: Codable, Equatable, Sendable {
        enum Kind: String, Codable, Sendable { case ask, task }
        let kind: Kind
        let label: String
        let request: String
    }

    struct Reply {
        var text: String
        var actions: [Suggestion] = []
        var suggestions: [String] { actions.map(\.request) }
    }

    static let preferenceKey = "suggestReplyFollowUps"
    static let pausePreferenceKey = "replyFollowUpsPausedUntil"
    static let pauseDuration: TimeInterval = 3_600
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: preferenceKey) as? Bool ?? true
    }

    static func spokenPreference(_ text: String) -> Bool? {
        let words = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let phrase = words.dropFirst(words.first == "please" ? 1 : 0).joined(separator: " ")
        let rule = #"^(show|enable|turn on|hide|disable|turn off|stop showing) (?:me )?(?:the )?(?:follow ups|follow up (?:questions|suggestions)|suggested follow ups|next step suggestions)(?: again)?(?: please)?$"#
        guard phrase.range(of: rule, options: .regularExpression) != nil else { return nil }
        return phrase.hasPrefix("show ") || phrase.hasPrefix("enable ") || phrase.hasPrefix("turn on ")
    }

    struct Visibility: Equatable {
        private(set) var ignored = 0
        private(set) var pausedUntil: Date?
        private var presentedByChat: [UUID: UUID] = [:]

        init(pausedUntil: Date? = nil) {
            self.pausedUntil = pausedUntil
        }

        func isPaused(at now: Date) -> Bool { pausedUntil.map { $0 > now } ?? false }

        mutating func presented(_ id: UUID, in chatID: UUID, at now: Date) {
            guard !isPaused(at: now) else { return }
            presentedByChat[chatID] = id
        }

        mutating func continued(after id: UUID?, in chatID: UUID, at now: Date) {
            let shown = presentedByChat.removeValue(forKey: chatID)
            guard let id, shown == id, !isPaused(at: now) else { return }
            ignored += 1
            if ignored == 8 {
                pausedUntil = now.addingTimeInterval(ReplyFollowUps.pauseDuration)
                ignored = 0
                presentedByChat.removeAll()
            }
        }

        mutating func engaged(with id: UUID) {
            if let chat = presentedByChat.first(where: { $0.value == id })?.key { discardPresentation(in: chat) }
            ignored = 0
        }

        mutating func discardPresentation(in chatID: UUID) {
            presentedByChat.removeValue(forKey: chatID)
        }

        mutating func discardChatPresentations(except chatID: UUID) {
            presentedByChat = presentedByChat.filter { $0.key == chatID }
        }
    }
    private static let opening = "\n<NEXT_ACTIONS>"
    private static let closing = "</NEXT_ACTIONS>"
    static let prompt = """
        When there are useful next steps, end your answer with a separate <NEXT_ACTIONS> block, one choice per line, then </NEXT_ACTIONS>. Use “ask | Short button label | Full question” for a question or “task | Short button label | Full task to review” for work. Offer up to three choices, each in the user's language. Keep labels within 44 characters and requests within 240 characters. Put useful context in the request, never a tool command. Keep the block outside drawings and spoken lines. Omit it when you're asking the user a question, waiting for approval, or there is no useful next step. A choice never authorizes work by itself.
        """

    static func split(_ response: String) -> Reply {
        guard let openingRange = response.range(of: opening, options: .backwards) else { return Reply(text: response) }
        let tail = response[openingRange.lowerBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        let text = String(response[..<openingRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard tail.hasSuffix(closing), !text.isEmpty else { return Reply(text: text) }
        return Reply(text: text, actions: validated(AgentReplyBlocks.extract(from: tail).nextActions))
    }

    static func validated(_ lines: [String]) -> [Suggestion] {
        var seen: Set<String> = []
        let valid = lines.prefix(8).compactMap { line -> Suggestion? in
            let fields = line.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            let suggestion: Suggestion
            if fields.count == 3, let kind = Suggestion.Kind(rawValue: fields[0].lowercased()),
               isUsable(fields[1], max: 44), isUsable(fields[2], max: 240) {
                suggestion = Suggestion(kind: kind, label: fields[1], request: fields[2])
            } else if fields.count == 1, let value = fields.first, isUsable(value, max: 70) {
                suggestion = Suggestion(kind: .ask, label: value, request: value)
            } else { return nil }
            guard seen.insert(suggestion.request.lowercased()).inserted else { return nil }
            return suggestion
        }
        return Array(valid.prefix(3))
    }

    private static func isUsable(_ value: String, max: Int) -> Bool {
        value.count <= max && (value.first?.isLetter == true || value.first?.isNumber == true)
            && value.rangeOfCharacter(from: .controlCharacters) == nil
    }

    static func withoutStreamingBlock(_ response: String) -> String {
        if let range = response.range(of: opening) { return String(response[..<range.lowerBound]) }
        // Hide a partial opening tag while preserving ordinary reply text.
        if let line = response.lastIndex(of: "\n") {
            let suffix = response[line...]
            if suffix.count >= 2, opening.hasPrefix(suffix) { return String(response[..<line]) }
        }
        return response
    }
}

struct ReplyFollowUpButtons: View {
    let suggestions: [ReplyFollowUps.Suggestion]
    let onSelect: (ReplyFollowUps.Suggestion) -> Void
    let onDismiss: () -> Void
    var onPresent: () -> Void = {}
    var tracksScrollVisibility = true
    @AppStorage(ReplyFollowUps.preferenceKey) private var enabled = true

    var body: some View {
        if enabled, !suggestions.isEmpty {
            if #available(macOS 15.0, *), tracksScrollVisibility {
                row.onScrollVisibilityChange(threshold: 0.5) { visible in
                    if visible { onPresent() }
                }
            } else {
                row.onAppear(perform: onPresent)
            }
        }
    }

    private var row: some View {
        HStack(alignment: .top, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { buttons }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 6) { buttons }
            }
            Button(action: onDismiss) {
                Image(systemName: "xmark").font(DS.Glyph.micro)
            }
            .buttonStyle(.plain)
            .padding(6)
            .help("Dismiss suggestions for this reply")
            .accessibilityLabel("Dismiss follow-ups")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Suggested follow-ups")
    }

    private var buttons: some View {
        ForEach(suggestions.indices, id: \.self) { index in
            let suggestion = suggestions[index]
            Button(suggestion.label) { onSelect(suggestion) }
                .dsCapsuleButtonStyle(.secondary)
                .help(suggestion.request)
                .accessibilityHint(suggestion.kind == .task ? "Review this task before starting it" : suggestion.request)
        }
    }
}
