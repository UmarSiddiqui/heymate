//
//  AgentReplyBlocks.swift
//  HeyMate
//
//  Optional blocks an agent may append after its answer. Spoken text is what
//  remains once those blocks are removed. Nothing here schedules a routine
//  or opens a file; it only reads the message.
//

import Foundation

/// Parsed tail of an agent final message.
nonisolated struct AgentReplyBlocks: Equatable {
    /// Answer prose with the blocks removed.
    var spokenText: String
    /// `<RECAP>` body, uncut.
    var summary: String?
    /// Summary capped for chat and speech.
    var presentedSummary: String?
    /// Every `<FOLLOW_UPS>` line, uncut.
    var nextActions: [String]
    /// At most four lines, each capped, for a later chip row.
    var presentedNextActions: [String]
    /// Every `<FILES>` line, including scratch paths.
    var artifacts: [String]
    /// Artifact lines worth showing. Scratch under `tmp/` is left out.
    var presentedArtifacts: [String]
    var doneTitle: String?
    var routine: AgentRoutineRequest?
    var computerUseRequest: String?

    static let presentedSummaryLimit = 200
    static let presentedNextActionLimit = 4
    static let presentedNextActionCharacterLimit = 40

    static func extract(from text: String) -> AgentReplyBlocks {
        guard let expression = tagExpression else {
            return bare(text)
        }
        let range = NSRange(text.startIndex..., in: text)
        let matches = expression.matches(in: text, range: range)
        guard !matches.isEmpty else { return bare(text) }

        var bodies: [String: String] = [:]
        for match in matches {
            guard let nameRange = Range(match.range(at: 1), in: text),
                  let bodyRange = Range(match.range(at: 2), in: text) else { continue }
            let name = String(text[nameRange])
            bodies[savedReplyTagNames[name] ?? name] = String(text[bodyRange])
        }

        var spoken = text
        for match in matches.reversed() {
            guard let whole = Range(match.range, in: spoken) else { continue }
            spoken.removeSubrange(whole)
        }

        let summary = nonempty(bodies["RECAP"])
        let actions = list(bodies["FOLLOW_UPS"])
        let artifacts = list(bodies["FILES"])
        return AgentReplyBlocks(
            spokenText: tidy(spoken),
            summary: summary,
            presentedSummary: presentSummary(summary),
            nextActions: actions,
            presentedNextActions: presentActions(actions),
            artifacts: artifacts,
            presentedArtifacts: artifacts.filter { !isScratchPath($0) },
            doneTitle: oneLine(bodies["TASK_TITLE"]),
            routine: decodeRoutine(bodies["SCHEDULE"]),
            computerUseRequest: nonempty(bodies["SCREEN_CONTROL_REQUEST"])
        )
    }

    /// Replies saved before the blocks were renamed (December 2026) used these
    /// names; they are read as the current blocks so older chats still display.
    private static let savedReplyTagNames = [
        "SUMMARY": "RECAP", "NEXT_ACTIONS": "FOLLOW_UPS", "ARTIFACTS": "FILES",
        "DONE_TITLE": "TASK_TITLE", "ROUTINE": "SCHEDULE", "COMPUTER_USE_REQUEST": "SCREEN_CONTROL_REQUEST",
    ]

    private static let tagExpression: NSRegularExpression? = {
        let names = ["RECAP", "FOLLOW_UPS", "FILES", "TASK_TITLE", "SCHEDULE", "SCREEN_CONTROL_REQUEST"]
            + savedReplyTagNames.keys.sorted()
        return try? NSRegularExpression(pattern: "<(" + names.joined(separator: "|") + #")>([\s\S]*?)</\1>"#)
    }()

    private static func bare(_ text: String) -> AgentReplyBlocks {
        AgentReplyBlocks(
            spokenText: tidy(text),
            summary: nil,
            presentedSummary: nil,
            nextActions: [],
            presentedNextActions: [],
            artifacts: [],
            presentedArtifacts: [],
            doneTitle: nil,
            routine: nil,
            computerUseRequest: nil
        )
    }

    private static func tidy(_ text: String) -> String {
        var result = text
        while result.contains("\n\n\n") {
            result = result.replacingOccurrences(of: "\n\n\n", with: "\n\n")
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func nonempty(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func oneLine(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let joined = raw
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return joined.isEmpty ? nil : joined
    }

    private static func list(_ raw: String?) -> [String] {
        guard let raw else { return [] }
        return raw.split(whereSeparator: \.isNewline).compactMap { line in
            let cleaned = stripListMarker(String(line))
            return cleaned.isEmpty ? nil : cleaned
        }
    }

    private static func stripListMarker(_ line: String) -> String {
        var text = line.trimmingCharacters(in: .whitespaces)
        if let range = text.range(of: #"^(?:[-*•]|\d+[.)])\s+"#, options: .regularExpression) {
            text.removeSubrange(range)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func presentSummary(_ summary: String?) -> String? {
        guard let summary else { return nil }
        let capped = String(summary.prefix(presentedSummaryLimit))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return capped.isEmpty ? nil : capped
    }

    private static func presentActions(_ actions: [String]) -> [String] {
        actions.prefix(presentedNextActionLimit).compactMap { action in
            let capped = String(action.prefix(presentedNextActionCharacterLimit))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return capped.isEmpty ? nil : capped
        }
    }

    /// Workspace scratch lives in `tmp/`. Those paths stay in `artifacts` and
    /// drop out of what we would show.
    private static func isScratchPath(_ value: String) -> Bool {
        let path: String
        if let url = URL(string: value),
           let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            path = url.path
        } else {
            path = value
        }
        return path
            .replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/")
            .contains { $0.caseInsensitiveCompare("tmp") == .orderedSame }
    }

    private static func decodeRoutine(_ raw: String?) -> AgentRoutineRequest? {
        guard var json = nonempty(raw) else { return nil }
        if json.hasPrefix("```") {
            json = json.replacingOccurrences(of: "```json", with: "")
            json = json.replacingOccurrences(of: "```", with: "")
            json = json.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let data = json.data(using: .utf8),
              var request = try? JSONDecoder().decode(AgentRoutineRequest.self, from: data) else {
            return nil
        }
        request.title = nonempty(request.title)
        request.task = nonempty(request.task)
        request.newTitle = nonempty(request.newTitle)
        return request
    }
}

/// What a `<SCHEDULE>` block is asking HeyMate to do later.
nonisolated enum AgentRoutineAction: String, Codable, Equatable {
    case create
    case update
    case pause
    case resume
    case delete
}

nonisolated struct AgentRoutineRequest: Codable, Equatable {
    var action: AgentRoutineAction
    var everyMinutes: Int?
    var title: String?
    var task: String?
    var newTitle: String?

    enum CodingKeys: String, CodingKey {
        case action
        case everyMinutes = "interval_minutes"
        case title
        case task
        case newTitle = "rename_to"
    }

    /// Keys used by replies saved before December 2026.
    private enum SavedReplyKeys: String, CodingKey {
        case everyMinutes = "every_minutes"
        case newTitle = "new_title"
    }

    init(action: AgentRoutineAction, everyMinutes: Int? = nil, title: String? = nil, task: String? = nil, newTitle: String? = nil) {
        self.action = action
        self.everyMinutes = everyMinutes
        self.title = title
        self.task = task
        self.newTitle = newTitle
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let saved = try decoder.container(keyedBy: SavedReplyKeys.self)
        action = try container.decode(AgentRoutineAction.self, forKey: .action)
        everyMinutes = try container.decodeIfPresent(Int.self, forKey: .everyMinutes)
            ?? saved.decodeIfPresent(Int.self, forKey: .everyMinutes)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        task = try container.decodeIfPresent(String.self, forKey: .task)
        newTitle = try container.decodeIfPresent(String.self, forKey: .newTitle)
            ?? saved.decodeIfPresent(String.self, forKey: .newTitle)
    }

    /// Shaped for a later scheduler. Parsing does not create or change one.
    var declaration: AgentRoutineDeclaration {
        switch action {
        case .create:
            return .create(everyMinutes: everyMinutes, title: title, task: task)
        case .update:
            return .update(everyMinutes: everyMinutes, title: title, task: task, newTitle: newTitle)
        case .pause:
            return .pause(title: title)
        case .resume:
            return .resume(title: title)
        case .delete:
            return .delete(title: title)
        }
    }
}

nonisolated enum AgentRoutineDeclaration: Equatable {
    case create(everyMinutes: Int?, title: String?, task: String?)
    case update(everyMinutes: Int?, title: String?, task: String?, newTitle: String?)
    case pause(title: String?)
    case resume(title: String?)
    case delete(title: String?)
}

nonisolated extension AgentFinalResult {
    /// Blocks parsed from the answer this result selected.
    var replyBlocks: AgentReplyBlocks {
        AgentReplyBlocks.extract(from: answerText)
    }
}
