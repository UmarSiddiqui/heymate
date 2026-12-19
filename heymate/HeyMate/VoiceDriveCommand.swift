import Foundation

/// A spoken "open Notes and write milk, eggs, bread" or "in Safari, search
/// for flights": an installed app plus a task in it. These go straight to a
/// drive, with no chat turn first and no Take over card, because the person
/// just asked for it out loud.
nonisolated struct VoiceDriveCommand: Equatable {
    let applicationName: String
    let goal: String

    static let taskVerbs: Set<String> = [
        "write", "type", "search", "find", "look", "make", "create", "add", "new", "start", "open", "go", "show",
        "click", "press", "select", "choose", "pick", "play", "pause", "turn", "set", "change", "switch", "put",
        "move", "rename", "fill", "scroll", "check", "draft", "compose", "jot", "note", "take", "sort", "filter", "zoom",
    ]

    /// `installed` lists app names to match against; the spoken name must be
    /// close to one of them, so "open the pod bay doors and…" stays a question.
    static func parse(_ transcript: String, installed: [String]) -> VoiceDriveCommand? {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let patterns = [
            // open Notes and write…, launch Safari then search…, open Notes, write…
            #"^(?:please\s+)?(?:open|launch|start|switch to|go to)\s+(?:the\s+)?(.+?)(?:\s+app)?\s*(?:,\s*(?:and\s+|then\s+)?|\s+and then\s+|\s+and\s+|\s+then\s+)(.+)$"#,
            // in Notes, write…; in Safari search for…
            #"^(?:please\s+)?in\s+(?:the\s+)?(.+?)(?:\s+app)?\s*,?\s+(\w.+)$"#,
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let appRange = Range(match.range(at: 1), in: text),
                  let taskRange = Range(match.range(at: 2), in: text) else { continue }
            let spoken = String(text[appRange]).trimmingCharacters(in: .whitespaces)
            let task = String(text[taskRange]).trimmingCharacters(in: .whitespaces)
            // The task must start with something to do there; "open Notes and
            // Safari side by side" is a layout, not a task in Notes.
            let firstWord = task.split(separator: " ").first.map { $0.lowercased() } ?? ""
            guard taskVerbs.contains(firstWord),
                  (1...3).contains(spoken.split(separator: " ").count), task.split(separator: " ").count >= 2,
                  let app = InstalledApplications.bestMatch(for: spoken, in: installed) else { continue }
            return VoiceDriveCommand(applicationName: app, goal: "In \(app): \(task)")
        }
        return nil
    }
}
