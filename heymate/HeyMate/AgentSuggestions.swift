//
//  AgentSuggestions.swift
//  HeyMate
//
//  Ready-made agents picked for this person. The selected AI reads the apps
//  they connected and what HeyMate remembers about them, and proposes whole
//  agents that would use those. Until it answers, and whenever it cannot, the
//  built-in recipes are ranked by the same signals so the list still leads
//  with what fits. Nothing is created until the person presses Create.
//

import AppKit
import Foundation

/// What the suggestions are picked from.
nonisolated struct AgentSuggestionSignals: Equatable, Sendable {
    var integrations: [String]
    /// Preferences and project facts, newest first.
    var memories: [String]
    var existingJobs: [String]
    var existingNames: [String]

    var isEmpty: Bool { integrations.isEmpty && memories.isEmpty }

    /// Changes when anything the suggestions depend on changes.
    var signature: String {
        // Existing agents are left out: the list filters those itself, and
        // making an agent should not cost a fresh model call.
        let parts = [integrations.sorted(), memories]
            .map { $0.joined(separator: "\u{1F}") }
            .joined(separator: "\u{1E}")
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in parts.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return String(hash, radix: 16)
    }
}

nonisolated enum AgentSuggester {
    static let maxTailored = 6
    static let maxShown = 8
    static let maxMemories = 30
    static let fallbackSymbol = "sparkles"

    static let systemPrompt = """
    You suggest ready-made assistant agents for one person, based on the apps they connected and what is known about them. Reply with a JSON array only, no prose and no code fence.

    Suggest up to 6 agents. Each must clearly use one of their connected apps or fit something known about them. Prefer agents that do recurring work for them. Never suggest an agent whose job one of their existing agents already does. Never invent facts about the person.

    Each item is an object with these keys:
    - "match_key": one lowercase word naming the kind of work, such as "slack" or "invoices".
    - "name": two words at most, a real-sounding name that hints at the work. Never "Agent", "Assistant" or "Bot".
    - "role": one line under 80 characters saying what it does for them, starting with a verb.
    - "outcome": what they end up with, under 70 characters, no ending period.
    - "symbol": an SF Symbols name that fits, such as "tray.full", "calendar", "number", "doc.text".
    - "personality": one or two short sentences on how it talks and behaves.
    - "how_it_works": 3 to 5 habits it keeps on every task, each under 90 characters, written as instructions to the agent.
    - "asks_first": 1 to 3 actions it must confirm before doing, such as sending, deleting, spending or posting.
    - "first_task": one concrete request they could send right now, in their voice, under 140 characters.
    - "integrations": the connected apps it uses, by product name.
    - "runs": one of "onAsk", "everyMorning", "weekdayMornings", "everyThreeHours", "everyHour", "everyHalfHour".
    - "routine_task": what each scheduled run does, under 140 characters. Empty when runs is "onAsk".
    - "wake": null, or one of "newMail", "meetingSoon", "copiedLink", "downloadedFile", "appOpened", when that event should make it offer to help.
    - "wake_task": what it does with the thing that woke it. Empty when wake is null.
    """

    static func userPrompt(_ signals: AgentSuggestionSignals) -> String {
        var lines: [String] = []
        lines.append(signals.integrations.isEmpty
            ? "Connected apps: none"
            : "Connected apps: \(signals.integrations.joined(separator: ", "))")
        if !signals.memories.isEmpty {
            lines.append("What is known about them:")
            lines.append(contentsOf: signals.memories.map { "- \($0)" })
        }
        if !signals.existingJobs.isEmpty {
            lines.append("Their existing agents already do:")
            lines.append(contentsOf: signals.existingJobs.map { "- \($0)" })
        }
        return lines.joined(separator: "\n")
    }

    /// Reads the model's reply. Tolerates a code fence or prose around the
    /// array and drops items without a usable name and role.
    static func parse(_ reply: String, existingNames: [String]) -> [AgentRecipe] {
        guard let start = reply.firstIndex(of: "["), let end = reply.lastIndex(of: "]"), start < end,
              let data = String(reply[start...end]).data(using: .utf8),
              let objects = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        var seen = Set<String>()
        var taken = existingNames
        var recipes: [AgentRecipe] = []
        for object in objects {
            guard let recipe = recipe(from: object, existingNames: taken),
                  seen.insert(recipe.id).inserted else { continue }
            taken.append(recipe.name)
            recipes.append(recipe)
            if recipes.count == maxTailored { break }
        }
        return recipes
    }

    private static func recipe(from object: [String: Any], existingNames: [String]) -> AgentRecipe? {
        func text(_ key: String) -> String {
            (object[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        func list(_ key: String) -> [String] {
            (object[key] as? [Any])?.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) } ?? []
        }
        let draft = AgentDrafter.sanitized(AgentDraft(
            name: text("name"),
            role: text("role"),
            personality: text("personality"),
            howItWorks: list("how_it_works"),
            asksFirst: list("asks_first"),
            firstTask: text("first_task"),
            integrations: list("integrations")
        ), existingNames: existingNames)
        guard !draft.name.isEmpty, !draft.role.isEmpty else { return nil }

        var runs = AgentRunsChoice(rawValue: text("runs")) ?? .onAsk
        var routineTask = String(text("routine_task").prefix(240))
        if runs == .onAsk { routineTask = "" }
        if runs != .onAsk, routineTask.isEmpty {
            routineTask = AgentRecipeCatalog.routineTask(typed: "", draft: draft)
        }
        if routineTask.isEmpty { runs = .onAsk }

        let wake = MateWakeKind(rawValue: text("wake"))
        let wakeTask = wake == nil ? "" : String(text("wake_task").prefix(240))

        var key = text("match_key").lowercased()
            .components(separatedBy: CharacterSet.letters.inverted).first { !$0.isEmpty } ?? ""
        if key.isEmpty { key = FileMateStore.normalized(draft.name) }

        let outcome = text("outcome").isEmpty ? draft.role : String(text("outcome").prefix(90))
        return AgentRecipe(
            matchKey: key,
            symbolName: validSymbol(text("symbol")),
            outcome: outcome,
            draft: draft,
            runs: runs,
            routineTask: routineTask,
            wake: wake,
            wakeTask: wake == nil ? "" : (wakeTask.isEmpty ? draft.role : wakeTask),
            tailored: true
        )
    }

    static func validSymbol(_ name: String) -> String {
        guard !name.isEmpty, NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil else {
            return fallbackSymbol
        }
        return name
    }

    /// Built-in recipes, best fit first. Connected apps count most, then
    /// words from memories. Ties keep the catalog order.
    static func ranked(_ recipes: [AgentRecipe], signals: AgentSuggestionSignals) -> [AgentRecipe] {
        let apps = signals.integrations.map { $0.lowercased() }
        let memory = signals.memories.joined(separator: " ").lowercased()
        func score(_ recipe: AgentRecipe) -> Int {
            var total = 0
            for word in recipe.appSignals where apps.contains(where: { $0.contains(word) }) { total += 3 }
            for word in recipe.memorySignals where memory.contains(word) { total += 1 }
            return total
        }
        return recipes.enumerated()
            .map { (offset: $0.offset, recipe: $0.element, score: score($0.element)) }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.offset < $1.offset }
            .map(\.recipe)
    }

    /// Tailored agents first, then the best-fitting built-ins, without
    /// repeating a kind of work or anything an agent already does.
    static func merged(
        tailored: [AgentRecipe],
        catalog: [AgentRecipe],
        signals: AgentSuggestionSignals
    ) -> [AgentRecipe] {
        let names = Set(signals.existingNames.map(FileMateStore.normalized))
        let fresh = tailored.filter { recipe in
            !names.contains(FileMateStore.normalized(recipe.name)) &&
                !signals.existingJobs.contains { $0.localizedCaseInsensitiveContains(recipe.matchKey) }
        }
        var seen = Set(fresh.map(\.id))
        var result = fresh
        for recipe in ranked(catalog, signals: signals) where result.count < maxShown {
            guard seen.insert(recipe.id).inserted else { continue }
            result.append(recipe)
        }
        return fresh.isEmpty ? ranked(catalog, signals: signals) : result
    }
}
