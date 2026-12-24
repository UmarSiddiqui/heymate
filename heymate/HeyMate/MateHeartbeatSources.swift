//
//  MateHeartbeatSources.swift
//  HeyMate
//
//  What a heartbeat knows about the person beyond the mate's own folder:
//  saved memory this mate may read and what the person recently asked it.
//  Kept apart from MateHeartbeat.swift, which builds without the app's
//  memory and chat models.
//

import Foundation

extension MateHeartbeatContext {
    /// Saved memory lines this mate may read, newest first. Ownership follows
    /// chat recall: another mate's private memory never appears.
    static func memoryLines(_ items: [MemoryItem], for mateID: UUID) -> [String] {
        MemoryContext.items(items, for: mateID)
            .sorted { ($0.updatedAt ?? $0.createdAt) > ($1.updatedAt ?? $1.createdAt) }
            .map(\.text)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// The person's own messages to this mate in the last week, newest first.
    /// Left out: delegated-task envelopes, hidden heartbeat sessions, routine
    /// prompts that run on a schedule, and any text sent three or more times,
    /// which is automation rather than something the person asked.
    /// `allMates` (name by mate ID) widens this to every mate's chats, each
    /// line labelled with the mate it went to. Refresh on the default mate
    /// uses it: that mate hands work to the others and sees all of it.
    static func recentAsks(
        in chats: [ChatSession], mateID: UUID, defaultMateID: UUID?, excludingChats: Set<UUID>,
        automatedTexts: [String] = [], allMates: [UUID: String]? = nil,
        window: TimeInterval = askWindow, now: Date, limit: Int = askLimit
    ) -> [String] {
        let since = now.addingTimeInterval(-window)
        let automated = Set(automatedTexts.map { MateHeartbeatText.normalized(MateHeartbeatText.oneLine($0, limit: 200)) })
        var dated: [(date: Date, line: String)] = []
        for chat in chats where !excludingChats.contains(chat.id) {
            let owner: UUID? = chat.mateID ?? defaultMateID
            let included: Bool
            if let allMates {
                included = owner.map { allMates[$0] != nil } ?? false
            } else {
                included = owner == mateID
            }
            guard included else { continue }
            var label = ""
            if let allMates, let owner, owner != mateID, let name = allMates[owner] { label = "(to \(name)) " }
            for message in chat.messages
            where message.role == .user && !message.isDelegatedTask && message.createdAt > since && message.createdAt <= now {
                let line = MateHeartbeatText.oneLine(message.visibleText, limit: 200)
                guard !line.isEmpty, !isTestPrompt(line), !isSmallTalk(line),
                      !automated.contains(MateHeartbeatText.normalized(line)) else { continue }
                dated.append((message.createdAt, label + line))
            }
        }
        let lines = dated.sorted { $0.date > $1.date }.map(\.line)
        var counts: [String: Int] = [:]
        for line in lines { counts[MateHeartbeatText.normalized(line), default: 0] += 1 }
        var seen = Set<String>()
        return lines
            .filter { line in
                let key = MateHeartbeatText.normalized(line)
                return counts[key, default: 0] < repeatedAskLimit && seen.insert(key).inserted
            }
            .prefix(limit)
            .map { $0 }
    }

    /// Sent this many times in a week means a script or schedule sent it.
    static let repeatedAskLimit = 3

    /// A greeting, or a question that asked for its whole answer in a line
    /// ("why is the sky blue? two sentences"). Nothing follows from either.
    static func isSmallTalk(_ line: String) -> Bool {
        if MateHeartbeatText.normalized(line).split(separator: " ").count < 3 { return true }
        let quick = #"(?i)(\bin (just |only )?|[?.!,] *)(a|one|two|three|four|five|a few|\d+)( \w+)? (word|words|sentence|sentences|line|lines)\b"#
        let greeting = #"(?i)^\s*(hi|hey|hello|yo|sup|good (morning|evening|afternoon)|what'?s up)\b.{0,24}$"#
        return line.range(of: quick, options: .regularExpression) != nil && line.count < 120
            || line.range(of: greeting, options: .regularExpression) != nil
    }

    /// Test prompts sent while building and checking HeyMate itself ("QA",
    /// "fixture", "synthetic", "smoke test"). They are not things the person
    /// wants done, and proposing follow-ups to them is noise.
    static func isTestPrompt(_ line: String) -> Bool {
        let words = Set(line.split(whereSeparator: { !$0.isLetter }).map(String.init))
        if words.contains("QA") { return true }
        let lower = Set(words.map { $0.lowercased() })
        return !lower.isDisjoint(with: ["fixture", "synthetic"]) || line.lowercased().contains("smoke test")
    }
}
